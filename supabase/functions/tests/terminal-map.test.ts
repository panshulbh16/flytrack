// deno-lint-ignore-file require-await -- fakes implement async interfaces
// terminal-map Edge Function handler: auth, Pro gating (meta is free), cache freshness (30 d ok, 7 d empty),
// on-demand build through an injected Overpass fetch with fallback, per-airport lock / 202 path, failure
// back-off, ETag 304 and the cron prefetch. The fake store mirrors migration 36's RPC semantics.
import { assert, assertEquals } from "@std/assert";
import type { FetchLike, OverpassResponse } from "../_shared/terminal-maps.ts";
import { ATTRIBUTION, OVERPASS_URLS, OverpassError, USER_AGENT } from "../_shared/terminal-maps.ts";
import {
  attemptPlan,
  type BuildResult,
  EMPTY_TTL_MS,
  handleGet,
  type MapMeta,
  OK_TTL_MS,
  OVERPASS_QUERY_TIMEOUT_S,
  OVERPASS_TIMEOUT_MS,
  prefetch,
  type TerminalMapDeps,
} from "../terminal-map/handler.ts";
import { WITH_AERODROME } from "./fixtures/terminal-maps/fixtures.ts";

const T0 = Date.parse("2026-12-01T06:00:00Z");
const PRO = "pro-user";
const FREE = "free-user";
const DAY = 86_400_000;

type Row = MapMeta & { geojson: unknown | null };

class FakeStore {
  rows = new Map<string, Row>();
  locks = new Map<string, { token: string; until: number }>();
  calls: string[] = [];
  private n = 0;
  constructor(private now: () => number) {}

  tryLock(iata: string, lease: number): string | null {
    const l = this.locks.get(iata);
    if (l && l.until > this.now()) return null;
    const token = `tok-${++this.n}`;
    this.locks.set(iata, { token, until: this.now() + lease * 1000 });
    return token;
  }
  release(iata: string, token: string) {
    if (this.locks.get(iata)?.token === token) this.locks.delete(iata);
  }
  base(iata: string, icao: string | null): Row {
    return this.rows.get(iata) ?? {
      iata,
      icao,
      status: "error",
      etag: null,
      bytes: null,
      feature_counts: { terminals: 0, gates: 0, pois: 0 },
      osm_timestamp: null,
      empty_reason: null,
      fetched_at: null,
      next_attempt_at: null,
      attempts: 0,
      error: null,
      geojson: null,
    };
  }
  put(row: Partial<Row> & { iata: string }) {
    this.rows.set(row.iata, { ...this.base(row.iata, row.icao ?? null), ...row });
  }
  iso(ms = 0) {
    return new Date(this.now() + ms).toISOString();
  }
}

interface Setup {
  deps: TerminalMapDeps;
  store: FakeStore;
  fetchCalls: string[];
  /** The decoded Overpass QL of each call. */
  queries: string[];
  clock: { t: number };
  background: Promise<unknown>[];
}

