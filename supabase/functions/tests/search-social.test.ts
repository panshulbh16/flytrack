// P3 backend-search-social (docs/P3_CONTRACTS.md): search by route (B5), past flight search (B6), crew mode
// in the push fan-out (B12), the public airport status and global report handlers (B8, B11) and Pro via a
// family in sync-entitlement (B13).
import { assert, assertEquals, assertFalse, assertRejects, assertThrows } from "@std/assert";
import { applyFamilyPro, type EntitlementResponse } from "../_shared/billing.ts";
import { CREW_MUTED_EVENTS, crewMutes } from "../_shared/crew.ts";
import { fanOut, ingest, pollFlight, SearchError, searchFlight } from "../_shared/engine.ts";
import {
  hasOutcome,
  isFinishedRow,
  PAST_SEARCH_MAX_DAYS,
  searchPastFlight,
  validatePastDate,
} from "../_shared/past-search.ts";
import {
  bucketUsers,
  currentIndianYear,
  handleAirportStatus,
  handleGlobalReport,
  type PublicAirportStatus,
  type PublicGlobalReport,
  REPORT_MIN_LEGS,
  toPublicAirportStatus,
  toPublicGlobalReport,
  TtlCache,
} from "../_shared/public-stats.ts";
import {
  filterDepartures,
  inertLegRow,
  isRouteCacheFresh,
  normalizeRouteQuery,
  presentLeg,
  providerBudgetMs,
  ROUTE_CACHE_HOURS,
  ROUTE_SEARCH_BUDGET_MS,
  ROUTE_SEARCH_COST,
  ROUTE_SEARCH_DB_RESERVE_MS,
  ROUTE_SEARCH_MAX_PAGE_SIZE,
  ROUTE_SEARCH_MAX_RESULTS,
  ROUTE_SEARCH_MIN_PROVIDER_MS,
  ROUTE_SEARCH_PAGE_SIZE,
  type RouteCacheEntry,
  type RouteSearchDeps,
  type RouteSearchStore,
  RouteTimeoutError,
  searchRoute,
  withDeadline,
} from "../_shared/route-search.ts";
import type { MemoryRepo } from "../_shared/repo.ts";
import { LEG_CONFLICT, saveLegsBulk } from "../search-route/save-legs.ts";
import {
  EVENT_TYPES,
  type EventType,
  type FlightEvent,
  type FlightRow,
  type FlightSnapshot,
} from "../_shared/types.ts";
import { makeDeps, snap } from "./helpers.ts";

const NOW = "2026-11-25T00:00:00Z";
const DAY = "2026-11-26";

// ================================================================================================
// B5: search by route
// ================================================================================================

/**
 * route_search_cache + a per-user unit quota + the one bulk flights write, in memory. Every method is a DB
 * round trip in production, so `ops` is the round-trip log of a request.
 */
class MemRouteStore implements RouteSearchStore {
  cache = new Map<string, RouteCacheEntry>();
  used = 0;
  reservations: number[] = [];
  writes = 0;
  ops: string[] = [];
  saved: Partial<FlightRow>[][] = [];
  constructor(public repo: MemoryRepo, public limit = 30) {}
  getCache(dep: string, date: string) {
    this.ops.push("getCache");
    return Promise.resolve(structuredClone(this.cache.get(`${dep}:${date}`) ?? null));
  }
  putCache(dep: string, date: string, payload: FlightSnapshot[], fetchedAt: string) {
    this.ops.push("putCache");
    this.writes++;
    this.cache.set(`${dep}:${date}`, { payload: structuredClone(payload), fetchedAt });
    return Promise.resolve();
  }
  reserveUnits(cost: number) {
    this.ops.push("reserveUnits");
    this.reservations.push(cost);
    if (this.used + cost > this.limit) return Promise.resolve(false);
    this.used += cost;
    return Promise.resolve(true);
  }
  /** insert ... on conflict do nothing, then read every leg back (what search-route/index.ts does). */
  async saveLegs(rows: Partial<FlightRow>[]) {
    this.ops.push("saveLegs");
    this.saved.push(structuredClone(rows));
    const out: FlightRow[] = [];
    for (const r of rows) out.push(await this.repo.insertFlight(r));
    return out;
  }
  reset() {
    this.ops = [];
  }
}

/** The deps searchRoute takes: no Repo at all, so it cannot query flights one by one. */
const routeDeps = (h: ReturnType<typeof makeDeps>): RouteSearchDeps => ({
  provider: h.provider,
  now: h.deps.now,
  log: () => {},
});

/** A provider whose airport-day holds `n` DEL→BOM departures. */
function bigDay(n: number) {
  let calls = 0;
  const provider = {
    name: "mock",
    getAirportDepartures: () => {
      calls++;
      return Promise.resolve(Array.from({ length: n }, (_, i) =>
        snap({
          date: DAY,
          number: String(1000 + i),
          schedDep: new Date(Date.parse(`${DAY}T00:00:00Z`) + i * 60_000).toISOString(),
        })));
    },
  };
  return { provider, calls: () => calls };
}

