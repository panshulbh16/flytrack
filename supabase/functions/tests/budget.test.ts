// Provider quota protection (docs/LAUNCH_CORE_SPEC.md A.10): the gate in the adapter, degraded mode in the
// poller and the searches, fail closed, and the owner alerts.
import { assert, assertEquals, assertRejects } from "@std/assert";
import {
  BUDGET_MESSAGE,
  type BudgetClass,
  budgetDeferMinutes,
  type BudgetDecision,
  type BudgetGate,
  type BudgetReason,
  decisionFromRow,
  deferJitterMinutes,
  openGate,
  ProviderBudgetError,
  type ProviderCallContext,
  stretchFor,
  supabaseBudgetGate,
  type BudgetRpcClient,
} from "../_shared/budget.ts";
import { chooseGate } from "../_shared/deps.ts";
import { pollFlight, runPollCycle, SearchError, searchFlight } from "../_shared/engine.ts";
import { budgetResponse } from "../_shared/http.ts";
import { opsAlertBody, opsAlertText, sendPendingOpsAlerts } from "../_shared/ops-alerts.ts";
import { searchPastFlight } from "../_shared/past-search.ts";
import { AeroDataBoxProvider } from "../_shared/providers/aerodatabox.ts";
import { ProviderError } from "../_shared/providers/provider.ts";
import { type RouteCacheEntry, type RouteSearchStore, searchRoute } from "../_shared/route-search.ts";
import { importEmail, type InboundDeps } from "../_shared/email.ts";
import { withSearchQuota } from "../search-flight/view.ts";
import { makeDeps } from "./helpers.ts";

const DATE = "2026-11-25";
const START = "2026-11-21T00:00:00Z";

function decision(cls: BudgetClass, reason: BudgetReason | null, over: Partial<BudgetDecision> = {}): BudgetDecision {
  return {
    granted: reason === null, reason, class: cls, units: reason === null ? 1 : 0,
    monthRemaining: 100, dayRemaining: 10, pressure: 0, retryAfterS: reason === null ? null : 1800, ...over,
  };
}

/** A gate whose answers the test chooses per class; records every reservation and report. */
class FakeGate implements BudgetGate {
  refuse: Partial<Record<BudgetClass, BudgetReason>> = {};
  pressure: 0 | 1 | 2 = 0;
  retryAfterS = 1800;
  reserved: { cls: BudgetClass; endpoint: string; ctx: ProviderCallContext }[] = [];
  checks: BudgetClass[] = [];
  reports: { endpoint: string; status: number | null }[] = [];
  private answer(cls: BudgetClass): BudgetDecision {
    const reason = this.refuse[cls] ?? null;
    return decision(cls, reason, { pressure: this.pressure, retryAfterS: reason ? this.retryAfterS : null });
  }
  reserve(ctx: ProviderCallContext, endpoint: string) {
    const d = this.answer(ctx.budgetClass);
    if (d.granted) this.reserved.push({ cls: ctx.budgetClass, endpoint, ctx });
    return Promise.resolve(d);
  }
  check(cls: BudgetClass) {
    this.checks.push(cls);
    return Promise.resolve(this.answer(cls));
  }
  report(endpoint: string, status: number | null) {
    this.reports.push({ endpoint, status });
    return Promise.resolve();
  }
}

/** makeDeps with the gate wired the way deps.ts wires it. */
function gated(startIso = START) {
  const h = makeDeps(startIso);
  const gate = new FakeGate();
  h.deps.budget = gate;
  h.provider.beforeCall = async ({ endpoint, ctx }) => {
    const d = await gate.reserve(ctx ?? { budgetClass: "lookup" }, endpoint);
    if (!d.granted) throw new ProviderBudgetError(d);
    return d;
  };
  return { ...h, gate };
}

const tracker = (userId: string, isPro: boolean) => ({
  userId, isPro, prefs: {}, devices: [{ id: `d-${userId}`, token: `tok-${userId}-xxxxxxxxxxxxxxxxxx` }],
});

// ---------- the adapter ----------

function adb(fetchImpl: typeof fetch) {
  return new AeroDataBoxProvider(
    { apiKey: "k", baseUrl: "https://adb.test", keyHeader: "X-RapidAPI-Key", hostHeader: null, webhooks: true },
    fetchImpl,
    () => Promise.resolve(),
  );
}