function setup(opts: {
  overpass?: (url: string, n: number) => Promise<{ ok: boolean; status: number; json(): Promise<unknown> }>;
  airports?: Record<string, string | null>;
  foregroundMs?: number;
} = {}): Setup {
  const clock = { t: T0 };
  const store = new FakeStore(() => clock.t);
  const fetchCalls: string[] = [];
  const queries: string[] = [];
  const background: Promise<unknown>[] = [];
  const airports = opts.airports ?? { COK: "VOCI", DEL: "VIDP", BOM: "VABB", IXX: null };
  const overpass = opts.overpass ?? (async () => ({ ok: true, status: 200, json: async () => WITH_AERODROME }));
  const fetchImpl: FetchLike = (url, init) => {
    assertEquals(init.headers["user-agent"], USER_AGENT);
    fetchCalls.push(url);
    queries.push(decodeURIComponent(init.body.replace(/^data=/, "")));
    return overpass(url, fetchCalls.length);
  };
  const deps: TerminalMapDeps = {
    authUser: async (a) => (a === "Bearer pro" ? PRO : a === "Bearer free" ? FREE : null),
    isPro: async (u) => u === PRO,
    airport: async (iata) => (iata in airports ? { icao: airports[iata] } : undefined),
    loadMeta: async (iata) => {
      const r = store.rows.get(iata);
      if (!r) return null;
      const { geojson: _g, ...meta } = r;
      return meta;
    },
    loadGeojson: async (iata) => store.rows.get(iata)?.geojson ?? null,
    tryLock: async (iata, lease) => {
      store.calls.push(`lock ${iata}`);
      return store.tryLock(iata, lease);
    },
    unlock: async (iata, token) => store.release(iata, token),
    saveOk: async (r) => {
      store.put({
        iata: r.iata,
        icao: r.icao,
        status: "ok",
        geojson: JSON.parse(JSON.stringify(r.geojson)),
        etag: r.etag,
        bytes: r.bytes,
        feature_counts: r.counts,
        osm_timestamp: r.osmTimestamp,
        empty_reason: null,
        fetched_at: store.iso(),
        next_attempt_at: null,
        attempts: 0,
        error: null,
      });
      store.release(r.iata, r.token);
    },
    saveEmpty: async (iata, icao, token, reason, osm) => {
      store.put({
        iata,
        icao,
        status: "empty",
        geojson: null,
        etag: null,
        empty_reason: reason,
        osm_timestamp: osm,
        fetched_at: store.iso(),
        next_attempt_at: null,
        attempts: 0,
        error: null,
      });
      store.release(iata, token);
    },
    saveFailure: async (iata, icao, token, error) => {
      const prev = store.base(iata, icao);
      const attempts = prev.attempts + 1;
      const next = store.iso(Math.min(DAY, 15 * 60_000 * 2 ** (attempts - 1)));
      store.put({ ...prev, attempts, next_attempt_at: next, error });
      store.release(iata, token);
      return next;
    },
    prefetchTargets: async (limit) =>
      ["DEL", "BOM", "COK"].slice(0, limit).map((iata) => ({ iata, icao: airports[iata]! })),
    fetch: fetchImpl,
    now: () => new Date(clock.t),
    log: () => {},
    waitUntil: (p) => background.push(p),
    inflight: new Map<string, Promise<BuildResult | null>>(),
    foregroundMs: opts.foregroundMs ?? 1_000,
  };
  return { deps, store, fetchCalls, queries, clock, background };
}

const get = (deps: TerminalMapDeps, q: string, auth = "Bearer pro", inm = "") =>
  handleGet(deps, new URL(`https://x/terminal-map?${q}`), auth, inm);

// deno-lint-ignore no-explicit-any
type Body = any;

Deno.test("terminal-map: auth, input and unknown airport", async () => {
  const { deps } = setup();
  assertEquals((await get(deps, "iata=COK", "")).status, 401);
  assertEquals((await get(deps, "iata=CO", "Bearer pro")).status, 400);
  assertEquals((await get(deps, "iata=ZZZ", "Bearer pro")).status, 404);
  assertEquals(((await get(deps, "iata=ZZZ")).body as Body).error, "not_found");
});

Deno.test("terminal-map: free users get metadata, not the map", async () => {
  const { deps, fetchCalls, store } = setup();
  const meta = await get(deps, "iata=cok&meta=1", "Bearer free");
  assertEquals(meta.status, 200);
  assertEquals((meta.body as Body).status, "unknown");
  assertEquals((meta.body as Body).available, null);
  assertEquals((meta.body as Body).attribution, ATTRIBUTION);
  const map = await get(deps, "iata=COK", "Bearer free");
  assertEquals(map.status, 402);
  assertEquals((map.body as Body).error, "pro_required");
  assertEquals(fetchCalls.length, 0, "neither meta nor a free user triggers Overpass");
  assertEquals(store.calls.length, 0);
});