Deno.test("route query: validation and normalisation", () => {
  const now = new Date(NOW);
  assertEquals(normalizeRouteQuery({ dep: " del", arr: "bom ", date: DAY, airline: "6e" }, now), {
    dep: "DEL",
    arr: "BOM",
    date: DAY,
    airline: "6E",
    limit: ROUTE_SEARCH_PAGE_SIZE,
    offset: 0,
  });
  assertEquals(normalizeRouteQuery({ dep: "DEL", arr: "", date: DAY, airline: null, limit: 10, offset: 20 }, now), {
    dep: "DEL",
    arr: null,
    date: DAY,
    airline: null,
    limit: 10,
    offset: 20,
  });
  const bad = (input: Parameters<typeof normalizeRouteQuery>[0]) =>
    assertThrows(() => normalizeRouteQuery(input, now), SearchError);
  bad({ dep: "DELHI", date: DAY });
  bad({ dep: "", date: DAY });
  bad({ dep: "DEL", arr: "BOMB", date: DAY });
  bad({ dep: "DEL", arr: "DEL", date: DAY });
  bad({ dep: "DEL", airline: "IGO", date: DAY });
  bad({ dep: "DEL", date: "26-11-2026" });
  bad({ dep: "DEL", date: "2026-11-20" }); // too far back
  bad({ dep: "DEL", date: "2027-01-30" }); // more than 30 days ahead
  bad({ dep: "DEL", date: DAY, limit: 0 });
  bad({ dep: "DEL", date: DAY, limit: ROUTE_SEARCH_MAX_PAGE_SIZE + 1 });
  bad({ dep: "DEL", date: DAY, limit: 2.5 });
  bad({ dep: "DEL", date: DAY, offset: -1 });
  bad({ dep: "DEL", date: DAY, offset: ROUTE_SEARCH_MAX_RESULTS });
  normalizeRouteQuery({ dep: "DEL", date: "2026-11-24" }, now); // yesterday is fine
  normalizeRouteQuery({ dep: "DEL", date: "2026-12-24" }, now); // within 30 days
  // The shipped apps send no `limit` and have no "show more": they must keep getting the 200 results they
  // got before paging existed.
  assertEquals(ROUTE_SEARCH_PAGE_SIZE, 200);
});

Deno.test("route search: cache miss = one provider call, 2 units, one bulk write; results are inert rows", async () => {
  const h = makeDeps(NOW);
  const store = new MemRouteStore(h.repo);
  const { rows, total, nextOffset } = await searchRoute(routeDeps(h), store, { dep: "DEL", arr: "BOM", date: DAY });
  assertEquals(h.provider.calls, 1, "one provider call for the whole day");
  assertEquals(store.reservations, [ROUTE_SEARCH_COST]);
  assertEquals(store.used, 2);
  assertEquals(store.writes, 1);
  assertEquals(store.ops, ["getCache", "reserveUnits", "putCache", "saveLegs"]);
  assert(rows.length > 10, `several DEL→BOM departures, got ${rows.length}`);
  assertEquals(total, rows.length);
  assertEquals(nextOffset, null);
  for (const r of rows) {
    assertEquals([r.dep_iata, r.arr_iata, r.flight_date], ["DEL", "BOM", DAY]);
    assert(r.id, "rows are stored flights the apps can track");
    const stored = h.repo.flights.get(r.id)!;
    assert(stored, "a real flights row");
    assertEquals(stored.next_poll_at, null, "never scheduled for polling");
    assertEquals(stored.last_polled_at, null, "never looks polled (search-flight refetches it)");
    assertEquals(stored.tracker_count, 0);
    assert(stored.alert_state && Object.keys(stored.alert_state).length, "alert baseline set");
    assertEquals(Date.parse(r.last_polled_at!), Date.parse(NOW), "the list shows the data's age");
  }
  assertEquals(h.repo.history.length, 0, "no status history: nothing was ingested");
  assertEquals(h.repo.events.length, 0, "no alert events");
  assertEquals(h.pusher.sent.length, 0, "no push fan-out");
  assertEquals((await h.repo.claimDueFlights(500, 60)).length, 0, "the poller ignores them");
  const times = rows.map((r) => Date.parse(r.sched_dep!));
  assertEquals(times, [...times].sort((a, b) => a - b), "earliest first");
  // the cached day holds every departure (DEL→DXB too), without the provider's raw payload
  const cached = store.cache.get(`DEL:${DAY}`)!;
  assert(cached.payload.some((s) => s.arrIata === "DXB"));
  assert(cached.payload.every((s) => !("raw" in s)));

  // same airport-day, other filters: served from the cache, no quota, no provider call
  store.reset();
  const sixE = (await searchRoute(routeDeps(h), store, { dep: "DEL", arr: "BOM", date: DAY, airline: "6E" })).rows;
  assertEquals(store.ops, ["getCache", "saveLegs"]);
  assertEquals(h.provider.calls, 1);
  assertEquals(store.used, 2);
  assert(sixE.length > 0 && sixE.length < rows.length);
  assert(sixE.every((r) => r.carrier_iata === "6E"));
  assert(sixE.every((r) => rows.some((x) => x.id === r.id)), "same legs → same flights ids");
  const whole = (await searchRoute(routeDeps(h), store, { dep: "DEL", date: DAY })).rows;
  assert(whole.some((r) => r.arr_iata === "DXB") && whole.some((r) => r.arr_iata === "BOM"), "airport-only search");
  assertEquals(h.provider.calls, 1);
});