Deno.test("adapter: beforeCall runs before every fetch; two 12-hour windows are two reservations", async () => {
  const order: string[] = [];
  const p = adb((url) => {
    order.push(`fetch ${String(url).includes("T00:00") ? "am" : "pm"}`);
    return Promise.resolve(new Response(JSON.stringify({ departures: [] }), {
      status: 200,
      headers: { "x-ratelimit-requests-remaining": "412", "x-ratelimit-requests-limit": "600" },
    }));
  });
  const calls: { endpoint: string; cls: string | undefined; reserved: number | undefined; remaining: unknown }[] = [];
  p.beforeCall = ({ endpoint, ctx }) => {
    order.push(`reserve ${endpoint} ${ctx?.budgetClass}`);
    return Promise.resolve(decision("route_search", null, { pressure: 1 }));
  };
  p.onCall = (i) => calls.push({ endpoint: i.endpoint, cls: i.ctx?.budgetClass, reserved: i.reservedUnits, remaining: i.remaining });
  const view = p.scoped({ budgetClass: "route_search", userId: "u1" });
  await view.getAirportDepartures("DEL", "2026-12-05T00:00", "2026-12-05T23:59");
  assertEquals(order.filter((o) => o.startsWith("reserve")).length, 2, "one reservation per window");
  assertEquals(order.filter((o) => o.startsWith("fetch")).length, 2);
  assert(order.indexOf("reserve airport_departures route_search") < order.indexOf("fetch am"));
  assertEquals(calls, [
    { endpoint: "airport_departures", cls: "route_search", reserved: 1, remaining: 412 },
    { endpoint: "airport_departures", cls: "route_search", reserved: 1, remaining: 412 },
  ]);
  assertEquals(view.lastDecision?.pressure, 1, "the view remembers its last grant");
  assertEquals(p.lastDecision, null, "the provider itself made no call");

  // every endpoint goes through the same gate
  order.length = 0;
  await p.scoped({ budgetClass: "search" }).getFlight({ carrier: "6E", number: "1", date: "2026-12-05" });
  await p.scoped({ budgetClass: "lookup" }).getFlightsByRegistration("VT-ISR", "2026-12-05");
  await p.scoped({ budgetClass: "lookup" }).getAircraft("VT-ISR");
  await p.scoped({ budgetClass: "lookup" }).unsubscribe("sub1");
  assertEquals(order.filter((o) => o.startsWith("reserve")), [
    "reserve flight_by_number search",
    "reserve flight_by_registration lookup",
    "reserve aircraft_by_registration lookup",
    "reserve webhook_unsubscribe lookup",
  ]);
  assertEquals(order.filter((o) => o.startsWith("fetch")).length, 4);
});

Deno.test("adapter: a refused reservation sends nothing and logs no call", async () => {
  let fetched = 0, logged = 0;
  const p = adb(() => {
    fetched++;
    return Promise.resolve(new Response("[]", { status: 200 }));
  });
  p.onCall = () => logged++;
  p.beforeCall = () => Promise.reject(new ProviderBudgetError(decision("search", "day_budget")));
  const e = await assertRejects(
    () => p.scoped({ budgetClass: "search" }).getFlight({ carrier: "6E", number: "1", date: "2026-12-05" }),
    ProviderBudgetError,
  );
  assertEquals(e.decision.reason, "day_budget");
  assertEquals(e.code, "provider_budget");
  assert(e instanceof ProviderError && e.status === null && e.retryable === false);
  await assertRejects(() => p.getAirportDepartures("DEL", "2026-12-05T00:00", "2026-12-05T23:59"), ProviderBudgetError);
  await assertRejects(() => p.getAircraft("VT-ISR"), ProviderBudgetError);
  await assertRejects(() => p.subscribe({ carrier: "6E", number: "1", date: "2026-12-05" }, "https://x"), ProviderBudgetError);
  assertEquals(fetched, 0, "no request ever left");
  assertEquals(logged, 0);
});

Deno.test("adapter: the retry after a 429 reserves again and is refused once the breaker is open", async () => {
  let fetched = 0, reservations = 0, breakerOpen = false;
  const p = adb(() => {
    fetched++;
    return Promise.resolve(new Response("slow down", { status: 429 }));
  });
  p.onCall = (i) => {
    if (i.status === 429) breakerOpen = true; // what report_provider_result does
  };
  p.beforeCall = () => {
    if (breakerOpen) return Promise.reject(new ProviderBudgetError(decision("route_search", "breaker_open")));
    reservations++;
    return Promise.resolve(decision("route_search", null));
  };
  await assertRejects(
    () => p.scoped({ budgetClass: "route_search" }).getAirportDepartures("DEL", "2026-12-05T00:00", "2026-12-05T11:00"),
    ProviderBudgetError,
  );
  assertEquals(fetched, 1, "the retry was never sent");
  assertEquals(reservations, 1);
});