Deno.test("terminal-map: first request builds from Overpass, stores, returns the map with attribution", async () => {
  const { deps, store, fetchCalls } = setup();
  const r = await get(deps, "iata=COK");
  assertEquals(r.status, 200);
  const b = r.body as Body;
  assertEquals(b.status, "ok");
  assertEquals(b.attribution, "© OpenStreetMap contributors (ODbL)");
  assertEquals(b.license, "ODbL-1.0");
  assertEquals(b.feature_counts, { terminals: 2, gates: 2, pois: 3 });
  assertEquals(b.geojson.type, "FeatureCollection");
  assertEquals(b.geojson.attribution, ATTRIBUTION);
  assertEquals(b.stale, false);
  assertEquals(r.headers?.etag, `"${b.etag}"`);
  assert(/^[0-9a-f]{32}$/.test(b.etag));
  assertEquals(fetchCalls, [OVERPASS_URLS[0]]);
  assertEquals(store.rows.get("COK")!.status, "ok");
  assertEquals(store.locks.size, 0, "lease released");

  // metadata now says available, for free users too
  const meta = (await get(deps, "iata=COK&meta=1", "Bearer free")).body as Body;
  assertEquals([meta.status, meta.available, meta.stale], ["ok", true, false]);
});

Deno.test("terminal-map: a fresh cache is served without Overpass; ETag gives 304", async () => {
  const { deps, fetchCalls, clock } = setup();
  const first = await get(deps, "iata=COK");
  const etag = (first.body as Body).etag;
  clock.t += OK_TTL_MS - 60_000; // 29.99 days later: still fresh
  const second = await get(deps, "iata=COK");
  assertEquals(second.status, 200);
  assertEquals((second.body as Body).etag, etag);
  const notModified = await get(deps, "iata=COK", "Bearer pro", `W/"${etag}", "other"`);
  assertEquals(notModified.status, 304);
  assertEquals(notModified.body, null);
  assertEquals(fetchCalls.length, 1);
});

Deno.test("terminal-map: a stale map is served at once and refreshed in the background", async () => {
  const { deps, fetchCalls, clock, background, store } = setup();
  await get(deps, "iata=COK");
  clock.t += OK_TTL_MS + 60_000;
  const r = await get(deps, "iata=COK");
  assertEquals(r.status, 200);
  assertEquals([(r.body as Body).stale, (r.body as Body).refreshing], [true, true]);
  await Promise.all(background);
  assertEquals(fetchCalls.length, 2);
  assertEquals(store.rows.get("COK")!.fetched_at, new Date(clock.t).toISOString());
});

Deno.test("terminal-map: 'no terminal data' is cached for 7 days, then re-checked", async () => {
  const bare: OverpassResponse = { elements: [{ type: "way", id: 1, tags: { aeroway: "aerodrome", icao: "VABB" } }] };
  const { deps, fetchCalls, clock } = setup({
    overpass: async () => ({ ok: true, status: 200, json: async () => bare }),
  });
  const r = await get(deps, "iata=BOM");
  assertEquals(r.status, 200);
  assertEquals([(r.body as Body).status, (r.body as Body).available, (r.body as Body).empty_reason], [
    "empty",
    false,
    "no_terminals",
  ]);
  assertEquals((r.body as Body).attribution, ATTRIBUTION);
  clock.t += EMPTY_TTL_MS - 60_000;
  assertEquals(((await get(deps, "iata=BOM")).body as Body).status, "empty");
  assertEquals(fetchCalls.length, 1, "empty answer cached");
  clock.t += 2 * 60_000;
  await get(deps, "iata=BOM");
  assertEquals(fetchCalls.length, 2, "re-checked after 7 days");
});

Deno.test("terminal-map: an airport without ICAO is empty without calling Overpass", async () => {
  const { deps, fetchCalls } = setup();
  const r = await get(deps, "iata=IXX");
  assertEquals((r.body as Body).status, "empty");
  assertEquals((r.body as Body).empty_reason, "no_icao");
  assertEquals(fetchCalls.length, 0);
});

Deno.test("terminal-map: falls back to the second Overpass instance", async () => {
  const { deps, fetchCalls } = setup({
    overpass: async (url) =>
      url === OVERPASS_URLS[0]
        ? { ok: false, status: 504, json: async () => ({}) }
        : { ok: true, status: 200, json: async () => WITH_AERODROME },
  });
  const r = await get(deps, "iata=COK");
  assertEquals(r.status, 200);
  assertEquals(fetchCalls, OVERPASS_URLS.slice(0, 2));
  assertEquals(OVERPASS_URLS, [
    "https://overpass-api.de/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
    "https://overpass.private.coffee/api/interpreter",
  ]);
});

