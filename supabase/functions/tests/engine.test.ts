import { assert, assertEquals, assertRejects } from "@std/assert";
import { ingest, maybeLinkInbound, runPollCycle, SearchError, searchFlight, parseFlightNumber, handleWebhook } from "../_shared/engine.ts";
import { MockProvider } from "../_shared/providers/mock.ts";
import { makeDeps, runUntil, snap } from "./helpers.ts";
import type { FlightDataProvider } from "../_shared/providers/provider.ts";

const DATE = "2026-11-25";
const START = "2026-11-21T00:00:00Z"; // > 72h before every mock departure on DATE

/** Simulate one flight end-to-end: search → free+pro users track → poll every 30s until done. */
async function simulateFlight(n: number) {
  const h = makeDeps(START);
  const [row] = await searchFlight(h.deps, "searcher", { flight: `6E ${n}`, date: DATE });
  h.repo.track(row.id, { userId: "free", isPro: false, prefs: {}, devices: [{ id: "d1", token: "tok-free-xxxxxxxxxxxxxxxx" }] });
  h.repo.track(row.id, { userId: "pro", isPro: true, prefs: {}, devices: [{ id: "d2", token: "tok-pro-xxxxxxxxxxxxxxxxx" }] });
  const callsBefore = h.provider.calls;
  await runUntil(h, "2026-11-26T06:00:00Z", 0.5, (d) => runPollCycle(d, 5_000));
  const alertsFor = (tok: string) =>
    h.pusher.sent.filter((m) => m.token === tok && m.data?.kind === "alert").map((m) => m.data!.event_type);
  return {
    h, row,
    free: alertsFor("tok-free-xxxxxxxxxxxxxxxx"),
    pro: alertsFor("tok-pro-xxxxxxxxxxxxxxxxx"),
    calls: h.provider.calls - callsBefore,
    final: (await h.repo.getFlight(row.id))!,
  };
}

// P3 adds the free timeline milestones GATE_CLOSED, TAKEOFF and AT_GATE to every full journey.
const BASE = ["GATE_ASSIGNED", "BOARDING", "GATE_CLOSED", "DEPARTED", "TAKEOFF", "LANDED", "AT_GATE", "BELT_ASSIGNED"];

Deno.test("scenario 0 (on time): full journey, each alert exactly once, polling stops", async () => {
  const r = await simulateFlight(2340);
  assertEquals(r.free, BASE);
  assertEquals(r.pro, BASE);
  assertEquals(r.final.next_poll_at, null, "polling stopped after belt window");
  assertEquals(r.final.status, "arrived");
  // Budget: one free+one Pro tracker, incl. the inbound leg for "Where's my plane".
  assert(r.calls <= 180, `API calls per flight too high: ${r.calls}`);
  console.log(`  on-time flight with a Pro tracker: ${r.calls} provider calls total (shared by ALL trackers)`);
});

Deno.test("scenario 3 (delayed 45 → 70)", async () => {
  const r = await simulateFlight(2343);
  assertEquals(r.free, ["DELAY", "GATE_ASSIGNED", "DELAY", ...BASE.slice(1)]);
  const delays = r.h.pusher.sent.filter((m) => m.data?.event_type === "DELAY" && m.token.startsWith("tok-free"));
  assert(delays[0].data!.title.includes("45"), delays[0].data!.title);
  assert(delays[1].data!.title.includes("70"), delays[1].data!.title);
});

Deno.test("scenario 4 (delay reduced)", async () => {
  const r = await simulateFlight(2344);
  // delay 60 at T-4h, gate at T-2h, reduced to 25 at T-90m
  assertEquals(r.free.slice(0, 3), ["DELAY", "GATE_ASSIGNED", "DELAY_REDUCED"]);
});