Deno.test("mock provider: scoped views share the call counter and go through beforeCall", async () => {
  const h = gated();
  const view = h.provider.scoped({ budgetClass: "search", userId: "u" });
  await view.getFlight({ carrier: "6E", number: "2341", date: DATE });
  assertEquals(h.provider.calls, 1);
  assertEquals(h.gate.reserved.map((r) => [r.cls, r.endpoint, r.ctx.userId]), [["search", "flight_by_number", "u"]]);
  h.gate.refuse.search = "class_reserve";
  await assertRejects(() => view.getFlight({ carrier: "6E", number: "2341", date: DATE }), ProviderBudgetError);
  assertEquals(h.provider.calls, 1, "a refused call is not a call");
});

// ---------- poller ----------

Deno.test("poll: classes per call site (pro poll, free poll, lookups)", async () => {
  const h = gated();
  const [free] = await searchFlight(h.deps, "u", { flight: "6E 2341", date: DATE });
  const [pro] = await searchFlight(h.deps, "u", { flight: "6E 2345", date: DATE });
  h.repo.track(free.id, tracker("f", false));
  h.repo.track(pro.id, tracker("p", true));
  h.clock.t = Date.parse(pro.sched_dep!) - 4 * 3600_000;
  h.gate.reserved.length = 0;
  await pollFlight(h.deps, (await h.repo.getFlight(free.id))!);
  await pollFlight(h.deps, (await h.repo.getFlight(pro.id))!);
  const by = (id: string) => h.gate.reserved.filter((r) => r.ctx.flightId === id).map((r) => `${r.cls}:${r.endpoint}`);
  assertEquals(by(free.id), ["poll_free:flight_by_number"]);
  const proCalls = by(pro.id);
  assertEquals(proCalls[0], "poll_pro:flight_by_number");
  assert(proCalls.includes("lookup:flight_by_registration"), `inbound lookup is class lookup: ${proCalls}`);
  assert(proCalls.includes("lookup:aircraft_by_registration"), `aircraft lookup is class lookup: ${proCalls}`);
  assert(proCalls.slice(1).every((c) => c.startsWith("lookup:")));
});

Deno.test("poll: a refused poll is deferred, not an error (no error count, no event, no push)", async () => {
  const h = gated();
  const [row] = await searchFlight(h.deps, "u", { flight: "6E 2341", date: DATE });
  h.repo.track(row.id, tracker("f", false));
  h.clock.t = Date.parse(row.sched_dep!) - 60 * 60_000;
  const before = (await h.repo.getFlight(row.id))!;
  const calls = h.provider.calls, events = h.repo.events.length, pushes = h.pusher.sent.length;
  h.gate.refuse.poll_free = "class_reserve";
  h.gate.retryAfterS = 40 * 60;

  const r = await pollFlight(h.deps, before);
  assertEquals(r, { ok: true, events: 0, deferred: true });
  const after = (await h.repo.getFlight(row.id))!;
  assertEquals(after.poll_error_count, before.poll_error_count, "not an error");
  assertEquals(after.last_polled_at, before.last_polled_at, "last_polled_at untouched");
  assertEquals(after.last_error, "provider_budget:class_reserve");
  assertEquals(after.lease_until, null);
  const wait = (Date.parse(after.next_poll_at!) - h.clock.t) / 60_000;
  assertEquals(wait, 40 + deferJitterMinutes(row.id));
  assertEquals(h.provider.calls, calls, "nothing sent");
  assertEquals(h.repo.events.length, events);
  assertEquals(h.pusher.sent.length, pushes);

  // the whole cycle counts it as deferred, not polled, not failed
  h.clock.t = Date.parse(after.next_poll_at!) + 1000;
  const stats = await runPollCycle(h.deps, 5_000);
  assertEquals([stats.polled, stats.deferred, stats.errors, stats.budget], [0, 1, 0, null]);

  // budget back: the next poll works and clears the note
  h.gate.refuse = {};
  h.clock.t = Date.parse((await h.repo.getFlight(row.id))!.next_poll_at!) + 1000;
  const ok = await runPollCycle(h.deps, 5_000);
  assertEquals([ok.polled, ok.deferred], [1, 0]);
  assertEquals((await h.repo.getFlight(row.id))!.last_error, null);
});

