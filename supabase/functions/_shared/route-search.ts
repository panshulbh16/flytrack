// Search by route or airport (docs/P3_CONTRACTS.md B5). Pure flow over small interfaces, so the cache,
// the quota, the provider and the single bulk write are unit-tested without Supabase.
//
// One airport-day of departures is fetched from the provider at most every 6 h (route_search_cache), costs
// 2 units of the caller's daily search quota, and is then filtered by arrival airport and airline.
//
// Results are built from the provider snapshot, NOT through ingest: no history rows, no alert evaluation, no
// fan-out, no polling. The page of results (200 by default, the shipped apps' list size) is written with ONE bulk "insert, ignore
// duplicates" (RouteSearchStore.saveLegs) so every result carries a real flights.id: the apps (shipped ones
// included) track a result with one user_flights insert, exactly like a flight-number result. Those rows are
// inert (next_poll_at = null, last_polled_at = null, tracker_count = 0), so the poller never claims them until
// someone tracks one; the user_flights trigger (refresh_flight_trackers) then sets next_poll_at = now() and the
// first poll ingests the flight normally. Rows that already exist are never modified.
//
// The whole request runs inside a time budget (ROUTE_SEARCH_BUDGET_MS): the provider gets what is left minus
// a reserve for the database round trips, then is aborted (stale cache if any, else provider_error).
import { type BudgetDecision, type BudgetGate, ProviderBudgetError, type ProviderCallContext } from "./budget-policy.ts";
import { budgetSearchError, SearchError, snapshotToPatch } from "./engine.ts";
import { snapshotState } from "./diff.ts";
import type { FlightRow, FlightSnapshot } from "./types.ts";

export const ROUTE_SEARCH_COST = 2;
export const ROUTE_CACHE_HOURS = 6;
/** Dates searchable by route: yesterday (late-night departures) up to this many days ahead. */
export const ROUTE_SEARCH_MAX_DAYS_AHEAD = 30;
/**
 * Results per page when the body has no `limit`. This is the list size the shipped apps got before paging
 * existed (they send no `limit` and have no "show more"), so an airport-only search keeps showing as much of
 * the day as it always did. Still one bulk write and one read, whatever the page size.
 */
export const ROUTE_SEARCH_PAGE_SIZE = 200;
/** Largest `limit` a caller may ask for. */
export const ROUTE_SEARCH_MAX_PAGE_SIZE = 200;
/** A whole airport-day can hold hundreds of departures; nothing past this many is ever listed. */
export const ROUTE_SEARCH_MAX_RESULTS = 500;
/** Wall-clock budget for one search-route request (the gateway kills far later; the apps want an answer). */
export const ROUTE_SEARCH_BUDGET_MS = 9_000;
/** Kept back from the provider for the DB round trips after it (quota, cache, bulk write, response joins). */
export const ROUTE_SEARCH_DB_RESERVE_MS = 2_000;
/** Never start a provider call with less than this left: it would only burn quota and units. */
export const ROUTE_SEARCH_MIN_PROVIDER_MS = 1_000;

export interface RouteSearchInput {
  dep: string;
  arr?: string | null;
  date: string;
  airline?: string | null;
  /** Page size, 1..ROUTE_SEARCH_MAX_PAGE_SIZE (default ROUTE_SEARCH_PAGE_SIZE). */
  limit?: number | null;
  /** Results to skip ("show more" passes the previous response's next_offset). */
  offset?: number | null;
}

export interface NormalizedRouteQuery {
  dep: string;
  arr: string | null;
  date: string;
  airline: string | null;
  limit: number;
  offset: number;
}

export interface RouteSearchPage {
  /** This page's rows (stored flights.id; fields from the newest of stored row and snapshot), earliest first. */
  rows: FlightRow[];
  /** Matching departures that day (capped at ROUTE_SEARCH_MAX_RESULTS). */
  total: number;
  /** Offset of the next page, or null when this is the last one. */
  nextOffset: number | null;
}

export interface RouteSearchOptions {
  /** Epoch ms the request started (defaults to deps.now()). */
  startedAt?: number;
  budgetMs?: number;
  /** Real-time timer used to cut the provider off; tests inject one. */
  setTimer?: (fn: () => void, ms: number) => unknown;
  clearTimer?: (handle: unknown) => void;
  /** The searching user, for the budget log (class route_search). */
  userId?: string | null;
}