Deno.test("scenario 5 (gate change) — pushed within one poll interval", async () => {
  const r = await simulateFlight(2345);
  assertEquals(r.free, ["GATE_ASSIGNED", "GATE_CHANGE", ...BASE.slice(1)]);
  const ev = r.h.repo.events.find((e) => e.type === "GATE_CHANGE")!;
  const sched = Date.parse(r.final.sched_dep!);
  const latencyMin = (Date.parse(ev.at) - (sched - 50 * 60_000)) / 60_000; // mock changes gate at T-50m
  console.log(`  gate change latency: ${latencyMin.toFixed(1)} min (Pro cadence in gate window = 2 min)`);
  assert(latencyMin <= 2.5, `gate change too slow: ${latencyMin} min`);
  const msg = r.h.pusher.sent.find((m) => m.data?.event_type === "GATE_CHANGE")!;
  const n = msg.android!.notification as Record<string, string>;
  assertEquals(n.channel_id, "flight_critical");
  assertEquals(msg.android!.priority, "HIGH");
});

Deno.test("scenario 6 (cancelled) — single alert, polling winds down", async () => {
  const r = await simulateFlight(2346);
  assertEquals(r.free, ["CANCELLED"]);
  assertEquals(r.final.status, "cancelled");
  assertEquals(r.final.next_poll_at, null);
});

Deno.test("inbound provider falls back to the prior local flight date across New Year", async () => {
  const h = makeDeps("2026-12-31T19:00:00Z");
  // Published as Jan 1 in Bengaluru, though its scheduled departure instant is still Dec 31 UTC.
  const outbound = snap({
    date: "2027-01-01",
    depIata: "BLR",
    arrIata: "DEL",
    schedDep: "2026-12-31T20:00:00Z",
    schedArr: "2026-12-31T22:30:00Z",
  });
  const prior = snap({
    number: "2342",
    date: "2026-12-31",
    depIata: "BOM",
    arrIata: "BLR",
    schedDep: "2026-12-31T17:00:00Z",
    schedArr: "2026-12-31T18:30:00Z",
  });
  const { row } = await ingest(h.deps, null, outbound, "search");
  const calls: Array<[string, string]> = [];
  h.provider.getFlightsByRegistration = (reg, date) => {
    calls.push([reg, date]);
    return Promise.resolve(date === prior.date ? [prior] : []);
  };

  await maybeLinkInbound(h.deps, { ...row, pro_tracker_count: 1 });

  assertEquals(calls, [["VT-ISR", "2027-01-01"], ["VT-ISR", "2026-12-31"]]);
  const linked = (await h.repo.getFlight(row.id))?.inbound_flight_id;
  assert(linked, "previous-date leg should be linked");
  assertEquals((await h.repo.getFlight(linked))?.flight_date, prior.date);
});

Deno.test("scenario 7 (inbound late) — Pro warned BEFORE the airline delay; free user is not", async () => {
  const r = await simulateFlight(2347);
  assert(r.pro.includes("INBOUND_LATE"), `pro alerts: ${r.pro}`);
  assert(!r.free.includes("INBOUND_LATE"), "free user must not get Pro alert");
  assert(r.pro.indexOf("INBOUND_LATE") < r.pro.indexOf("DELAY"), "inbound warning must come before the official delay");
  const inboundEv = r.h.repo.events.find((e) => e.type === "INBOUND_LATE")!;
  const delayEv = r.h.repo.events.find((e) => e.type === "DELAY")!;
  const leadMin = (Date.parse(delayEv.at) - Date.parse(inboundEv.at)) / 60_000;
  console.log(`  inbound-late warning arrived ${leadMin.toFixed(0)} min before the airline's delay`);
  assert(r.final.inbound_flight_id, "inbound leg linked");
  assertEquals((r.final.prediction as Record<string, unknown>).inboundReg, "VT-M2347");
});

Deno.test("scenario 8 (belt change) and 9 (diverted)", async () => {
  const b = await simulateFlight(2348);
  assertEquals(b.free.slice(-2), ["BELT_ASSIGNED", "BELT_CHANGE"]);
  const d = await simulateFlight(2349);
  assert(d.free.includes("DIVERTED"), `diverted alerts: ${d.free}`);
  assertEquals(d.final.arr_iata, "BLR"); // HYD→MAA diverted to BLR
});

