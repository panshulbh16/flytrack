// Terminal-map request handling (docs/P4_CONTRACTS.md section 4a), free of Supabase so it is unit-tested
// with fakes. index.ts wires auth, the Pro check, the terminal_maps RPCs and the real fetch.
//
// GET ?iata=DEL            Pro. The map, built on demand from OpenStreetMap (Overpass) when missing/stale.
// GET ?iata=DEL&meta=1     Any signed-in user. Availability + counts, never triggers a build.
// POST (x-cron-secret)     Prefetch: warms up to 5 airports of Pro-tracked flights in the next 48 h.
import {
  ATTRIBUTION,
  buildFromOverpass,
  buildQuery,
  etagOf,
  type FetchLike,
  LICENSE,
  OVERPASS_URLS,
  OverpassError,
  type OverpassResponse,
  postOverpass,
} from "../_shared/terminal-maps.ts";

export const OK_TTL_MS = 30 * 86_400_000; // an 'ok' map is fresh for 30 days
export const EMPTY_TTL_MS = 7 * 86_400_000; // "OSM has no terminal data" is re-checked after 7 days
export const FOREGROUND_MS = 40_000; // a request never waits longer than this for a build (then 202)
export const BUILD_DEADLINE_MS = 110_000; // a build (all Overpass attempts) gives up after this
// Per Overpass request. The query's own [timeout:] is 5 s less, so Overpass gives up (and frees its slot) before
// we abort. A small [timeout:] also gets the query scheduled sooner: Overpass admits queries by their declared
// cost, and from Supabase's shared egress IPs [timeout:60] queued until the client timed out.
export const OVERPASS_TIMEOUT_MS = 35_000;
export const OVERPASS_QUERY_TIMEOUT_S = 30;
export const LEASE_SECONDS = 150; // > BUILD_DEADLINE_MS, so a live build never loses its lease
export const BUILDING_RETRY_S = 10;
export const PREFETCH_LIMIT = 5;
export const PREFETCH_BUDGET_MS = 130_000; // whole cron run, under the Edge wall-clock limit (150 s)
const PREFETCH_MIN_BUILD_MS = 30_000; // no new prefetch build starts with less time left
const MIN_FALLBACK_MS = 15_000; // only try another attempt with at least this much time left

export type MapStatus = "ok" | "empty" | "error";

export interface FeatureCounts {
  terminals: number;
  gates: number;
  pois: number;
}

/** A terminal_maps row without the geojson. */
export interface MapMeta {
  iata: string;
  icao: string | null;
  status: MapStatus;
  etag: string | null;
  bytes: number | null;
  feature_counts: FeatureCounts;
  osm_timestamp: string | null;
  empty_reason: string | null;
  fetched_at: string | null;
  next_attempt_at: string | null;
  attempts: number;
  error: string | null;
}

export type BuildResult =
  | { kind: "ok" | "empty" }
  | { kind: "failed"; error: string; nextAttemptAt: string | null };

export interface TerminalMapDeps {
  authUser(authorization: string): Promise<string | null>;
  isPro(userId: string): Promise<boolean>;
  flightAccess?(userId: string, flightId: string, iata: string): Promise<boolean>;
  /** The airport's ICAO code (null when we have none), or undefined when the IATA code is unknown. */
  airport(iata: string): Promise<{ icao: string | null } | undefined>;
  loadMeta(iata: string): Promise<MapMeta | null>;
  loadGeojson(iata: string): Promise<unknown | null>;
  /** Build lease: a token, or null when another request / isolate is already building this airport. */
  tryLock(iata: string, leaseSeconds: number): Promise<string | null>;
  unlock(iata: string, token: string): Promise<void>;
  saveOk(row: {
    iata: string;
    icao: string;
    token: string;
    geojson: unknown;
    etag: string;
    bytes: number;
    counts: FeatureCounts;
    osmTimestamp: string | null;
  }): Promise<void>;
  saveEmpty(
    iata: string,
    icao: string | null,
    token: string,
    reason: string,
    osmTimestamp: string | null,
  ): Promise<void>;
  /** Records a failed fetch; returns when the next attempt is allowed. */
  saveFailure(iata: string, icao: string | null, token: string, error: string): Promise<string | null>;
  prefetchTargets(limit: number): Promise<{ iata: string; icao: string }[]>;
  fetch: FetchLike;
  overpassUrls?: readonly string[];
  now: () => Date;
  log: (msg: string, extra?: Record<string, unknown>) => void;
  /** Keeps a background promise alive after the response (EdgeRuntime.waitUntil). */
  waitUntil?: (p: Promise<unknown>) => void;
  /** Builds in flight in this isolate, so a second request here waits for the same build. */
  inflight: Map<string, Promise<BuildResult | null>>;
  foregroundMs?: number;
  buildDeadlineMs?: number;
  overpassTimeoutMs?: number;
}