Deno.test("poll: defer minutes per reason", () => {
  const now = new Date(START);
  const d = (reason: BudgetReason, retryAfterS: number | null) => budgetDeferMinutes(decision("poll_free", reason, { retryAfterS }), now);
  assertEquals(d("breaker_open", 30), 5, "at least 5");
  assertEquals(d("breaker_open", 900), 15);
  assertEquals(d("breaker_open", 21600), 360);
  assertEquals(d("breaker_open", 99999), 360, "at most 360");
  assertEquals(d("kill_switch", 3600), 60);
  assertEquals(d("budget_unavailable", 300), 5);
  assertEquals(d("day_budget", 23040), 120, "at most two hours");
  assertEquals(d("class_reserve", 1500), 25);
  assertEquals(d("month_budget", 86400), 120);
  for (const id of ["a", "b", "00000000-0000-0000-0000-000000000001", crypto.randomUUID()]) {
    const j = deferJitterMinutes(id);
    assert(Number.isInteger(j) && j >= 0 && j <= 4, `jitter ${j}`);
    assertEquals(j, deferJitterMinutes(id), "stable per flight");
  }
  assertEquals([0, 1, 2].map((p) => stretchFor("poll_free", p as 0 | 1 | 2)), [1, 2, 3]);
  assertEquals([0, 1, 2].map((p) => stretchFor("poll_pro", p as 0 | 1 | 2)), [1, 1, 1.5]);
  assertEquals(stretchFor("lookup", 2), 1);
});

Deno.test("poll: refused lookups do not fail the poll; inbound_checked_at and the aircraft table stay untouched", async () => {
  const h = gated();
  const [row] = await searchFlight(h.deps, "u", { flight: "6E 2345", date: DATE });
  h.repo.track(row.id, tracker("p", true));
  h.clock.t = Date.parse(row.sched_dep!) - 4 * 3600_000;
  h.gate.refuse.lookup = "class_reserve";
  h.gate.reserved.length = 0;

  const r = await pollFlight(h.deps, (await h.repo.getFlight(row.id))!);
  assertEquals(r.ok, true);
  assertEquals(r.deferred, undefined);
  const after = (await h.repo.getFlight(row.id))!;
  assert(after.aircraft_reg, "the mock gives this flight a tail");
  assertEquals(after.inbound_checked_at ?? null, null, "a refused lookup is not a check");
  assertEquals(after.inbound_flight_id ?? null, null);
  assertEquals(h.repo.aircraft.size, 0, "no empty aircraft row");
  assertEquals(after.poll_error_count, 0);
  assertEquals(h.gate.reserved.map((x) => x.cls), ["poll_pro"], "only the poll itself was paid");

  // lookups allowed again: the very next poll does them
  h.gate.refuse = {};
  await pollFlight(h.deps, after);
  const linked = (await h.repo.getFlight(row.id))!;
  assert(linked.inbound_checked_at, "now it was checked");
  assertEquals(h.repo.aircraft.size, 1);
});

Deno.test("cycle: claims nothing while even Pro polls are refused; the other steps still run", async () => {
  for (const reason of ["kill_switch", "breaker_open", "month_budget", "budget_unavailable"] as BudgetReason[]) {
    const h = gated();
    const [row] = await searchFlight(h.deps, "u", { flight: "6E 2341", date: DATE });
    h.repo.track(row.id, tracker("p", true));
    h.clock.t = Date.parse(row.sched_dep!) - 30 * 60_000;
    const before = (await h.repo.getFlight(row.id))!;
    const calls = h.provider.calls;
    let alertsRun = 0;
    h.deps.sendOpsAlerts = () => Promise.resolve(++alertsRun);
    h.gate.refuse.poll_pro = reason;
    const stats = await runPollCycle(h.deps, 5_000);
    assertEquals(stats.budget, reason);
    assertEquals([stats.batches, stats.polled, stats.deferred, stats.errors], [0, 0, 0, 0], reason);
    assertEquals(h.provider.calls, calls);
    assertEquals(await h.repo.getFlight(row.id), before, "the row was not claimed (no lease, same next_poll_at)");
    assertEquals(alertsRun, 1, "alerts are sent first, also when polling is paused");
    assertEquals(stats.alerts, 1);
  }
  // day_budget / class_reserve concern single flights: the cycle runs and defers them one by one
  const h = gated();
  const [row] = await searchFlight(h.deps, "u", { flight: "6E 2341", date: DATE });
  h.repo.track(row.id, tracker("p", true));
  h.clock.t = Date.parse(row.sched_dep!) - 30 * 60_000;
  h.gate.refuse.poll_pro = "day_budget";
  h.deps.sendOpsAlerts = () => Promise.reject(new Error("alert endpoint down"));
  const stats = await runPollCycle(h.deps, 5_000);
  assertEquals([stats.budget, stats.deferred, stats.polled, stats.alerts], [null, 1, 0, 0], "a failing alert step never fails the cycle");
});