Deno.test("cost: free-only flight stays within budget", async () => {
  const h = makeDeps(START);
  const [row] = await searchFlight(h.deps, "u", { flight: "6E 2340", date: DATE });
  h.repo.track(row.id, { userId: "f", isPro: false, prefs: {}, devices: [{ id: "d", token: "tok-f-xxxxxxxxxxxxxxxxxxxx" }] });
  await runUntil(h, "2026-11-26T06:00:00Z", 0.5, (d) => runPollCycle(d, 5_000));
  console.log(`  on-time flight, free trackers only: ${h.provider.calls} provider calls`);
  assert(h.provider.calls <= 25, `free flight calls: ${h.provider.calls}`);
});

Deno.test("muted alert types are respected per user", async () => {
  const h = makeDeps(START);
  const [row] = await searchFlight(h.deps, "u", { flight: "6E2340", date: DATE });
  h.repo.track(row.id, { userId: "m", isPro: false, prefs: { DEPARTED: false, LANDED: false }, devices: [{ id: "d", token: "tok-m-xxxxxxxxxxxxxxxxxxxx" }] });
  await runUntil(h, "2026-11-26T06:00:00Z", 1, (d) => runPollCycle(d, 5_000));
  const got = h.pusher.sent.filter((m) => m.data?.kind === "alert").map((m) => m.data!.event_type);
  assertEquals(got, ["GATE_ASSIGNED", "BOARDING", "GATE_CLOSED", "TAKEOFF", "AT_GATE", "BELT_ASSIGNED"]);
});

Deno.test("untracked flights are never polled (cost)", async () => {
  const h = makeDeps(START);
  await searchFlight(h.deps, "u", { flight: "6E 2341", date: DATE });
  const before = h.provider.calls;
  await runUntil(h, "2026-11-26T06:00:00Z", 5, (d) => runPollCycle(d, 5_000));
  assertEquals(h.provider.calls, before);
});

Deno.test("search: input parsing, cache, rate limit, not found", async () => {
  assertEquals(parseFlightNumber("6e-0234"), { carrier: "6E", number: "234" });
  assertEquals(parseFlightNumber("AI 101A"), { carrier: "AI", number: "101A" });
  assertEquals(parseFlightNumber("12 345"), null);
  const h = makeDeps(START);
  await searchFlight(h.deps, "u1", { flight: "QP 1372", date: DATE });
  const c = h.provider.calls;
  await searchFlight(h.deps, "u2", { flight: "QP1372", date: DATE });
  assertEquals(h.provider.calls, c, "second search served from cache");
  await assertRejects(() => searchFlight(h.deps, "u1", { flight: "6E 9999", date: DATE }), SearchError, "No flight");
  await assertRejects(() => searchFlight(h.deps, "u1", { flight: "6E 1", date: "2030-01-01" }), SearchError, "Date");
  // rate limit: provider calls are logged with userId by the per-request provider (simulate)
  for (let i = 0; i < 30; i++) await h.repo.logProviderCall({ provider: "mock", endpoint: "x", status: 200, units: 1, durationMs: 0, userId: "abuser" });
  await assertRejects(() => searchFlight(h.deps, "abuser", { flight: "SG 8", date: DATE }), SearchError, "Too many");
});