Deno.test("route search: O(1) DB round trips and one bulk write of at most a page, however big the day", async () => {
  for (const n of [1, 199, 201, 400, 700]) {
    const h = makeDeps(NOW);
    const day = bigDay(n);
    const store = new MemRouteStore(h.repo);
    const deps: RouteSearchDeps = { provider: day.provider, now: h.deps.now };
    const first = await searchRoute(deps, store, { dep: "DEL", arr: "BOM", date: DAY });
    assertEquals(day.calls(), 1);
    assertEquals(store.ops, ["getCache", "reserveUnits", "putCache", "saveLegs"], `n=${n}`);
    assertEquals(store.saved.length, 1, "one bulk write");
    assertEquals(store.saved[0].length, Math.min(n, ROUTE_SEARCH_PAGE_SIZE), "only the page is written");
    assertEquals(first.rows.length, Math.min(n, ROUTE_SEARCH_PAGE_SIZE));
    assertEquals(first.total, Math.min(n, ROUTE_SEARCH_MAX_RESULTS));
    assertEquals(first.nextOffset, n > ROUTE_SEARCH_PAGE_SIZE ? ROUTE_SEARCH_PAGE_SIZE : null);
    assertEquals(h.repo.flights.size, first.rows.length, "no flights row beyond the page");

    // "show more": next pages come from the cache, no quota, still one bulk write each
    let offset = first.nextOffset;
    const seen = new Set(first.rows.map((r) => r.id));
    while (offset != null) {
      store.reset();
      const page = await searchRoute(deps, store, { dep: "DEL", arr: "BOM", date: DAY, offset });
      assertEquals(store.ops, ["getCache", "saveLegs"]);
      for (const r of page.rows) seen.add(r.id);
      offset = page.nextOffset;
    }
    assertEquals(seen.size, Math.min(n, ROUTE_SEARCH_MAX_RESULTS), "pages cover every departure once");
    assertEquals(day.calls(), 1);
    assertEquals(store.used, 2);

    // a client that asks for smaller pages gets them, still one bulk write per page
    store.reset();
    const small = await searchRoute(deps, store, { dep: "DEL", arr: "BOM", date: DAY, limit: 50, offset: 0 });
    assertEquals(store.ops, ["getCache", "saveLegs"]);
    assertEquals(store.saved.at(-1)!.length, Math.min(n, 50));
    assertEquals(small.nextOffset, n > 50 ? 50 : null);
  }
});

Deno.test("route search: an empty page writes nothing", async () => {
  const h = makeDeps(NOW);
  const store = new MemRouteStore(h.repo);
  const page = await searchRoute(routeDeps(h), store, { dep: "DEL", arr: "BOM", date: DAY, airline: "ZZ" });
  assertEquals(page, { rows: [], total: 0, nextOffset: null });
  assertEquals(store.ops, ["getCache", "reserveUnits", "putCache"]);
});

Deno.test("route search: tracking a result starts the normal poll, which ingests it", async () => {
  const h = makeDeps(NOW);
  const store = new MemRouteStore(h.repo);
  const { rows } = await searchRoute(routeDeps(h), store, { dep: "DEL", arr: "BOM", date: DAY });
  const pick = rows[0];
  // what the user_flights insert trigger (refresh_flight_trackers) does
  h.repo.track(pick.id, { userId: "u1", isPro: false, prefs: {}, devices: [{ id: "d1", token: "t1" }] });
  const claimed = await h.repo.claimDueFlights(500, 60);
  assertEquals(claimed.map((f) => f.id), [pick.id], "only the tracked result is polled");
  const before = h.provider.calls;
  await pollFlight(h.deps, claimed[0]);
  assertEquals(h.provider.calls, before + 1, "one provider call, at Track time");
  const after = h.repo.flights.get(pick.id)!;
  assert(after.last_polled_at, "ingested by the poller");
  assert(after.next_poll_at, "now on the normal schedule");
});

Deno.test("route search: the cache is fresh for 6 h, then the day is fetched (and paid) again", async () => {
  const h = makeDeps(NOW);
  const store = new MemRouteStore(h.repo);
  await searchRoute(routeDeps(h), store, { dep: "DEL", arr: "BOM", date: DAY });
  h.clock.advance(ROUTE_CACHE_HOURS * 60 - 1);
  await searchRoute(routeDeps(h), store, { dep: "DEL", arr: "BOM", date: DAY });
  assertEquals(h.provider.calls, 1, "still fresh at 5 h 59 min");
  h.clock.advance(2);
  await searchRoute(routeDeps(h), store, { dep: "DEL", arr: "BOM", date: DAY });
  assertEquals(h.provider.calls, 2, "stale after 6 h");
  assertEquals(store.used, 4);
  assert(isRouteCacheFresh(store.cache.get(`DEL:${DAY}`)!, h.clock.now()));
  assertFalse(isRouteCacheFresh(null, h.clock.now()));
  assertFalse(isRouteCacheFresh({ payload: [], fetchedAt: "garbage" }, h.clock.now()));
});

Deno.test("route search: out of quota → stale cache if any, else rate_limited; provider error likewise", async () => {
  const h = makeDeps(NOW);
  const store = new MemRouteStore(h.repo, 3); // room for one route search (2 units), not two
  await searchRoute(routeDeps(h), store, { dep: "DEL", arr: "BOM", date: DAY });
  h.clock.advance(7 * 60);
  const stale = (await searchRoute(routeDeps(h), store, { dep: "DEL", arr: "BOM", date: DAY })).rows;
  assert(stale.length > 0, "stale day served when the quota is used up");
  assertEquals(h.provider.calls, 1);
  const err = await assertRejects(() => searchRoute(routeDeps(h), store, { dep: "BOM", date: DAY }), SearchError);
  assertEquals(err.code, "rate_limited");
  assertEquals(store.used, 2, "a refused reservation uses nothing");

  const h2 = makeDeps(NOW);
  const store2 = new MemRouteStore(h2.repo);
  h2.provider.getAirportDepartures = () => Promise.reject(new Error("boom"));
  const e2 = await assertRejects(() => searchRoute(routeDeps(h2), store2, { dep: "DEL", date: DAY }), SearchError);
  assertEquals(e2.code, "provider_error");
  // with a stale entry the provider failure is hidden
  store2.cache.set(`DEL:${DAY}`, {
    payload: [snap({ date: DAY, number: "11", schedDep: `${DAY}T04:00:00Z` })],
    fetchedAt: "2026-11-24T00:00:00Z",
  });
  const rows = (await searchRoute(routeDeps(h2), store2, { dep: "DEL", date: DAY })).rows;
  assertEquals(rows.map((r) => r.flight_number), ["11"]);
  // the list shows the snapshot's age; the stored row never looks polled, so search-flight refetches it
  assertEquals(Date.parse(rows[0].last_polled_at!), Date.parse("2026-11-24T00:00:00Z"));
  assertEquals(h2.repo.flights.get(rows[0].id)!.last_polled_at, null);
});