Deno.test("poll: budget pressure stretches the next poll of a free flight, less so a Pro flight", async () => {
  const next = async (isPro: boolean, pressure: 0 | 1 | 2) => {
    const h = gated();
    const [row] = await searchFlight(h.deps, "u", { flight: "6E 2341", date: DATE });
    h.repo.track(row.id, tracker("x", isPro));
    h.clock.t = Date.parse(row.sched_dep!) - 80 * 60_000; // gate window: lite 15 min, full 2 min
    h.gate.pressure = pressure;
    h.gate.refuse.lookup = "class_reserve";
    await pollFlight(h.deps, (await h.repo.getFlight(row.id))!);
    return (Date.parse((await h.repo.getFlight(row.id))!.next_poll_at!) - h.clock.t) / 60_000;
  };
  assertEquals(await next(false, 0), 15);
  assertEquals(await next(false, 1), 30);
  assertEquals(await next(false, 2), 45);
  const full = await next(true, 0);
  assertEquals(await next(true, 1), full, "Pro is not stretched at pressure 1");
  assertEquals(await next(true, 2), full * 1.5);
});

// ---------- search ----------

Deno.test("search: refused by the budget → cached rows when there are any, else provider_budget", async () => {
  const h = gated();
  const [row] = await searchFlight(h.deps, "u1", { flight: "6E 2341", date: DATE });
  const calls = h.provider.calls;
  h.clock.advance(7 * 60); // the cache is stale now
  h.gate.refuse.search = "class_reserve";
  h.gate.retryAfterS = 1234;

  // cached rows are still returned, without a provider call
  const again = await searchFlight(h.deps, "u2", { flight: "6E 2341", date: DATE });
  assertEquals(again.map((r) => r.id), [row.id]);
  assertEquals(h.provider.calls, calls);

  // nothing cached → provider_budget with the friendly message and the retry time
  const e = await assertRejects(() => searchFlight(h.deps, "u2", { flight: "6E 2350", date: DATE }), SearchError);
  assertEquals([e.code, e.message, e.retryAfterS], ["provider_budget", BUDGET_MESSAGE, 1234]);
  assert(!/limit/i.test(e.message), "never says limit");
  const past = await assertRejects(() => searchPastFlight(h.deps, "u2", { flight: "6E 2350", date: "2026-11-01" }), SearchError);
  assertEquals(past.code, "provider_budget");
  assertEquals(h.provider.calls, calls);

  // the HTTP answer: 503 with Retry-After
  const res = budgetResponse(e.message, e.retryAfterS);
  assertEquals(res.status, 503);
  assertEquals(res.headers.get("retry-after"), "1234");
  assertEquals(await res.json(), { error: "provider_budget", message: BUDGET_MESSAGE, retry_after_s: 1234 });
  assertEquals(budgetResponse("m", null).headers.get("retry-after"), "1800");
});

Deno.test("search: a refused search does not cost the user one of their daily searches", async () => {
  const h = gated();
  let reservedUnits = 0;
  h.deps.repo = withSearchQuota(h.repo, () => {
    reservedUnits++;
    return Promise.resolve(true);
  }, 10);
  h.gate.refuse.search = "month_budget";
  await assertRejects(() => searchFlight(h.deps, "u", { flight: "6E 2341", date: DATE }), SearchError);
  await assertRejects(() => searchPastFlight(h.deps, "u", { flight: "6E 2341", date: "2026-11-01" }), SearchError);
  assertEquals(reservedUnits, 0, "the read-only check comes before reserve_search_quota");
  assertEquals(h.gate.checks, ["search", "search"]);
  h.gate.refuse = {};
  await searchFlight(h.deps, "u", { flight: "6E 2341", date: DATE });
  assertEquals(reservedUnits, 1);
  // a fresh cache needs neither the check nor a unit
  h.gate.checks.length = 0;
  await searchFlight(h.deps, "u", { flight: "6E 2341", date: DATE });
  assertEquals([reservedUnits, h.gate.checks.length], [1, 0]);
});

Deno.test("search: the check passes but the binding reservation is refused → still provider_budget", async () => {
  const h = gated();
  const gate = h.gate;
  gate.check = (cls) => Promise.resolve(decision(cls, null)); // the cheap look says yes
  gate.refuse.search = "day_budget"; // the adapter's reservation says no
  const e = await assertRejects(() => searchFlight(h.deps, "u", { flight: "6E 2341", date: DATE }), SearchError);
  assertEquals(e.code, "provider_budget");
  assertEquals(h.provider.calls, 0);
});

function routeStore(cache: RouteCacheEntry | null) {
  const s = { reserved: 0, saved: 0 };
  const store: RouteSearchStore = {
    getCache: () => Promise.resolve(cache),
    putCache: () => Promise.resolve(),
    reserveUnits: (cost) => {
      s.reserved += cost;
      return Promise.resolve(true);
    },
    saveLegs: (rows) => {
      s.saved += rows.length;
      return Promise.resolve(rows.map((r, i) => ({ ...r, id: `leg-${i}` })) as never);
    },
  };
  return { store, s };
}