Deno.test("provider outage → backoff, then recovers without duplicate alerts", async () => {
  const h = makeDeps(START);
  const [row] = await searchFlight(h.deps, "u", { flight: "6E 2345", date: DATE });
  h.repo.track(row.id, { userId: "x", isPro: false, prefs: {}, devices: [{ id: "d", token: "tok-x-xxxxxxxxxxxxxxxxxxxx" }] });
  const real = h.deps.provider;
  let down = false;
  const flaky: FlightDataProvider = {
    name: "mock", supportsWebhooks: false,
    getFlight: (k) => (down ? Promise.reject(new Error("503")) : real.getFlight(k)),
    getFlightsByRegistration: (r, d) => real.getFlightsByRegistration(r, d),
    getAirportDepartures: (i, f, t) => real.getAirportDepartures(i, f, t),
  };
  h.deps.provider = flaky;
  // outage from T-60m to T-40m (straddles the gate change at T-50m)
  const S = Date.parse(row.sched_dep!);
  await runUntil(h, new Date(S - 60 * 60_000).toISOString(), 1, (d) => runPollCycle(d, 5_000));
  down = true;
  await runUntil(h, new Date(S - 40 * 60_000).toISOString(), 0.5, (d) => runPollCycle(d, 5_000));
  const f = (await h.repo.getFlight(row.id))!;
  assert(f.poll_error_count > 0 && f.last_error, "errors recorded");
  down = false;
  await runUntil(h, "2026-11-26T06:00:00Z", 1, (d) => runPollCycle(d, 5_000));
  const got = h.pusher.sent.filter((m) => m.data?.kind === "alert").map((m) => m.data!.event_type);
  // Free plan: the first gate the flight sees after the outage is the changed one, so it arrives as GATE_ASSIGNED.
  assertEquals(new Set(got).size, got.length, "no duplicate alerts");
  for (const t of ["GATE_ASSIGNED", "DEPARTED", "LANDED"]) assert(got.includes(t), `${t} after recovery`);
});

Deno.test("webhook + poll race on the same change → exactly one push", async () => {
  const h = makeDeps(START);
  const [row] = await searchFlight(h.deps, "u", { flight: "6E 2345", date: DATE });
  h.repo.track(row.id, { userId: "x", isPro: false, prefs: {}, devices: [{ id: "d", token: "tok-x-xxxxxxxxxxxxxxxxxxxx" }] });
  const S = Date.parse(row.sched_dep!);
  await runUntil(h, new Date(S - 49 * 60_000).toISOString(), 1, (d) => runPollCycle(d, 5_000));
  // provider "webhook" delivering the same snapshot the poll already ingested
  const snaps = await new MockProvider(h.clock.now).getFlight({ carrier: "6E", number: "2345", date: DATE });
  h.deps.provider = { ...h.deps.provider, name: "mock", supportsWebhooks: true, parseWebhook: () => snaps } as FlightDataProvider;
  const res = await handleWebhook(h.deps, {});
  assertEquals(res.matched, 1);
  const gateChanges = h.pusher.sent.filter((m) => m.data?.event_type === "GATE_CHANGE");
  assertEquals(gateChanges.length, 1);
});

Deno.test("invalid FCM token is deleted", async () => {
  const h = makeDeps(START);
  const [row] = await searchFlight(h.deps, "u", { flight: "6E 2340", date: DATE });
  h.repo.track(row.id, { userId: "x", isPro: false, prefs: {}, devices: [{ id: "d", token: "dead-token-xxxxxxxxxxxxxx" }] });
  h.deps.pusher = { send: () => Promise.resolve({ ok: false, invalidToken: true, error: "404 UNREGISTERED" }) };
  await runUntil(h, "2026-11-25T23:00:00Z", 2, (d) => runPollCycle(d, 5_000));
  assertEquals((await h.repo.getRecipients(row.id)).length, 0);
});

Deno.test("review fix: stale webhook (older providerUpdatedAt) cannot overwrite newer data or alert", async () => {
  const h = makeDeps(START);
  const [row] = await searchFlight(h.deps, "u", { flight: "6E 2345", date: DATE });
  h.repo.track(row.id, { userId: "x", isPro: false, prefs: {}, devices: [{ id: "d", token: "tok-x-xxxxxxxxxxxxxxxxxxxx" }] });
  const S = Date.parse(row.sched_dep!);
  // free plan (free tracker only): the T-60m poll is the first one that sees the gate
  await runUntil(h, new Date(S - 55 * 60_000).toISOString(), 1, (d) => runPollCycle(d, 5_000)); // gate known
  const old = (await new MockProvider(() => new Date(S - 200 * 60_000)).getFlight({ carrier: "6E", number: "2345", date: DATE }))[0];
  h.deps.provider = { ...h.deps.provider, name: "mock", supportsWebhooks: true, parseWebhook: () => [old] } as FlightDataProvider;
  const before = h.pusher.sent.length;
  await handleWebhook(h.deps, {});
  assertEquals(h.pusher.sent.length, before, "no push from stale data");
  assert((await h.repo.getFlight(row.id))!.dep_gate, "gate not wiped by stale snapshot");
});