/** The deps searchRoute needs: deliberately no Repo, so it cannot fall back to per-flight queries. */
export interface RouteSearchDeps {
  provider: {
    name: string;
    getAirportDepartures(
      iata: string,
      fromLocal: string,
      toLocal: string,
      opts?: { signal?: AbortSignal },
    ): Promise<FlightSnapshot[]>;
    /** Budget scope (docs/LAUNCH_CORE_SPEC.md A.3): requests of the returned view carry class and user. */
    scoped?(ctx: ProviderCallContext): {
      getAirportDepartures(
        iata: string,
        fromLocal: string,
        toLocal: string,
        opts?: { signal?: AbortSignal },
      ): Promise<FlightSnapshot[]>;
    };
  };
  /** The provider budget gate; asked (read-only) before the user's search units are reserved. */
  budget?: BudgetGate;
  now: () => Date;
  log?: (msg: string, extra?: Record<string, unknown>) => void;
}

export interface RouteCacheEntry {
  payload: FlightSnapshot[];
  fetchedAt: string;
}

/** route_search_cache + the search quota (reserve_search_units), per caller. */
export interface RouteSearchStore {
  getCache(dep: string, date: string): Promise<RouteCacheEntry | null>;
  putCache(dep: string, date: string, payload: FlightSnapshot[], fetchedAt: string): Promise<void>;
  /** Atomically reserves `cost` quota units for the caller; false when fewer are left. */
  reserveUnits(cost: number): Promise<boolean>;
  /**
   * ONE bulk write: inserts the rows that do not exist yet (unique leg key, ignore duplicates; never updates
   * an existing row) and returns the stored row for every input, existing ones included, in any order.
   */
  saveLegs(rows: Partial<FlightRow>[]): Promise<FlightRow[]>;
}

const IATA_RE = /^[A-Z0-9]{3}$/;
const AIRLINE_RE = /^[A-Z0-9]{2}$/;
const DAY_MS = 86_400_000;

/** Validates and upper-cases the body. Throws SearchError("bad_input") with a user-facing message. */
export function normalizeRouteQuery(input: RouteSearchInput, now: Date): NormalizedRouteQuery {
  const dep = String(input.dep ?? "").trim().toUpperCase();
  const arrRaw = input.arr == null ? "" : String(input.arr).trim().toUpperCase();
  const airlineRaw = input.airline == null ? "" : String(input.airline).trim().toUpperCase();
  const date = String(input.date ?? "").trim();
  if (!IATA_RE.test(dep)) throw new SearchError("bad_input", "Departure airport must be a 3-letter code, e.g. DEL");
  if (arrRaw && !IATA_RE.test(arrRaw)) {
    throw new SearchError("bad_input", "Arrival airport must be a 3-letter code, e.g. BOM");
  }
  if (arrRaw && arrRaw === dep) throw new SearchError("bad_input", "Departure and arrival airports must differ");
  if (airlineRaw && !AIRLINE_RE.test(airlineRaw)) {
    throw new SearchError("bad_input", "Airline must be a 2-character code, e.g. 6E");
  }
  const limit = input.limit == null ? ROUTE_SEARCH_PAGE_SIZE : Number(input.limit);
  const offset = input.offset == null ? 0 : Number(input.offset);
  if (!Number.isInteger(limit) || limit < 1 || limit > ROUTE_SEARCH_MAX_PAGE_SIZE) {
    throw new SearchError("bad_input", `limit must be 1 to ${ROUTE_SEARCH_MAX_PAGE_SIZE}`);
  }
  if (!Number.isInteger(offset) || offset < 0 || offset >= ROUTE_SEARCH_MAX_RESULTS) {
    throw new SearchError("bad_input", `offset must be 0 to ${ROUTE_SEARCH_MAX_RESULTS - 1}`);
  }
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) throw new SearchError("bad_input", "Date must be YYYY-MM-DD");
  const day = Date.parse(`${date}T00:00:00Z`);
  if (
    Number.isNaN(day) || day < now.getTime() - 2 * DAY_MS ||
    day > now.getTime() + ROUTE_SEARCH_MAX_DAYS_AHEAD * DAY_MS
  ) {
    throw new SearchError("bad_input", `Date must be between yesterday and ${ROUTE_SEARCH_MAX_DAYS_AHEAD} days ahead`);
  }
  return { dep, arr: arrRaw || null, date, airline: airlineRaw || null, limit, offset };
}