Deno.test("route search: stored rows are never modified; the list shows whichever is newer", async () => {
  const h = makeDeps(NOW);
  const store = new MemRouteStore(h.repo);
  const old = snap({ date: DAY, number: "77", schedDep: `${DAY}T04:00:00Z`, depGate: "1" });
  // a tracked, polled row (newer than the cached snapshot)
  store.cache.set(`DEL:${DAY}`, { payload: [old], fetchedAt: "2026-11-24T22:00:00Z" });
  const existing = (await ingest(h.deps, null, { ...old, depGate: "42" }, "search")).row;
  const before = structuredClone(h.repo.flights.get(existing.id));
  const [row] = (await searchRoute(routeDeps(h), store, { dep: "DEL", date: DAY })).rows;
  assertEquals(row.id, existing.id);
  assertEquals(row.dep_gate, "42", "the stored row wins over an older cached snapshot");
  assertEquals(h.repo.flights.get(existing.id), before, "not written");

  // a fresher snapshot is shown, but still not written
  h.clock.advance(1);
  store.cache.set(`DEL:${DAY}`, { payload: [{ ...old, depGate: "9" }], fetchedAt: h.clock.now().toISOString() });
  const [shown] = (await searchRoute(routeDeps(h), store, { dep: "DEL", date: DAY })).rows;
  assertEquals(shown.id, existing.id);
  assertEquals(shown.dep_gate, "9");
  assertEquals(h.repo.flights.get(existing.id), before, "still not written");
  assertEquals(h.repo.events.length, 0, "no alerts from a search");

  // pure rule
  const stored = { ...existing, last_polled_at: null } as FlightRow;
  assertEquals(presentLeg(stored, { ...old, depGate: "5" }, null, "mock").dep_gate, "5", "unpolled row → snapshot");
  assertEquals(
    presentLeg(
      { ...existing, provider_updated_at: "2026-11-25T10:00:00Z", last_polled_at: null },
      {
        ...old,
        depGate: "5",
        providerUpdatedAt: "2026-11-25T09:00:00Z",
      },
      NOW,
      "mock",
    ).dep_gate,
    "42",
    "an older provider snapshot never wins",
  );
});

Deno.test("route search: inertLegRow never schedules a poll", () => {
  const r = inertLegRow(
    snap({ date: DAY, live: { lat: 1, lon: 2, altFt: 3, headingDeg: 4, speedKts: 5, at: NOW } }),
    "x",
  );
  assertEquals([r.next_poll_at, r.last_polled_at, r.live_seen, r.provider], [null, null, true, "x"]);
  assert(r.alert_state);
  assertFalse("id" in r || "tracker_count" in r || "lease_until" in r);
});

Deno.test("route search budget: providerBudgetMs keeps a DB reserve and refuses tiny slots", () => {
  assertEquals(ROUTE_SEARCH_BUDGET_MS, 9_000, "well under the 10 s target");
  assertEquals(providerBudgetMs(0), ROUTE_SEARCH_BUDGET_MS - ROUTE_SEARCH_DB_RESERVE_MS);
  assertEquals(providerBudgetMs(1_500), ROUTE_SEARCH_BUDGET_MS - ROUTE_SEARCH_DB_RESERVE_MS - 1_500);
  assertEquals(providerBudgetMs(-50), ROUTE_SEARCH_BUDGET_MS - ROUTE_SEARCH_DB_RESERVE_MS, "clock skew");
  const edge = ROUTE_SEARCH_BUDGET_MS - ROUTE_SEARCH_DB_RESERVE_MS - ROUTE_SEARCH_MIN_PROVIDER_MS;
  assertEquals(providerBudgetMs(edge), ROUTE_SEARCH_MIN_PROVIDER_MS);
  assertEquals(providerBudgetMs(edge + 1), 0);
  assertEquals(providerBudgetMs(60_000), 0);
  assertEquals(providerBudgetMs(0, 4_000), 2_000);
});

/** Fake timers: `fire()` runs the pending timeout, as if the budget ran out. */
function fakeTimers() {
  const pending = new Map<number, { fn: () => void; ms: number }>();
  let seq = 0;
  return {
    pending,
    setTimer: (fn: () => void, ms: number) => {
      pending.set(++seq, { fn, ms });
      return seq;
    },
    clearTimer: (h: unknown) => void pending.delete(h as number),
    fire() {
      for (const [k, t] of [...pending]) {
        pending.delete(k);
        t.fn();
      }
    },
  };
}