const isLite = (q: string) => !q.includes("area.ta") && /\(terminal\|gate\|baggage_claim\)/.test(q);

Deno.test("terminal-map: a timed-out full query falls back to the lite query on the next instance", async () => {
  const { deps, fetchCalls, queries, store } = setup({
    overpass: async (_url, n) =>
      n === 1
        ? { ok: true, status: 200, json: async () => ({ elements: [], remark: "runtime error: Query timed out" }) }
        : { ok: true, status: 200, json: async () => WITH_AERODROME },
  });
  const r = await get(deps, "iata=COK");
  assertEquals(r.status, 200);
  assertEquals(fetchCalls, OVERPASS_URLS.slice(0, 2));
  assertEquals(queries.map(isLite), [false, true]);
  // smaller server-side timeout than before (60): Overpass schedules it sooner
  assert(queries.every((q) => q.startsWith(`[out:json][timeout:${OVERPASS_QUERY_TIMEOUT_S}];`)));
  assertEquals(OVERPASS_QUERY_TIMEOUT_S, 30);
  assert(OVERPASS_TIMEOUT_MS > OVERPASS_QUERY_TIMEOUT_S * 1000, "Overpass gives up before we abort");
  assertEquals(store.rows.get("COK")!.status, "ok");
});

Deno.test("terminal-map: a client-side timeout also switches to lite; a refusal does not", async () => {
  const timeout = () => Promise.reject(new DOMException("signal timed out", "TimeoutError"));
  const a = setup({
    overpass: async (_url, n) => (n === 1 ? timeout() : { ok: true, status: 200, json: async () => WITH_AERODROME }),
  });
  assertEquals((await get(a.deps, "iata=COK")).status, 200);
  assertEquals(a.queries.map(isLite), [false, true]);

  const b = setup({
    overpass: async (_url, n) =>
      n === 1
        ? { ok: false, status: 429, json: async () => ({}) }
        : { ok: true, status: 200, json: async () => WITH_AERODROME },
  });
  assertEquals((await get(b.deps, "iata=COK")).status, 200);
  assertEquals(b.queries.map(isLite), [false, false], "429 is the instance, not the query: full query next");
});

Deno.test("terminal-map: lite stays on after a timeout; a single configured instance retries lite on itself", async () => {
  const gateway = async () => ({ ok: false, status: 504, json: async () => ({}) });
  const all = setup({ overpass: gateway });
  assertEquals((await get(all.deps, "iata=COK")).status, 503);
  assertEquals(all.fetchCalls, [...OVERPASS_URLS]);
  assertEquals(all.queries.map(isLite), [false, true, true]);

  const one = setup({ overpass: gateway });
  one.deps.overpassUrls = ["https://only/api/interpreter"];
  assertEquals((await get(one.deps, "iata=COK")).status, 503);
  assertEquals(one.fetchCalls, ["https://only/api/interpreter", "https://only/api/interpreter"]);
  assertEquals(one.queries.map(isLite), [false, true]);
});