Deno.test("review fix: event inserted but never pushed (crash) is delivered by the sweeper", async () => {
  const h = makeDeps(START);
  const [row] = await searchFlight(h.deps, "u", { flight: "6E 2340", date: DATE });
  h.repo.track(row.id, { userId: "x", isPro: false, prefs: {}, devices: [{ id: "d", token: "tok-x-xxxxxxxxxxxxxxxxxxxx" }] });
  await h.repo.insertEventIfNew(row.id, {
    type: "GATE_CHANGE", severity: "critical", proOnly: false, oldValue: "1", newValue: "2", dedupeKey: "crash-1",
    payload: { flight: "6E 2340", dep: "BLR", arr: "DEL" },
  });
  h.clock.advance(3);
  await runPollCycle(h.deps, 5_000);
  assert(h.pusher.sent.some((m) => m.data?.event_type === "GATE_CHANGE"), "swept");
  assert(h.repo.events.every((e) => e.pushed));
});

// ---------- Pro tiers (docs/PRO_TIERS.md §2): lite cadence for free-only flights ----------

/** One flight, one tracker (free or Pro), polled every 30 s from T-4 days to the end. */
async function simulateOne(n: number, isPro: boolean) {
  const h = makeDeps(START);
  const [row] = await searchFlight(h.deps, "searcher", { flight: `6E ${n}`, date: DATE });
  const tok = isPro ? "tok-pro-xxxxxxxxxxxxxxxxx" : "tok-free-xxxxxxxxxxxxxxxx";
  h.repo.track(row.id, { userId: isPro ? "pro" : "free", isPro, prefs: {}, devices: [{ id: "d", token: tok }] });
  const before = h.provider.calls;
  await runUntil(h, "2026-11-26T06:00:00Z", 0.5, (d) => runPollCycle(d, 5_000));
  const alerts = h.pusher.sent.filter((m) => m.token === tok && m.data?.kind === "alert").map((m) => m.data!.event_type);
  return { calls: h.provider.calls - before, alerts, final: (await h.repo.getFlight(row.id))! };
}

// Provider calls per flight measured before the tiers with a Pro tracker (full cadence must stay identical).
const FULL_CALLS: Record<number, number> = {
  2340: 175, 2341: 178, 2342: 169, 2343: 178, 2344: 181, 2345: 176, 2346: 89, 2347: 199, 2348: 170, 2349: 173,
};

Deno.test("free plan: every mock scenario costs <= 12 provider calls, and its alerts are a subset of the full ones", async () => {
  for (let n = 2340; n <= 2349; n++) {
    const free = await simulateOne(n, false);
    const both = await simulateFlight(n); // full cadence (a Pro tracker is on the flight)
    assert(free.calls <= 12, `6E ${n}: free flight used ${free.calls} calls`);
    // Fewer looks can merge two changes into one (a gate assigned then changed reads as one gate), never invent one.
    for (const a of free.alerts) assert(both.free.includes(a), `6E ${n}: ${a} not in the full-cadence free alerts`);
    const count = (xs: string[], x: string) => xs.filter((y) => y === x).length;
    for (const a of new Set(free.alerts)) {
      assert(count(free.alerts, a) <= count(both.free, a), `6E ${n}: ${a} sent more often than on the full cadence`);
    }
    assertEquals(free.final.next_poll_at, null, `6E ${n}: lite polling stops`);
    assert(!free.alerts.includes("INBOUND_LATE") && !free.alerts.includes("AIRCRAFT_SWAP"));
    console.log(`  6E ${n}: free ${free.calls} calls (${free.calls * 2} units) vs full ${both.calls} calls; free alerts ${free.alerts.join(",")}`);
  }
});

Deno.test("full cadence: a flight with a Pro tracker costs exactly what it did before the tiers", async () => {
  for (let n = 2340; n <= 2349; n++) {
    const pro = await simulateOne(n, true);
    assertEquals(pro.calls, FULL_CALLS[n], `6E ${n}`);
  }
});