Deno.test("route search budget: a slow provider is aborted at the deadline (stale cache, else provider_error)", async () => {
  const h = makeDeps(NOW);
  const store = new MemRouteStore(h.repo);
  const timers = fakeTimers();
  let signal: AbortSignal | undefined;
  h.provider.getAirportDepartures = (_i, _f, _t, opts) => {
    signal = opts?.signal;
    return new Promise(() => {}); // never answers
  };
  const run = searchRoute(routeDeps(h), store, { dep: "DEL", date: DAY }, timers);
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
  assertEquals([...timers.pending.values()].map((t) => t.ms), [providerBudgetMs(0)]);
  timers.fire();
  const e = await assertRejects(() => run, SearchError);
  assertEquals(e.code, "provider_error");
  assert(signal?.aborted, "the provider's requests are aborted");
  assertEquals(store.ops, ["getCache", "reserveUnits"], "nothing written after a timeout");

  // with a stale day, that is served instead
  store.cache.set(`DEL:${DAY}`, { payload: [snap({ date: DAY, number: "11" })], fetchedAt: "2026-11-24T00:00:00Z" });
  const run2 = searchRoute(routeDeps(h), store, { dep: "DEL", date: DAY }, timers);
  for (let i = 0; i < 5; i++) await Promise.resolve();
  timers.fire();
  assertEquals((await run2).rows.map((r) => r.flight_number), ["11"]);
});

Deno.test("route search budget: a fast provider clears its timer; no time left → no provider call, no quota", async () => {
  const h = makeDeps(NOW);
  const store = new MemRouteStore(h.repo);
  const timers = fakeTimers();
  await searchRoute(routeDeps(h), store, { dep: "DEL", date: DAY }, timers);
  assertEquals(timers.pending.size, 0, "timer cleared");

  const store2 = new MemRouteStore(h.repo);
  const late = { startedAt: h.clock.t - ROUTE_SEARCH_BUDGET_MS, ...timers };
  const e = await assertRejects(() => searchRoute(routeDeps(h), store2, { dep: "BOM", date: DAY }, late), SearchError);
  assertEquals(e.code, "provider_error");
  assertEquals(store2.reservations, [], "no quota spent");
  assertEquals(h.provider.calls, 1);
});

Deno.test("route search budget: withDeadline resolves, rejects and times out", async () => {
  assertEquals(await withDeadline(1_000, () => Promise.resolve(7)), 7);
  await assertRejects(() => withDeadline(1_000, () => Promise.reject(new Error("x"))), Error, "x");
  await assertRejects(() => withDeadline(5, () => new Promise(() => {})), RouteTimeoutError);
});

Deno.test("route search: saveLegsBulk = one insert that ignores stored legs + one read, only the page's legs", async () => {
  const calls: { op: string; args: unknown[] }[] = [];
  const stored: Partial<FlightRow>[] = [
    { id: "old", carrier_iata: "6E", flight_number: "1", flight_date: DAY, dep_iata: "DEL", status: "boarding" },
    { id: "new", carrier_iata: "6E", flight_number: "2", flight_date: DAY, dep_iata: "DEL" },
    // same number and day, other carrier: matched by the read's filters, but not part of the page
    { id: "other", carrier_iata: "AI", flight_number: "1", flight_date: DAY, dep_iata: "DEL" },
  ];
  const query = {
    in(...args: unknown[]) {
      calls.push({ op: "in", args });
      return query;
    },
    then(res: (v: unknown) => void) {
      res({ data: stored, error: null });
    },
  };
  const db = {
    from(table: string) {
      return {
        upsert(...args: unknown[]) {
          calls.push({ op: `upsert ${table}`, args });
          return Promise.resolve({ error: null });
        },
        select(...args: unknown[]) {
          calls.push({ op: `select ${table}`, args });
          return query;
        },
      };
    },
  };
  const page = [
    inertLegRow(snap({ date: DAY, number: "1", status: "scheduled" }), "x"),
    inertLegRow(snap({ date: DAY, number: "2" }), "x"),
  ];
  // deno-lint-ignore no-explicit-any
  const out = await saveLegsBulk(db as any, page);
  assertEquals(out.map((r) => r.id).sort(), ["new", "old"]);
  assertEquals(out.find((r) => r.id === "old")!.status, "boarding", "the stored row is returned as is");
  assertEquals(calls.map((c) => c.op), ["upsert flights", "select flights", "in", "in", "in"]);
  assertEquals(calls[0].args[1], { onConflict: LEG_CONFLICT, ignoreDuplicates: true }, "insert … on conflict do nothing");
  assertEquals(calls[0].args[0], page);
  assertEquals(calls.slice(2).map((c) => c.args), [["dep_iata", ["DEL"]], ["flight_date", [DAY]], ["flight_number", ["1", "2"]]]);
  // deno-lint-ignore no-explicit-any
  assertEquals(await saveLegsBulk(db as any, []), []);
  assertEquals(calls.length, 5, "an empty page touches nothing");
});

Deno.test("route search: filterDepartures keeps that day's legs from dep, sorted, capped", () => {
  const q = { dep: "DEL", arr: null, date: DAY, airline: null };
  const s = (n: string, over: Partial<FlightSnapshot>) => snap({ date: DAY, number: n, ...over });
  const out = filterDepartures([
    s("3", { schedDep: `${DAY}T09:00:00Z` }),
    s("1", { schedDep: `${DAY}T03:00:00Z` }),
    s("2", { schedDep: `${DAY}T03:00:00Z`, carrier: "AI" }),
    s("4", { depIata: "BOM" }),
    s("5", { date: "2026-11-27" }),
  ], q);
  assertEquals(out.map((x) => `${x.carrier}${x.number}`), ["6E1", "AI2", "6E3"]);
  const many = Array.from({ length: 650 }, (_, i) => s(String(i + 1), { schedDep: `${DAY}T03:00:00Z` }));
  assertEquals(filterDepartures(many, q).length, ROUTE_SEARCH_MAX_RESULTS);
});