Deno.test("terminal-map: a lite result never replaces a stored map that has POIs (refresh keeps it)", async () => {
  const { deps, store, clock, background, queries } = setup({
    overpass: async (_url, n) =>
      n === 2
        ? { ok: true, status: 200, json: async () => ({ elements: [], remark: "runtime error: Query timed out" }) }
        : { ok: true, status: 200, json: async () => WITH_AERODROME },
  });
  await get(deps, "iata=COK");
  store.put({ ...store.rows.get("COK")!, feature_counts: { terminals: 1, gates: 2, pois: 5 } });
  const before = store.rows.get("COK")!;
  clock.t += OK_TTL_MS + 60_000;
  const r = await get(deps, "iata=COK");
  assertEquals([(r.body as Body).stale, (r.body as Body).refreshing], [true, true]);
  await Promise.all(background);
  assertEquals(queries.map(isLite), [false, false, true]);
  const after = store.rows.get("COK")!;
  assertEquals([after.status, after.etag, after.fetched_at, after.feature_counts.pois], [
    "ok",
    before.etag,
    before.fetched_at,
    5,
  ]);
  assertEquals(after.attempts, 1, "recorded as a failed refresh: normal back-off, retried later");
  assert(after.next_attempt_at);
  assertEquals(store.locks.size, 0, "lease released");

  // With no map stored yet (or one without POIs), the lite map is stored as usual.
  const fresh = setup({
    overpass: async (_url, n) =>
      n === 1
        ? { ok: false, status: 504, json: async () => ({}) }
        : { ok: true, status: 200, json: async () => WITH_AERODROME },
  });
  assertEquals((await get(fresh.deps, "iata=COK")).status, 200);
  assertEquals(fresh.store.rows.get("COK")!.status, "ok");
});

Deno.test("terminal-map: attempts stop at the build deadline", async () => {
  const { deps, fetchCalls } = setup({
    overpass: async () => ({ ok: false, status: 504, json: async () => ({}) }),
  });
  deps.buildDeadlineMs = 10_000; // less than MIN_FALLBACK_MS left after the first failure
  assertEquals((await get(deps, "iata=COK")).status, 503);
  assertEquals(fetchCalls.length, 1);
});

Deno.test("terminal-map: attemptPlan order", () => {
  const timedOut = new OverpassError("x", true, 504, "HTTP 504");
  const refused = new OverpassError("x", true, 406, "HTTP 406");
  const p = attemptPlan(["a", "b", "c"]);
  assertEquals(p.next(null), { url: "a", lite: false });
  assertEquals(p.next(refused), { url: "b", lite: false });
  assertEquals(p.next(timedOut), { url: "c", lite: true });
  assertEquals(p.next(refused), null);
  const q = attemptPlan(["a", "b"]);
  q.next(null);
  assertEquals(q.next(timedOut), { url: "b", lite: true });
  assertEquals(q.next(timedOut), null, "lite already tried");
  assertEquals(attemptPlan([]).next(null), null);
});

Deno.test("terminal-map: a 400 from Overpass is not retried on the fallback", async () => {
  const { deps, fetchCalls } = setup({ overpass: async () => ({ ok: false, status: 400, json: async () => ({}) }) });
  const r = await get(deps, "iata=COK");
  assertEquals(r.status, 503);
  assertEquals(fetchCalls.length, 1);
});

Deno.test("terminal-map: failures back off (503 with retry_after) and do not hammer Overpass", async () => {
  const { deps, fetchCalls, clock, store } = setup({
    overpass: async () => {
      throw Object.assign(new TypeError("fetch failed"), { cause: { code: "ECONNRESET" } });
    },
  });
  const r = await get(deps, "iata=COK");
  assertEquals(r.status, 503);
  assertEquals((r.body as Body).error, "map_unavailable");
  assertEquals((r.body as Body).retry_after_s, 900);
  assertEquals(r.headers?.["retry-after"], "900");
  assertEquals(fetchCalls.length, 3, "each instance tried once (full query: a reset is not a timeout)");
  assertEquals(store.rows.get("COK")!.status, "error");
  // within the back-off: no new fetch
  clock.t += 10 * 60_000;
  const again = await get(deps, "iata=COK");
  assertEquals(again.status, 503);
  assertEquals((again.body as Body).retry_after_s, 300);
  assertEquals(fetchCalls.length, 3);
  // after it: one more try, longer back-off
  clock.t += 6 * 60_000;
  await get(deps, "iata=COK");
  assertEquals(fetchCalls.length, 6);
  assertEquals(store.rows.get("COK")!.attempts, 2);
});

Deno.test("terminal-map: a failed refresh keeps serving the old map", async () => {
  let fail = false;
  const { deps, clock, background } = setup({
    overpass: async () =>
      fail
        ? { ok: false, status: 503, json: async () => ({}) }
        : { ok: true, status: 200, json: async () => WITH_AERODROME },
  });
  await get(deps, "iata=COK");
  fail = true;
  clock.t += OK_TTL_MS + 1;
  assertEquals((await get(deps, "iata=COK")).status, 200);
  await Promise.all(background);
  const r = await get(deps, "iata=COK");
  assertEquals(r.status, 200);
  assertEquals([(r.body as Body).stale, (r.body as Body).refreshing], [true, false], "backing off: no refresh");
});