Deno.test("route search: refused → no units spent, no call; a stale cache entry is still served", async () => {
  const DAY = "2026-11-22";
  const h = gated();
  h.gate.refuse.route_search = "class_reserve";
  h.gate.retryAfterS = 600;
  const none = routeStore(null);
  const e = await assertRejects(
    () => searchRoute(h.deps, none.store, { dep: "DEL", arr: "BOM", date: DAY }, { userId: "u" }),
    SearchError,
  );
  assertEquals([e.code, e.retryAfterS], ["provider_budget", 600]);
  assertEquals([none.s.reserved, h.provider.calls], [0, 0]);

  // stale cache: served as before
  const fresh = gated();
  const live = routeStore(null);
  let payload: RouteCacheEntry["payload"] = [];
  live.store.putCache = (_d, _date, p) => {
    payload = p;
    return Promise.resolve();
  };
  await searchRoute(fresh.deps, live.store, { dep: "DEL", arr: "BOM", date: DAY }, { userId: "u" });
  assert(payload.length > 0);
  assertEquals(fresh.gate.reserved.map((r) => [r.cls, r.ctx.userId]), [["route_search", "u"]]);
  const stale = routeStore({ payload, fetchedAt: new Date(Date.parse(START) - 7 * 3600_000).toISOString() });
  const page = await searchRoute(h.deps, stale.store, { dep: "DEL", arr: "BOM", date: DAY }, { userId: "u" });
  assert(page.rows.length > 0, "stale day served");
  assertEquals([stale.s.reserved, h.provider.calls], [0, 0]);

  // check passes, the adapter's reservation is refused → provider_budget (the units were reserved: accepted race)
  const race = gated();
  race.gate.check = (cls) => Promise.resolve(decision(cls, null));
  race.gate.refuse.route_search = "day_budget";
  const r = routeStore(null);
  const e2 = await assertRejects(() => searchRoute(race.deps, r.store, { dep: "DEL", date: DAY }), SearchError);
  assertEquals(e2.code, "provider_budget");
  assertEquals(race.provider.calls, 0);
});

Deno.test("email import: provider_budget from search stops the import with search_provider_budget", async () => {
  let searches = 0;
  const deps: InboundDeps = {
    secret: "s",
    findUser: () => Promise.resolve(null),
    parse: () =>
      Promise.resolve({
        ok: true,
        ticket: {
          pnr: "ABC123",
          flights: [
            { flight: "6E 2341", date: "2026-12-12", from: "DEL", to: "BOM" },
            { flight: "6E 2342", date: "2026-12-15", from: "BOM", to: "DEL" },
          ],
        },
      }),
    search: () => {
      searches++;
      return Promise.resolve({ ok: false, error: "provider_budget" });
    },
    track: () => Promise.resolve("added"),
    record: () => Promise.resolve(),
    notify: () => Promise.resolve(),
    log: () => {},
  };
  const out = await importEmail(deps, { userId: "u", isPro: true, alertLanguage: null }, {
    to: "trips+abcdefghjk@in.flightnudge.com", from: "x@example.com", subject: "s",
    text: "Flight 6E 2341 on 12 Dec 2026 DEL to BOM", html: "", attachments: [],
  });
  assertEquals([out.status, out.error, out.flightsAdded], ["error", "search_provider_budget", 0]);
  assertEquals(searches, 1, "stops at the first refusal");
});

// ---------- the gate itself ----------

Deno.test("gate: RPC rows map to decisions; anything unclear is a refusal", () => {
  assertEquals(
    decisionFromRow({ granted: true, reason: null, class: "poll_free", units: 1, month_remaining: 411, day_remaining: 22, pressure: 1, retry_after_s: null }, "poll_free"),
    { granted: true, reason: null, class: "poll_free", units: 1, monthRemaining: 411, dayRemaining: 22, pressure: 1, retryAfterS: null },
  );
  assertEquals(
    decisionFromRow({ granted: false, reason: "day_budget", class: "search", units: 1, month_remaining: 300, day_remaining: 7, pressure: 1, retry_after_s: 23040 }, "search"),
    { granted: false, reason: "day_budget", class: "search", units: 1, monthRemaining: 300, dayRemaining: 7, pressure: 1, retryAfterS: 23040 },
  );
  for (const bad of [null, "yes", [], {}, { granted: "true" }, { granted: false }, { granted: false, reason: "whatever" }]) {
    const d = decisionFromRow(bad, "search");
    assertEquals([d.granted, d.reason, d.retryAfterS], [false, "budget_unavailable", 300]);
  }
});