export interface HandlerResult {
  status: number;
  body: unknown;
  headers?: Record<string, string>;
}

const err = (status: number, error: string, extra: Record<string, unknown> = {}): HandlerResult => ({
  status,
  body: { error, ...extra },
});

export function parseIata(url: URL): string | null {
  const iata = (url.searchParams.get("iata") ?? "").trim().toUpperCase();
  return /^[A-Z0-9]{3}$/.test(iata) ? iata : null;
}

/** Strong ETag of the stored map: first 32 hex chars of its SHA-256 (shared with the CI prebuild script). */
export { etagOf };

function ageMs(iso: string | null, now: Date): number {
  return iso ? now.getTime() - Date.parse(iso) : Infinity;
}

export function isFresh(meta: MapMeta | null, now: Date): boolean {
  if (!meta) return false;
  if (meta.status === "ok") return ageMs(meta.fetched_at, now) < OK_TTL_MS;
  if (meta.status === "empty") return ageMs(meta.fetched_at, now) < EMPTY_TTL_MS;
  return false;
}

function backingOff(meta: MapMeta | null, now: Date): number {
  if (!meta?.next_attempt_at) return 0;
  const ms = Date.parse(meta.next_attempt_at) - now.getTime();
  return ms > 0 ? Math.ceil(ms / 1000) : 0;
}

function metaBody(meta: MapMeta | null, iata: string, icao: string | null, now: Date) {
  return {
    iata,
    icao: meta?.icao ?? icao,
    status: meta?.status ?? "unknown",
    available: meta ? meta.status === "ok" : null,
    feature_counts: meta?.feature_counts ?? null,
    empty_reason: meta?.empty_reason ?? null,
    fetched_at: meta?.fetched_at ?? null,
    stale: meta ? !isFresh(meta, now) : null,
    attribution: ATTRIBUTION,
  };
}

// ---------- building --------------------------------------------------------------------------------

/**
 * The Overpass attempts of one build, in order: the full query on each instance until one times out, then the
 * lite query (terminals + gates + baggage claim, no POIs) on the remaining instances. A timeout means the full
 * query is too heavy for the instance right now, so the next attempt asks for less; any other retryable
 * failure (network error, 403/406/429, other 5xx) tries the full query on the next instance. When the full
 * query timed out on the last instance (e.g. OVERPASS_URLS lists only one), the lite query gets one try on the
 * first instance. The caller still stops early on the build deadline and on non-retryable errors.
 * Pure, for tests: `next(previousError)` returns the next attempt or null when the plan is used up.
 */
export function attemptPlan(urls: readonly string[]) {
  let i = 0;
  let lite = false;
  let liteTried = false;
  return {
    next(previous: unknown): { url: string; lite: boolean } | null {
      if (previous instanceof OverpassError && previous.timedOut) lite = true;
      if (i < urls.length) {
        liteTried ||= lite;
        return { url: urls[i++], lite };
      }
      if (lite && !liteTried && urls.length) {
        liteTried = true;
        return { url: urls[0], lite: true };
      }
      return null;
    },
  };
}