Deno.test("terminal-map: another isolate holds the lock → 202 building, no second fetch", async () => {
  const { deps, store, fetchCalls } = setup();
  store.tryLock("COK", 150); // e.g. the cron or another isolate
  const r = await get(deps, "iata=COK");
  assertEquals(r.status, 202);
  assertEquals((r.body as Body).status, "building");
  assertEquals((r.body as Body).retry_after_s, 10);
  assertEquals(r.headers?.["retry-after"], "10");
  assertEquals(fetchCalls.length, 0);
});

Deno.test("terminal-map: concurrent requests in one isolate share one fetch", async () => {
  let release!: () => void;
  const gate = new Promise<void>((r) => (release = r));
  const { deps, fetchCalls } = setup({
    overpass: async () => {
      await gate;
      return { ok: true, status: 200, json: async () => WITH_AERODROME };
    },
  });
  const a = get(deps, "iata=COK");
  const b = get(deps, "iata=COK");
  await new Promise((r) => setTimeout(r, 10));
  release();
  const [ra, rb] = await Promise.all([a, b]);
  assertEquals([ra.status, rb.status], [200, 200]);
  assertEquals(fetchCalls.length, 1);
});

Deno.test("terminal-map: a slow build answers 202 within the foreground budget and finishes in the background", async () => {
  let release!: () => void;
  const gate = new Promise<void>((r) => (release = r));
  const { deps, background, store, fetchCalls } = setup({
    foregroundMs: 30,
    overpass: async () => {
      await gate;
      return { ok: true, status: 200, json: async () => WITH_AERODROME };
    },
  });
  const started = Date.now();
  const r = await get(deps, "iata=COK");
  assert(Date.now() - started < 1_000);
  assertEquals(r.status, 202);
  assertEquals(background.length, 1, "kept alive with waitUntil");
  // a second request while it runs: still building, no new fetch
  assertEquals((await get(deps, "iata=COK")).status, 202);
  release();
  await Promise.all(background);
  assertEquals(store.rows.get("COK")!.status, "ok");
  assertEquals((await get(deps, "iata=COK")).status, 200);
  assertEquals(fetchCalls.length, 1);
});

Deno.test("terminal-map: cron prefetch builds up to 5 airports one at a time and skips locked ones", async () => {
  let active = 0;
  let maxActive = 0;
  const { deps, store, fetchCalls } = setup({
    overpass: async () => {
      active++;
      maxActive = Math.max(maxActive, active);
      await new Promise((r) => setTimeout(r, 1));
      active--;
      return { ok: true, status: 200, json: async () => WITH_AERODROME };
    },
  });
  store.tryLock("BOM", 150);
  const stats = await prefetch(deps);
  assertEquals(stats.targets, 3);
  assertEquals(stats.built, ["DEL", "COK"]);
  assertEquals(stats.skipped, ["BOM"]);
  assertEquals(fetchCalls.length, 2);
  assertEquals(maxActive, 1, "sequential");
  // out of time budget: nothing new starts
  const late = await prefetch(deps, 0);
  assertEquals(late.built, []);
  assertEquals(late.skipped.length, 3);
});

Deno.test("terminal-map: a cached map still requires the current user's flight grant", async () => {
  const { deps } = setup();
  const flight = "11111111-2222-3333-4444-555555555555";
  const allowed = { ...deps, flightAccess: async (user: string, id: string, airport: string) =>
    user === FREE && id === flight && airport === "COK" };
  const path = "iata=cok&flight_id=" + flight;
  assertEquals((await get(allowed, path, "Bearer free")).status, 200);
  assertEquals((await get({ ...allowed, flightAccess: async () => false }, path, "Bearer free")).status, 402);
  assertEquals((await get(allowed, path + "x", "Bearer free")).status, 402);
});