// ================================================================================================
// B6: past flight search
// ================================================================================================

Deno.test("past search: dates up to 365 days back, not the future", () => {
  const now = new Date("2026-11-26T10:00:00Z");
  validatePastDate("2026-11-26", now);
  validatePastDate("2025-11-26", now); // exactly 365 days
  validatePastDate("2026-11-27", now); // a time-zone day of slack
  assertThrows(() => validatePastDate("2025-11-25", now), SearchError);
  assertThrows(() => validatePastDate("2026-11-29", now), SearchError);
  assertThrows(() => validatePastDate("yesterday", now), SearchError);
  assertEquals(PAST_SEARCH_MAX_DAYS, 365);
});

Deno.test("past search: a new past leg is stored unpolled and goes into leg history at once", async () => {
  const h = makeDeps("2026-11-26T10:00:00Z");
  const rows = await searchPastFlight(h.deps, "u1", { flight: "6E 2340", date: "2026-06-01" });
  assertEquals(rows.length, 1);
  const r = rows[0];
  assertEquals(r.next_poll_at, null, "never polled");
  assert(r.act_dep && r.act_arr, "the provider's actuals are stored");
  assert(isFinishedRow(r));
  const hist = h.repo.legHistory.get(r.id);
  assert(hist, "flight_leg_history row written");
  assertEquals(hist.final_status, r.status);
  assertEquals(typeof hist.dep_delay_min, "number", "delay from the actuals");
  assertEquals(h.provider.calls, 1);

  // a second search for the finished leg never calls the provider again
  const again = await searchPastFlight(h.deps, "u1", { flight: "6E2340", date: "2026-06-01" });
  assertEquals(again.map((x) => x.id), [r.id]);
  assertEquals(h.provider.calls, 1);

  // the claim loop never picks it up
  assertEquals((await h.repo.claimDueFlights(10, 60)).length, 0);
});

Deno.test("past search: the normal mode still refuses old dates; past mode honours the quota", async () => {
  const h = makeDeps("2026-11-26T10:00:00Z");
  const e = await assertRejects(
    () => searchFlight(h.deps, "u1", { flight: "6E 2340", date: "2026-06-01" }),
    SearchError,
  );
  assertEquals(e.code, "bad_input");
  const limits = { perUserPerDay: 1, freshForMinutes: 10 };
  // the caller's provider logs calls with the user id (what buildDeps does in production)
  h.provider.onCall = (info) => void h.repo.logProviderCall({ provider: "mock", ...info, userId: "u2" });
  await searchPastFlight(h.deps, "u2", { flight: "6E 2340", date: "2026-06-01" }, limits);
  const e2 = await assertRejects(
    () => searchPastFlight(h.deps, "u2", { flight: "6E 2350", date: "2026-06-02" }, limits),
    SearchError,
  );
  assertEquals(e2.code, "rate_limited");
  const e3 = await assertRejects(
    () => searchPastFlight(h.deps, "u2", { flight: "hello", date: "2026-06-02" }),
    SearchError,
  );
  assertEquals(e3.code, "bad_input");
});

Deno.test("past search: a leg someone tracks keeps its own lifecycle", async () => {
  const h = makeDeps("2026-11-26T10:00:00Z");
  const tracked = (await ingest(
    h.deps,
    null,
    snap({ number: "2340", date: "2026-11-26", schedDep: "2026-11-26T12:00:00Z" }),
    "search",
  )).row;
  h.repo.track(tracked.id, { userId: "t", isPro: false, prefs: {}, devices: [] });
  const before = h.repo.flights.get(tracked.id)!.next_poll_at;
  const [row] = await searchPastFlight(h.deps, "u1", { flight: "6E 2340", date: "2026-11-26" });
  assertEquals(row.id, tracked.id);
  assertEquals(h.repo.flights.get(tracked.id)!.next_poll_at, before, "polling untouched");
});

Deno.test("past search: hasOutcome", () => {
  assert(hasOutcome({ actDep: "x", actArr: null, status: "departed" }));
  assert(hasOutcome({ actDep: null, actArr: null, status: "cancelled" }));
  assertFalse(hasOutcome({ actDep: null, actArr: null, status: "scheduled" }));
});

// ================================================================================================
// B12: crew mode
// ================================================================================================

function ev(type: EventType): FlightEvent {
  return {
    type,
    severity: "info",
    proOnly: false,
    oldValue: null,
    newValue: null,
    payload: {},
    dedupeKey: `k:${type}`,
  };
}

Deno.test("crew mode: check-in and boarding are muted, everything else is not", () => {
  assertEquals([...CREW_MUTED_EVENTS].sort(), ["BOARDING", "CHECKIN_CLOSING", "CHECKIN_OPEN", "GATE_CLOSED"]);
  for (const t of EVENT_TYPES) {
    assertEquals(crewMutes({ crew_mode: true }, ev(t)), CREW_MUTED_EVENTS.has(t), t);
    assertFalse(crewMutes({ crew_mode: false }, ev(t)));
    assertFalse(crewMutes({}, ev(t)), "missing = off");
  }
});