export function isRouteCacheFresh(entry: RouteCacheEntry | null, now: Date): boolean {
  if (!entry) return false;
  const t = Date.parse(entry.fetchedAt);
  return !Number.isNaN(t) && now.getTime() - t < ROUTE_CACHE_HOURS * 3_600_000;
}

/** That day's departures matching the filters, earliest first (only legs leaving `dep` on `date`). */
export function filterDepartures(
  snaps: readonly FlightSnapshot[],
  q: Pick<NormalizedRouteQuery, "dep" | "arr" | "date" | "airline">,
): FlightSnapshot[] {
  return snaps
    .filter((s) => s.depIata === q.dep && s.date === q.date)
    .filter((s) => !q.arr || s.arrIata === q.arr)
    .filter((s) => !q.airline || s.carrier === q.airline)
    .sort((a, b) =>
      (Date.parse(a.schedDep ?? "") || 0) - (Date.parse(b.schedDep ?? "") || 0) ||
      `${a.carrier}${a.number}`.localeCompare(`${b.carrier}${b.number}`)
    )
    .slice(0, ROUTE_SEARCH_MAX_RESULTS);
}

/**
 * Milliseconds the provider may take: the budget left after `elapsedMs`, minus the DB reserve. Below
 * ROUTE_SEARCH_MIN_PROVIDER_MS it is 0 (do not call the provider at all).
 */
export function providerBudgetMs(elapsedMs: number, budgetMs = ROUTE_SEARCH_BUDGET_MS): number {
  const left = budgetMs - Math.max(0, elapsedMs) - ROUTE_SEARCH_DB_RESERVE_MS;
  return left >= ROUTE_SEARCH_MIN_PROVIDER_MS ? left : 0;
}

export class RouteTimeoutError extends Error {
  constructor(ms: number) {
    super(`provider took longer than ${ms} ms`);
  }
}

/** Runs `fn` with an AbortSignal that fires after `ms`; rejects with RouteTimeoutError at that moment. */
export function withDeadline<T>(
  ms: number,
  fn: (signal: AbortSignal) => Promise<T>,
  setTimer: (fn: () => void, ms: number) => unknown = (f, t) => setTimeout(f, t),
  clearTimer: (handle: unknown) => void = (h) => clearTimeout(h as number),
): Promise<T> {
  const ctl = new AbortController();
  return new Promise<T>((resolve, reject) => {
    const handle = setTimer(() => {
      ctl.abort(new RouteTimeoutError(ms));
      reject(new RouteTimeoutError(ms));
    }, ms);
    fn(ctl.signal).then(
      (v) => {
        clearTimer(handle);
        resolve(v);
      },
      (e) => {
        clearTimer(handle);
        reject(e);
      },
    );
  });
}

/**
 * The flights row written for a result nobody tracks yet: snapshot fields plus the alert baseline (so the
 * first poll after Track alerts only on real changes), and nothing that makes the poller pick it up.
 */
export function inertLegRow(s: FlightSnapshot, provider: string): Partial<FlightRow> {
  return {
    ...snapshotToPatch(s, provider),
    alert_state: snapshotState(s),
    live_seen: !!s.live,
    last_polled_at: null,
    next_poll_at: null,
  };
}

const legKey = (c: string, n: string, d: string, dep: string) => `${c}|${n}|${d}|${dep}`;

/**
 * What the result list shows for one leg: the stored row when it is at least as new as the snapshot (a
 * tracked flight is polled), else the stored row's identity with the snapshot's fields, dated `snapsAt`.
 * Display only: nothing is written back.
 */
export function presentLeg(stored: FlightRow, s: FlightSnapshot, snapsAt: string | null, provider: string): FlightRow {
  const storedAt = stored.last_polled_at ? Date.parse(stored.last_polled_at) : NaN;
  const snapAt = snapsAt ? Date.parse(snapsAt) : NaN;
  if (!Number.isNaN(storedAt) && (Number.isNaN(snapAt) || storedAt >= snapAt)) return stored;
  if (
    s.providerUpdatedAt && stored.provider_updated_at &&
    Date.parse(s.providerUpdatedAt) < Date.parse(stored.provider_updated_at)
  ) return stored;
  const { carrier_iata: _c, flight_number: _n, flight_date: _d, dep_iata: _dep, provider: _p, ...fields } =
    snapshotToPatch(s, provider);
  return { ...stored, ...fields, last_polled_at: snapsAt ?? stored.last_polled_at } as FlightRow;
}