/**
 * Fetches Overpass (see attemptPlan) while time allows, converts, and stores the result.
 * Always releases the lease (the save RPCs do; unlock on unexpected errors). Never throws.
 */
export async function buildMap(
  deps: TerminalMapDeps,
  iata: string,
  icao: string | null,
  token: string,
): Promise<BuildResult> {
  const started = Date.now();
  try {
    if (!icao || !/^[A-Z0-9]{4}$/.test(icao)) {
      await deps.saveEmpty(iata, null, token, "no_icao", null);
      return { kind: "empty" };
    }
    const deadline = started + (deps.buildDeadlineMs ?? BUILD_DEADLINE_MS);
    const perRequest = deps.overpassTimeoutMs ?? OVERPASS_TIMEOUT_MS;
    let raw: OverpassResponse | null = null;
    let lastError: unknown = null;
    let usedLite = false;
    const plan = attemptPlan(deps.overpassUrls ?? OVERPASS_URLS);
    for (let attempt = plan.next(null); attempt && !raw; attempt = plan.next(lastError)) {
      const left = deadline - Date.now();
      if (lastError && left < MIN_FALLBACK_MS) break;
      const timeoutMs = Math.max(1_000, Math.min(perRequest, left));
      // Overpass's own limit stays below ours so it answers "timed out" instead of us aborting a running query.
      const timeoutS = Math.max(10, Math.min(OVERPASS_QUERY_TIMEOUT_S, Math.floor(timeoutMs / 1000) - 5));
      try {
        raw = await postOverpass(attempt.url, buildQuery(icao, { timeoutS, lite: attempt.lite }), {
          fetchImpl: deps.fetch,
          timeoutMs,
        });
        usedLite = attempt.lite;
        if (attempt.lite) deps.log("overpass lite query used", { iata, url: attempt.url });
      } catch (e) {
        lastError = e;
        deps.log("overpass failed", {
          iata,
          url: attempt.url,
          lite: attempt.lite,
          error: e instanceof OverpassError ? e.detail : String(e),
        });
        if (e instanceof OverpassError && !e.retryable) break; // a 400 is our query's fault: same everywhere
      }
    }
    if (!raw) {
      const message = lastError instanceof Error ? lastError.message : "Overpass unreachable";
      const next = await deps.saveFailure(iata, icao, token, message);
      return { kind: "failed", error: message, nextAttemptAt: next };
    }
    const outcome = buildFromOverpass(iata, icao, raw, deps.now());
    if (usedLite && outcome.status === "ok") {
      // A lite map has no POIs. Never let it replace a full map on a refresh: record the timeout as a failed
      // refresh instead (the row keeps its map and status, and gets the normal retry back-off).
      const existing = await deps.loadMeta(iata);
      if (existing?.status === "ok" && (existing.feature_counts?.pois ?? 0) > 0) {
        const message = "full Overpass query timed out; kept the existing map (lite result has no POIs)";
        const next = await deps.saveFailure(iata, icao, token, message);
        deps.log("overpass lite result discarded", { iata, pois: existing.feature_counts.pois });
        return { kind: "failed", error: message, nextAttemptAt: next };
      }
    }
    if (outcome.status === "empty") {
      await deps.saveEmpty(iata, icao, token, outcome.reason, outcome.osmTimestamp);
      deps.log("terminal map empty", { iata, reason: outcome.reason, ms: Date.now() - started });
      return { kind: "empty" };
    }
    await deps.saveOk({
      iata,
      icao,
      token,
      geojson: outcome.fc,
      etag: await etagOf(outcome.json),
      bytes: outcome.bytes,
      counts: outcome.counts,
      osmTimestamp: outcome.osmTimestamp,
    });
    deps.log("terminal map built", { iata, bytes: outcome.bytes, ...outcome.counts, ms: Date.now() - started });
    return { kind: "ok" };
  } catch (e) {
    const message = e instanceof Error ? e.message : String(e);
    deps.log("terminal map build failed", { iata, error: message });
    try {
      const next = await deps.saveFailure(iata, icao, token, message.slice(0, 300));
      return { kind: "failed", error: message, nextAttemptAt: next };
    } catch {
      await deps.unlock(iata, token).catch(() => {});
      return { kind: "failed", error: message, nextAttemptAt: null };
    }
  }
}