Deno.test("crew mode: the fan-out skips CHECKIN_* / BOARDING for crew users only", async () => {
  const h = makeDeps(NOW);
  const row = (await ingest(h.deps, null, snap(), "search")).row;
  h.repo.track(row.id, {
    userId: "pilot",
    isPro: false,
    prefs: {},
    devices: [{ id: "dP", token: "tok-pilot" }],
    profile: { crew_mode: true },
  });
  h.repo.track(row.id, { userId: "pax", isPro: false, prefs: {}, devices: [{ id: "dX", token: "tok-pax" }] });
  const events = (["BOARDING", "CHECKIN_OPEN", "CHECKIN_CLOSING", "GATE_CHANGE", "DELAY"] as EventType[])
    .map((t, i) => ({ ...ev(t), id: `e${i}` }));
  await fanOut(h.deps, row, events, false);
  const got = (tok: string) => h.pusher.sent.filter((m) => m.token === tok).map((m) => m.data!.event_id).sort();
  assertEquals(got("tok-pax"), ["e0", "e1", "e2", "e3", "e4"]);
  assertEquals(got("tok-pilot"), ["e3", "e4"], "crew get gate and delay alerts, not check-in / boarding");
});

// ================================================================================================
// B8 / B11: public statistics
// ================================================================================================

Deno.test("public stats: TtlCache expires and stays bounded", () => {
  const c = new TtlCache<number>(1000, 2);
  c.set("a", 1, 0);
  assertEquals(c.get("a", 999), 1);
  assertEquals(c.get("a", 1000), undefined);
  c.set("a", 1, 0);
  c.set("b", 2, 0);
  c.set("c", 3, 0);
  assertEquals(c.get("a", 1), undefined, "oldest evicted at the bound");
  assertEquals(c.get("c", 1), 3);
});

const RAW_STATUS = {
  iata: "DEL",
  name: "Indira Gandhi International Airport",
  city: "New Delhi",
  tz: "Asia/Kolkata",
  lat: 28.5665,
  lon: 77.1031,
  level: "severe",
  headline: "Fog: visibility 300 m",
  updated_at: "2026-11-25T00:00:00Z",
  weather: {
    summary: "Fog: visibility 300 m",
    visibility_m: 300,
    category: "LIFR",
    fog: true,
    observed_at: "x",
    raw_metar: "VIDP",
  },
  today: { date: "2026-11-25", departures: 410, departed: 200, delayed_pct: 44.4, cancelled: 12, user_id: "leak" },
  detail: { avg_dep_delay_min: 50 },
  user_id: "00000000-0000-0000-0000-000000000001",
};

Deno.test("airport-status: whitelisted public shape", () => {
  const s = toPublicAirportStatus(RAW_STATUS);
  assertEquals(Object.keys(s).sort(), [
    "city",
    "headline",
    "iata",
    "lat",
    "level",
    "lon",
    "name",
    "today",
    "tz",
    "updated_at",
    "weather",
  ]);
  assertEquals([s.lat, s.lon], [28.5665, 77.1031]);
  assertEquals(s.today, { date: "2026-11-25", departures: 410, departed: 200, delayed_pct: 44, cancelled: 12 });
  assertEquals(Object.keys(s.weather!).sort(), ["category", "fog", "observed_at", "summary", "visibility_m"]);
  assertFalse(JSON.stringify(s).includes("leak") || JSON.stringify(s).includes("user_id"));
  assertEquals(toPublicAirportStatus({ ...RAW_STATUS, level: "<script>", weather: null }).level, "normal");
  assertEquals(toPublicAirportStatus({ ...RAW_STATUS, weather: null }).weather, null);
});

Deno.test("airport-status: GET ?iata, 5-minute cache, CORS, errors", async () => {
  let t = Date.parse(NOW);
  let lookups = 0;
  const deps = {
    lookup: (iata: string) => {
      lookups++;
      return Promise.resolve(iata === "DEL" ? RAW_STATUS : null);
    },
    now: () => new Date(t),
    cache: new TtlCache<PublicAirportStatus | null>(300_000),
  };
  const get = (q: string, method = "GET") =>
    handleAirportStatus(new Request(`https://x/airport-status${q}`, { method }), deps);

  const res = await get("?iata=del");
  assertEquals(res.status, 200);
  assertEquals(res.headers.get("access-control-allow-origin"), "*");
  assertEquals(res.headers.get("cache-control"), "public, max-age=300");
  assertEquals((await res.json()).airport.iata, "DEL");
  await (await get("?iata=DEL")).body?.cancel();
  assertEquals(lookups, 1, "served from the 5-minute cache");
  t += 300_000;
  await (await get("?iata=DEL")).body?.cancel();
  assertEquals(lookups, 2, "refreshed after 5 minutes");

  assertEquals((await get("?iata=ZZZ")).status, 404);
  assertEquals((await get("?iata=DELHI")).status, 400);
  assertEquals((await get("")).status, 400);
  assertEquals((await get("?iata=DEL", "POST")).status, 405);
  assertEquals((await get("?iata=DEL", "OPTIONS")).status, 204);
  const failing = {
    ...deps,
    cache: new TtlCache<PublicAirportStatus | null>(1),
    lookup: () => Promise.reject(new Error("db")),
  };
  const r503 = await handleAirportStatus(new Request("https://x/airport-status?iata=BOM"), failing);
  assertEquals(r503.status, 503);
  assertEquals(r503.headers.get("cache-control"), "no-store");
  await r503.body?.cancel();
});