Deno.test("gate: an RPC failure fails closed (no provider call), and report never throws", async () => {
  const logs: string[] = [];
  const log = (m: string, x?: Record<string, unknown>) => logs.push(m + JSON.stringify(x ?? {}));
  const failing = [
    { rpc: () => Promise.resolve({ data: null, error: { message: "connection refused" } }) },
    { rpc: () => Promise.reject(new Error("fetch failed")) },
    { rpc: () => Promise.resolve({ data: "garbage", error: null }) },
  ];
  for (const db of failing) {
    const gate = supabaseBudgetGate(db, log);
    const d = await gate.reserve({ budgetClass: "poll_pro" }, "flight_by_number");
    assertEquals([d.granted, d.reason, d.retryAfterS], [false, "budget_unavailable", 300]);
    assertEquals((await gate.check("search")).reason, "budget_unavailable");
    await gate.report("flight_by_number", 200); // must not throw

    const h = makeDeps(START);
    h.deps.budget = gate;
    h.provider.beforeCall = async ({ endpoint, ctx }) => {
      const r = await gate.reserve(ctx ?? { budgetClass: "lookup" }, endpoint);
      if (!r.granted) throw new ProviderBudgetError(r);
      return r;
    };
    const e = await assertRejects(() => searchFlight(h.deps, "u", { flight: "6E 2341", date: DATE }), SearchError);
    assertEquals(e.code, "provider_budget");
    assertEquals(h.provider.calls, 0);
  }

  // the arguments the real RPCs get
  const seen: [string, Record<string, unknown> | undefined][] = [];
  const gate = supabaseBudgetGate({
    rpc: (fn, args) => {
      seen.push([fn, args]);
      return Promise.resolve({ data: { granted: true, reason: null, units: 2, month_remaining: 9, day_remaining: 3, pressure: 2, retry_after_s: null }, error: null });
    },
  });
  const ok = await gate.reserve({ budgetClass: "route_search", userId: "u1", flightId: null }, "airport_departures", 2);
  assertEquals([ok.granted, ok.units, ok.pressure, ok.class], [true, 2, 2, "route_search"]);
  await gate.check("lookup");
  await gate.report("airport_departures", null, 412, 600);
  assertEquals(seen, [
    ["reserve_provider_units", { p_class: "route_search", p_endpoint: "airport_departures", p_calls: 2, p_user: "u1", p_flight: null }],
    ["provider_budget_check", { p_class: "lookup" }],
    ["report_provider_result", { p_endpoint: "airport_departures", p_status: null, p_remaining: 412, p_limit: 600 }],
  ]);
});

Deno.test("gate: which providers are capped", async () => {
  const real = new FakeGate();
  const env = (o: Record<string, string>) => (k: string) => o[k];
  assertEquals(chooseGate("aerodatabox", env({}), () => real), real);
  assertEquals(chooseGate("mock", env({}), () => real), openGate, "local development is not capped");
  assertEquals(chooseGate("mock", env({ BUDGET_ENFORCE_MOCK: "true" }), () => real), real);
  assertEquals(chooseGate("unconfigured", env({ BUDGET_ENFORCE_MOCK: "true" }), () => real), openGate);
  assertEquals((await openGate.reserve({ budgetClass: "lookup" }, "x", 2)).granted, true);
  assertEquals((await openGate.check("search")).granted, true);
});

// ---------- owner alerts ----------

const ALERT = {
  id: 7, kind: "budget_month", dedupe_key: "budget_month:2026-12-01:80",
  payload: { threshold: 80, used: 432, budget: 540, remaining: 108, period_start: "2026-12-01", period_end: "2027-01-01" },
};

function alertsDb(rows: unknown[]) {
  const calls: [string, Record<string, unknown> | undefined][] = [];
  return {
    calls,
    rpc(fn: string, args?: Record<string, unknown>) {
      calls.push([fn, args]);
      return Promise.resolve({ data: fn === "claim_ops_alerts" ? rows : null, error: null });
    },
  };
}

Deno.test("alerts: texts", () => {
  assertEquals(
    opsAlertText("budget_month", ALERT.payload),
    "FlightNudge: flight-data budget at 80% (432 of 540 units, month from 1 Dec). Remaining 108.",
  );
  assertEquals(
    opsAlertText("budget_month", { ...ALERT.payload, threshold: 100, used: 540, remaining: 0 }),
    "FlightNudge: flight-data budget used up (540 of 540 units, month from 1 Dec). Free polls and searches are paused until 1 Jan.",
  );
  assertEquals(opsAlertText("budget_day", { day: "2026-12-08", used: 36, budget: 36 }), "FlightNudge: today's flight-data budget is used up (36 units).");
  assertEquals(
    opsAlertText("breaker_open", { reason: "rate_limited", status: 429, open_until: "2026-12-08T14:05:00+00:00" }),
    "FlightNudge: flight-data provider is failing (rate_limited, HTTP 429). Calls paused until 14:05 on 8 Dec UTC.",
  );
  assertEquals(
    opsAlertText("breaker_open", { reason: "errors", status: null, open_until: "2026-12-08T14:05:00Z" }),
    "FlightNudge: flight-data provider is failing (errors, no answer). Calls paused until 14:05 on 8 Dec UTC.",
  );
  assertEquals(opsAlertBody(ALERT, "12345"), {
    text: "FlightNudge: flight-data budget at 80% (432 of 540 units, month from 1 Dec). Remaining 108.",
    kind: "budget_month", threshold: 80, used: 432, budget: 540, remaining: 108,
    period_start: "2026-12-01", period_end: "2027-01-01", chat_id: "12345",
  });
  assertEquals("chat_id" in opsAlertBody(ALERT, undefined), false);
});