Deno.test("free plan: gate change reaches a free-only flight within one 20-min gate-window poll", async () => {
  const h = makeDeps(START);
  const [row] = await searchFlight(h.deps, "u", { flight: "6E 2345", date: DATE });
  h.repo.track(row.id, { userId: "f", isPro: false, prefs: {}, devices: [{ id: "d", token: "tok-f-xxxxxxxxxxxxxxxxxxxx" }] });
  await runUntil(h, "2026-11-26T06:00:00Z", 0.5, (d) => runPollCycle(d, 5_000));
  const ev = h.repo.events.find((e) => e.type === "GATE_CHANGE")!;
  const sched = Date.parse((await h.repo.getFlight(row.id))!.sched_dep!);
  const latencyMin = (Date.parse(ev.at) - (sched - 50 * 60_000)) / 60_000; // mock changes gate at T-50m
  assert(latencyMin <= 20.5, `gate change too slow on the free plan: ${latencyMin} min`);
});

/** Provider stub with webhook support that records subscriptions. */
function webhookProvider(h: ReturnType<typeof makeDeps>) {
  const subs: string[] = [];
  const unsubs: string[] = [];
  const real = h.deps.provider;
  h.deps.config = { ...h.deps.config, webhookCallbackUrl: "https://example.test/hook" };
  h.deps.provider = {
    name: "mock", supportsWebhooks: true,
    getFlight: (k) => real.getFlight(k),
    getFlightsByRegistration: (r, d) => real.getFlightsByRegistration(r, d),
    getAirportDepartures: (i, f, t) => real.getAirportDepartures(i, f, t),
    subscribe: (k) => {
      subs.push(`${k.carrier}${k.number}`);
      return Promise.resolve({ id: `sub-${subs.length}`, expiresAt: "2026-11-27T00:00:00Z" });
    },
    unsubscribe: (id) => {
      unsubs.push(id);
      return Promise.resolve();
    },
  } as FlightDataProvider;
  return { subs, unsubs };
}

Deno.test("webhooks are Pro: a free-only flight inside 30h never subscribes, a Pro-tracked one does", async () => {
  const h = makeDeps(START);
  const w = webhookProvider(h);
  const [row] = await searchFlight(h.deps, "u", { flight: "6E 2340", date: DATE });
  h.repo.track(row.id, { userId: "f", isPro: false, prefs: {}, devices: [{ id: "d", token: "tok-f-xxxxxxxxxxxxxxxxxxxx" }] });
  const S = Date.parse(row.sched_dep!);
  await runUntil(h, new Date(S - 2 * 3600_000).toISOString(), 1, (d) => runPollCycle(d, 5_000));
  assertEquals(w.subs.length, 0, "free-only flight subscribed to webhooks");

  const h2 = makeDeps(START);
  const w2 = webhookProvider(h2);
  const [row2] = await searchFlight(h2.deps, "u", { flight: "6E 2340", date: DATE });
  h2.repo.track(row2.id, { userId: "p", isPro: true, prefs: {}, devices: [{ id: "d", token: "tok-p-xxxxxxxxxxxxxxxxxxxx" }] });
  await runUntil(h2, new Date(S - 2 * 3600_000).toISOString(), 1, (d) => runPollCycle(d, 5_000));
  assertEquals(w2.subs, ["6E2340"]);
  assert((await h2.repo.getFlight(row2.id))!.webhook_subscription_id);

  // the last Pro tracker goes (e.g. Pro expired): the next poll drops the subscription
  h2.repo.flights.get(row2.id)!.pro_tracker_count = 0;
  await runUntil(h2, new Date(S - 60 * 60_000).toISOString(), 1, (d) => runPollCycle(d, 5_000));
  assertEquals(w2.unsubs, ["sub-1"]);
  assertEquals((await h2.repo.getFlight(row2.id))!.webhook_subscription_id, null);
  assertEquals(w2.subs.length, 1, "no re-subscribe without a Pro tracker");
});