/**
 * Claims the airport's build lease and builds. Registered in `inflight` synchronously, so a concurrent
 * request in this isolate joins the same build. Resolves null when another isolate (or the cron) holds the
 * lease: that one is building.
 */
export function claimAndBuild(deps: TerminalMapDeps, iata: string, icao: string | null): Promise<BuildResult | null> {
  const existing = deps.inflight.get(iata);
  if (existing) return existing;
  const p = (async () => {
    const token = await deps.tryLock(iata, LEASE_SECONDS);
    return token ? await buildMap(deps, iata, icao, token) : null;
  })().finally(() => deps.inflight.delete(iata));
  deps.inflight.set(iata, p);
  deps.waitUntil?.(p);
  return p;
}

/** Resolves with the build result, or "timeout" after `ms` (the build keeps running). */
function within<T>(p: Promise<T>, ms: number): Promise<T | "timeout"> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const t = new Promise<"timeout">((resolve) => (timer = setTimeout(() => resolve("timeout"), ms)));
  return Promise.race([p, t]).finally(() => clearTimeout(timer));
}

// ---------- responses -------------------------------------------------------------------------------

async function respondWithMap(
  deps: TerminalMapDeps,
  iata: string,
  meta: MapMeta,
  ifNoneMatch: string,
  now: Date,
  refreshing: boolean,
): Promise<HandlerResult> {
  if (meta.status === "empty") {
    return {
      status: 200,
      body: { ...metaBody(meta, iata, meta.icao, now), refreshing },
      headers: { "cache-control": "private, max-age=3600" },
    };
  }
  const etag = `"${meta.etag}"`;
  const headers = { etag, "cache-control": "private, max-age=3600" };
  const stale = !isFresh(meta, now);
  // A stale map never answers 304: clients would otherwise keep treating their copy as fresh for 30 more days.
  if (!stale && ifNoneMatch.split(",").map((s) => s.trim().replace(/^W\//, "")).includes(etag)) {
    return { status: 304, body: null, headers };
  }
  const geojson = await deps.loadGeojson(iata);
  if (!geojson) return err(500, "internal");
  return {
    status: 200,
    body: {
      iata,
      icao: meta.icao,
      status: "ok",
      attribution: ATTRIBUTION,
      license: LICENSE,
      etag: meta.etag,
      bytes: meta.bytes,
      feature_counts: meta.feature_counts,
      fetched_at: meta.fetched_at,
      osm_timestamp: meta.osm_timestamp,
      stale,
      refreshing,
      geojson,
    },
    headers,
  };
}

function building(iata: string): HandlerResult {
  return {
    status: 202,
    body: { iata, status: "building", retry_after_s: BUILDING_RETRY_S, attribution: ATTRIBUTION },
    headers: { "retry-after": String(BUILDING_RETRY_S) },
  };
}

function unavailable(iata: string, retryAfterS: number, error: string | null): HandlerResult {
  const retry = Math.max(retryAfterS, 60);
  return {
    status: 503,
    body: {
      error: "map_unavailable",
      iata,
      status: "error",
      retry_after_s: retry,
      detail: error?.slice(0, 120) ?? null,
    },
    headers: { "retry-after": String(retry) },
  };
}

// ---------- GET ---------------------------------------------------------------------------------------

export async function handleGet(
  deps: TerminalMapDeps,
  url: URL,
  authorization: string,
  ifNoneMatch = "",
): Promise<HandlerResult> {
  const userId = await deps.authUser(authorization);
  if (!userId) return err(401, "unauthorized");
  const iata = parseIata(url);
  if (!iata) return err(400, "bad_input");
  const airport = await deps.airport(iata);
  if (!airport) return err(404, "not_found");
  const metaOnly = ["1", "true"].includes(url.searchParams.get("meta") ?? "");
  let meta = await deps.loadMeta(iata);
  const now = deps.now();

  if (metaOnly) return { status: 200, body: metaBody(meta, iata, airport.icao, now) };
  if (!(await deps.isPro(userId))) {
    const flight = url.searchParams.get("flight_id");
    if (!flight || !/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(flight) ||
        !await deps.flightAccess?.(userId, flight, iata)) return err(402, "pro_required");
  }

  if (meta && isFresh(meta, now)) return respondWithMap(deps, iata, meta, ifNoneMatch, now, false);

  const wait = backingOff(meta, now);
  const hasMap = meta?.status === "ok";
  if (wait > 0) {
    // The last fetch failed recently: serve what we have, never call Overpass again yet.
    if (meta && (hasMap || meta.status === "empty")) return respondWithMap(deps, iata, meta, ifNoneMatch, now, false);
    return unavailable(iata, wait, meta?.error ?? null);
  }

  // Stale map: answer at once with it and refresh in the background.
  if (meta && hasMap) {
    // Either this request starts the refresh, or one is already running here or elsewhere.
    claimAndBuild(deps, iata, airport.icao).catch((e) =>
      deps.log("terminal map refresh failed", { iata, error: String(e) })
    );
    return respondWithMap(deps, iata, meta, ifNoneMatch, now, true);
  }

  // No usable map: build now (or join the build in this isolate), waiting at most FOREGROUND_MS.
  const result = await within(claimAndBuild(deps, iata, airport.icao), deps.foregroundMs ?? FOREGROUND_MS);
  if (result === "timeout" || result === null) return building(iata); // still running, or another isolate's
  meta = await deps.loadMeta(iata);
  const after = deps.now();
  // ok/empty just stored, or (after a failed refresh) the previous 'empty' answer
  if (meta && (meta.status === "ok" || meta.status === "empty")) {
    return respondWithMap(deps, iata, meta, ifNoneMatch, after, false);
  }
  const retry = result.kind === "failed" && result.nextAttemptAt
    ? Math.ceil((Date.parse(result.nextAttemptAt) - after.getTime()) / 1000)
    : 900;
  return unavailable(iata, retry, result.kind === "failed" ? result.error : meta?.error ?? null);
}

// ---------- POST (cron prefetch) ----------------------------------------------------------------------

export interface PrefetchStats {
  targets: number;
  built: string[];
  empty: string[];
  failed: string[];
  skipped: string[];
}

/** Warms maps one airport at a time (Overpass etiquette: no parallel queries), within the time budget. */
export async function prefetch(deps: TerminalMapDeps, budgetMs = PREFETCH_BUDGET_MS): Promise<PrefetchStats> {
  const started = Date.now();
  const targets = await deps.prefetchTargets(PREFETCH_LIMIT);
  const stats: PrefetchStats = { targets: targets.length, built: [], empty: [], failed: [], skipped: [] };
  for (const t of targets.slice(0, PREFETCH_LIMIT)) {
    const left = budgetMs - (Date.now() - started);
    if (left <= 0 || left < Math.min(PREFETCH_MIN_BUILD_MS, budgetMs)) {
      stats.skipped.push(t.iata);
      continue;
    }
    const token = await deps.tryLock(t.iata, LEASE_SECONDS);
    if (!token) {
      stats.skipped.push(t.iata);
      continue;
    }
    const buildDeadlineMs = Math.min(deps.buildDeadlineMs ?? BUILD_DEADLINE_MS, left);
    const r = await buildMap({ ...deps, buildDeadlineMs }, t.iata, t.icao, token);
    (r.kind === "ok" ? stats.built : r.kind === "empty" ? stats.empty : stats.failed).push(t.iata);
  }
  return stats;
}