Deno.test("alerts: 2xx marks sent, 500 keeps it, no URL claims nothing, the URL is never logged", async () => {
  const URL_SECRET = "https://api.telegram.org/botSECRET-TOKEN-123/sendMessage";
  const logs: string[] = [];
  const log = (m: string, x?: Record<string, unknown>) => logs.push(m + JSON.stringify(x ?? {}));
  const env = (o: Record<string, string>) => (k: string) => o[k];

  // no URL → nothing is claimed, the alerts wait
  const idle = alertsDb([ALERT]);
  assertEquals(await sendPendingOpsAlerts(idle, env({}), () => Promise.reject(new Error("must not be called")), log), 0);
  assertEquals(idle.calls, []);
  assertEquals(await sendPendingOpsAlerts(idle, env({ OPS_ALERT_WEBHOOK_URL: "http://plain.example" }), fetch, log), 0);
  assertEquals(idle.calls, [], "only https");

  // 2xx → marked sent
  const posts: { url: string; body: Record<string, unknown>; type: string | null }[] = [];
  const okDb = alertsDb([ALERT]);
  const sent = await sendPendingOpsAlerts(okDb, env({ OPS_ALERT_WEBHOOK_URL: URL_SECRET, OPS_ALERT_CHAT_ID: "42" }), (url, init) => {
    posts.push({ url: String(url), body: JSON.parse(String(init?.body)), type: new Headers(init?.headers).get("content-type") });
    return Promise.resolve(new Response('{"ok":true}', { status: 200 }));
  }, log);
  assertEquals(sent, 1);
  assertEquals(posts.length, 1);
  assertEquals([posts[0].url, posts[0].type, posts[0].body.chat_id, posts[0].body.kind], [URL_SECRET, "application/json", "42", "budget_month"]);
  assertEquals(okDb.calls, [["claim_ops_alerts", { p_limit: 5 }], ["mark_ops_alert", { p_id: 7, p_error: null }]]);

  // 500 → kept, with a short error
  const badDb = alertsDb([ALERT]);
  assertEquals(await sendPendingOpsAlerts(badDb, env({ OPS_ALERT_WEBHOOK_URL: URL_SECRET }), () => Promise.resolve(new Response("no", { status: 500 })), log), 0);
  assertEquals(badDb.calls[1], ["mark_ops_alert", { p_id: 7, p_error: "HTTP 500" }]);

  // network error whose message contains the URL → only "network" is stored
  const netDb = alertsDb([ALERT, { ...ALERT, id: 8 }]);
  let n = 0;
  const got = await sendPendingOpsAlerts(netDb, env({ OPS_ALERT_WEBHOOK_URL: URL_SECRET }), () => {
    if (n++ === 0) return Promise.reject(new TypeError(`error sending request for url (${URL_SECRET})`));
    return Promise.resolve(new Response(null, { status: 204 }));
  }, log);
  assertEquals(got, 1, "one failed, the next one was still sent");
  assertEquals(netDb.calls.slice(1), [
    ["mark_ops_alert", { p_id: 7, p_error: "network" }],
    ["mark_ops_alert", { p_id: 8, p_error: null }],
  ]);

  // a failing claim never throws
  const broken = { rpc: () => Promise.reject(new Error(`boom ${URL_SECRET}`)) };
  assertEquals(await sendPendingOpsAlerts(broken, env({ OPS_ALERT_WEBHOOK_URL: URL_SECRET }), fetch, log), 0);

  assert(logs.length > 0);
  for (const line of logs) assert(!line.includes("SECRET-TOKEN") && !line.includes("telegram"), `URL leaked: ${line}`);
});

Deno.test("budget legacy entry point retains the RPC adapter and client contract", async () => {
  const client: BudgetRpcClient = { rpc: () => Promise.resolve({ data: null, error: null }) };
  assertEquals((await supabaseBudgetGate(client).check("lookup")).granted, false);
});