const RAW_REPORT = {
  year: 2026,
  generated_at: "2026-11-25T00:00:00Z",
  totals: { flights_tracked: 52000, distance_km: 61000000, unique_users: 12345, legs: 90000 },
  airlines: {
    most_delayed: [
      { carrier: "SG", name: "SpiceJet", legs: 5000, on_time_pct: 61, avg_dep_delay: 27 },
      { carrier: "ZZ", name: "Tiny Air", legs: 199, on_time_pct: 10, avg_dep_delay: 90 },
    ],
    most_punctual: [{ carrier: "6E", name: "IndiGo", legs: 30000, on_time_pct: 88, avg_dep_delay: 8, user_id: "x" }],
  },
  airports: {
    most_delayed: [{ iata: "DEL", name: "Delhi", city: "New Delhi", legs: 9000, on_time_pct: 70, avg_dep_delay: 21 }],
    most_punctual: [{
      iata: "IXC",
      name: "Chandigarh",
      city: "Chandigarh",
      legs: 150,
      on_time_pct: 99,
      avg_dep_delay: 2,
    }],
  },
  busiest_routes: [
    { dep: "DEL", arr: "BOM", legs: 4000, dep_lat: 28.56, dep_lon: 77.1, arr_lat: 19.09, arr_lon: 72.87, extra: "x" },
    { dep: "IXC", arr: "DEL", legs: 12 },
  ],
  fog: { airport: "DEL", fog_days: 21, fog_delay_days: 14 },
};

Deno.test("global report: k-anonymity is re-applied on the way out", () => {
  const r = toPublicGlobalReport(RAW_REPORT, 2026);
  assertEquals(r.totals.unique_users, 12300, "nearest 100");
  assertEquals(r.airlines.most_delayed.map((a) => a.carrier), ["SG"], "rows under 200 legs dropped");
  assertEquals(r.airports.most_punctual, [], "IXC (150 legs) dropped");
  assertEquals(r.busiest_routes, [{
    dep: "DEL",
    arr: "BOM",
    legs: 4000,
    dep_lat: 28.56,
    dep_lon: 77.1,
    arr_lat: 19.09,
    arr_lon: 72.87,
  }], "whitelisted fields only");
  assertEquals(Object.keys(r.airlines.most_punctual[0]).sort(), [
    "avg_dep_delay",
    "carrier",
    "legs",
    "name",
    "on_time_pct",
  ]);
  assertEquals(r.fog, { airport: "DEL", fog_days: 21, fog_delay_days: 14 });
  assertEquals(bucketUsers(999), null);
  assertEquals(bucketUsers(1000), 1000);
  assertEquals(bucketUsers(1049), 1000);
  assertEquals(bucketUsers(1050), 1100);
  assertEquals(bucketUsers(null), null);
  assertEquals(REPORT_MIN_LEGS, 200);
  const small = toPublicGlobalReport({ ...RAW_REPORT, totals: { ...RAW_REPORT.totals, unique_users: 640 } }, 2026);
  assertEquals(small.totals.unique_users, null);
});

Deno.test("global report: GET ?year (default this year in India), 1-hour cache, validation", async () => {
  let t = Date.parse("2026-12-31T19:00:00Z"); // already 1 Jan 2027 in India
  const years: string[] = [];
  const deps = {
    lookup: (y: string) => {
      years.push(y);
      return Promise.resolve({ ...RAW_REPORT, year: Number(y) });
    },
    now: () => new Date(t),
    cache: new TtlCache<PublicGlobalReport | null>(3_600_000),
  };
  const get = (q: string) => handleGlobalReport(new Request(`https://x/global-report${q}`), deps);
  assertEquals(currentIndianYear(new Date(t)), 2027);
  const res = await get("");
  assertEquals(res.status, 200);
  assertEquals(res.headers.get("cache-control"), "public, max-age=3600");
  assertEquals((await res.json()).report.year, 2027);
  await (await get("?year=2027")).body?.cancel();
  assertEquals(years, ["2027"], "cached for the hour");
  t += 3_600_000;
  await (await get("?year=2027")).body?.cancel();
  assertEquals(years, ["2027", "2027"]);
  assertEquals((await get("?year=2023")).status, 400);
  assertEquals((await get("?year=2028")).status, 400);
  assertEquals((await get("?year=20x6")).status, 400);
});

// ================================================================================================
// B13: Pro via a family in sync-entitlement
// ================================================================================================

Deno.test("family: applyFamilyPro", () => {
  const now = new Date(NOW);
  const free: EntitlementResponse = { plan: "free", pro_until: null, trial_flight_id: null };
  const own: EntitlementResponse = { plan: "pro", pro_until: "2027-01-01T00:00:00.000Z", trial_flight_id: null };
  const fam = { owner_id: "o", owner_name: "Owen", pro_until: "2027-06-01T00:00:00+00:00" };
  assertEquals(applyFamilyPro(free, fam, now), {
    plan: "pro",
    pro_until: "2027-06-01T00:00:00.000Z",
    trial_flight_id: null,
    via_family: { owner_name: "Owen" },
  });
  assertEquals(applyFamilyPro(own, fam, now), { ...own, via_family: null }, "own Pro wins");
  assertEquals(applyFamilyPro(free, null, now), { ...free, via_family: null });
  assertEquals(applyFamilyPro(free, { ...fam, pro_until: null }, now).pro_until, null, "lifetime owner");
  assertEquals(applyFamilyPro(free, { ...fam, pro_until: "2026-01-01T00:00:00Z" }, now).plan, "free", "lapsed owner");
  assertEquals(applyFamilyPro(free, { ...fam, owner_name: null }, now).via_family, { owner_name: null });
});