/**
 * Runs one route search. Cache fresh → no provider call and no quota. Otherwise reserve 2 units and fetch
 * the whole airport-day within the time budget; when the quota is used up, the provider fails or it runs out
 * of time, a stale cache entry is still served, else rate_limited / provider_error.
 *
 * Database round trips per request are constant: getCache, at most one reserveUnits, at most one putCache
 * and exactly one saveLegs (none when the page is empty), whatever the number of departures.
 */
export async function searchRoute(
  deps: RouteSearchDeps,
  store: RouteSearchStore,
  input: RouteSearchInput,
  opts: RouteSearchOptions = {},
): Promise<RouteSearchPage> {
  const now = deps.now();
  const startedAt = opts.startedAt ?? now.getTime();
  const q = normalizeRouteQuery(input, now);
  const cached = await store.getCache(q.dep, q.date);

  const provider = deps.provider.scoped?.({ budgetClass: "route_search", userId: opts.userId ?? null }) ??
    deps.provider;
  let pre: BudgetDecision | null = null;
  let snaps: FlightSnapshot[];
  // When the snapshots come from the cache, this is when the provider produced them.
  let snapsAt = cached?.fetchedAt ?? null;
  if (cached && isRouteCacheFresh(cached, now)) {
    snaps = cached.payload;
  } else {
    const budget = providerBudgetMs(deps.now().getTime() - startedAt, opts.budgetMs);
    if (budget === 0) {
      if (!cached) throw new SearchError("provider_error", "Flight search took too long. Try again.");
      snaps = cached.payload;
    } else if ((pre = (await deps.budget?.check("route_search")) ?? null) !== null && !pre.granted) {
      // The global budget says no: the user's daily search units are not touched.
      if (!cached) throw budgetSearchError(pre);
      snaps = cached.payload;
    } else if (!(await store.reserveUnits(ROUTE_SEARCH_COST))) {
      if (!cached) throw new SearchError("rate_limited", "Too many searches today. Try again later.");
      snaps = cached.payload; // out of quota: a stale day is better than nothing
    } else {
      let fetched: FlightSnapshot[] | null = null;
      try {
        fetched = await withDeadline(
          budget,
          (signal) => provider.getAirportDepartures(q.dep, `${q.date}T00:00`, `${q.date}T23:59`, { signal }),
          opts.setTimer,
          opts.clearTimer,
        );
      } catch (e) {
        const timedOut = e instanceof RouteTimeoutError;
        if (!cached && e instanceof ProviderBudgetError) throw budgetSearchError(e.decision);
        if (!cached) {
          throw new SearchError(
            "provider_error",
            timedOut
              ? "Flight data provider is slow right now. Try again."
              : `Flight data provider error: ${String(e)}`,
          );
        }
        deps.log?.("route search provider failed, serving stale cache", {
          dep: q.dep,
          date: q.date,
          error: String(e),
          timedOut,
        });
      }
      if (fetched) {
        const at = deps.now().toISOString();
        snapsAt = at;
        // Only what the result list needs is kept: the provider's raw payload can be large.
        snaps = fetched.map(({ raw: _raw, ...s }) => s as FlightSnapshot);
        try {
          await store.putCache(q.dep, q.date, snaps, at);
        } catch (e) {
          deps.log?.("route cache write failed", { dep: q.dep, date: q.date, error: String(e) });
        }
      } else {
        snaps = cached!.payload;
      }
    }
  }

  const matching = filterDepartures(snaps, q);
  const page = matching.slice(q.offset, q.offset + q.limit);
  const nextOffset = q.offset + page.length < matching.length ? q.offset + page.length : null;
  if (!page.length) return { rows: [], total: matching.length, nextOffset: null };

  const stored = await store.saveLegs(page.map((s) => inertLegRow(s, deps.provider.name)));
  const byKey = new Map(stored.map((r) => [legKey(r.carrier_iata, r.flight_number, r.flight_date, r.dep_iata), r]));
  const rows: FlightRow[] = [];
  for (const s of page) {
    const row = byKey.get(legKey(s.carrier, s.number, s.date, s.depIata));
    if (!row) {
      // cannot happen with a correct saveLegs; a result without an id could not be tracked, so drop it
      deps.log?.("route search: leg missing after saveLegs", { flight: `${s.carrier}${s.number}`, date: s.date });
      continue;
    }
    rows.push(presentLeg(row, s, snapsAt, deps.provider.name));
  }
  return { rows, total: matching.length, nextOffset };
}
