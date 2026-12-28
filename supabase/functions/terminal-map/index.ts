// Terminal maps for every airport, built on demand from OpenStreetMap (docs/P4_CONTRACTS.md section 4a).
// verify_jwt = false: two callers, both checked here.
//   * the apps: GET ?iata=DEL (Pro) or GET ?iata=DEL&meta=1 (any signed-in user), Authorization: Bearer <JWT>
//   * pg_cron every 30 min (migration 36): POST with x-cron-secret = CRON_SECRET → prefetch
// Overpass: overpass-api.de, then overpass.kumi.systems, then overpass.private.coffee (User-Agent FlightNudge/1.0,
// [timeout:30] with a 35 s client timeout; after a timeout the remaining attempts use the lite query).
// Optional secret OVERPASS_URLS (comma-separated) overrides the instance list. Data © OpenStreetMap
// contributors (ODbL); every response carries the attribution.
import { serveObserved } from "../_shared/security.ts";
import { authenticateAccount } from "../_shared/authenticate-account.ts";
import { cors, log, safeEqual } from "../_shared/http.ts";
import { publishableKey } from "../_shared/supabase-keys.ts";
import { serviceClient } from "../_shared/supabase-repo.ts";
import type { FetchLike } from "../_shared/terminal-maps.ts";
import {
  type BuildResult,
  handleGet,
  type HandlerResult,
  type MapMeta,
  prefetch,
  type TerminalMapDeps,
} from "./handler.ts";

declare const EdgeRuntime: { waitUntil(p: Promise<unknown>): void } | undefined;

const baseHeaders = {
  ...cors,
  "access-control-allow-headers": `${cors["access-control-allow-headers"]}, if-none-match, x-cron-secret`,
  "access-control-allow-methods": "GET, POST, OPTIONS",
  "access-control-expose-headers": "etag, retry-after",
};

// Module scope: builds in flight in this isolate.
const inflight = new Map<string, Promise<BuildResult | null>>();

const META_COLUMNS =
  "iata, icao, status, etag, bytes, feature_counts, osm_timestamp, empty_reason, fetched_at, next_attempt_at, attempts, error";

function overpassUrls(): string[] | undefined {
  const raw = Deno.env.get("OVERPASS_URLS");
  const list = raw?.split(",").map((s) => s.trim()).filter((s) => /^https:\/\/[^\s]+$/.test(s));
  return list?.length ? list : undefined;
}

function buildDeps(): TerminalMapDeps {
  const url = Deno.env.get("SUPABASE_URL")!;
  const key = publishableKey()!;
  const db = serviceClient();
  const rpc = async <T>(name: string, args: Record<string, unknown>): Promise<T> => {
    const { data, error } = await db.rpc(name, args);
    if (error) throw new Error(`${name}: ${error.message}`);
    return data as T;
  };
  return {
    async authUser(authorization) {
      const jwt = authorization.replace(/^Bearer\s+/i, "");
      if (!jwt) return null;
      return (await authenticateAccount(jwt, url, key))?.id ?? null;
    },
    isPro: async (userId) => (await rpc<boolean>("is_pro", { p_user: userId })) === true,
    flightAccess: async (userId, flightId, iata) =>
      (await rpc<boolean>("can_read_flight_map", {
        p_user: userId, p_flight: flightId, p_iata: iata,
      })) === true,
    async airport(iata) {
      const { data, error } = await db.from("airports").select("icao").eq("iata", iata).maybeSingle();
      if (error) throw new Error(`airports: ${error.message}`);
      if (!data) return undefined;
      const icao = (data as { icao: string | null }).icao?.trim() ?? null;
      return { icao: icao || null };
    },
    async loadMeta(iata) {
      const { data, error } = await db.from("terminal_maps").select(META_COLUMNS).eq("iata", iata).maybeSingle();
      if (error) throw new Error(`terminal_maps: ${error.message}`);
      if (!data) return null;
      const m = data as unknown as MapMeta;
      return { ...m, icao: m.icao?.trim() || null };
    },
    async loadGeojson(iata) {
      const { data, error } = await db.from("terminal_maps").select("geojson").eq("iata", iata).maybeSingle();
      if (error) throw new Error(`terminal_maps: ${error.message}`);
      return (data as { geojson: unknown } | null)?.geojson ?? null;
    },
    tryLock: (iata, leaseSeconds) =>
      rpc<string | null>("terminal_map_try_lock", { p_iata: iata, p_lease_seconds: leaseSeconds }),
    async unlock(iata, token) {
      await rpc("terminal_map_unlock", { p_iata: iata, p_token: token });
    },
    async saveOk(r) {
      await rpc("terminal_map_save_ok", {
        p_iata: r.iata,
        p_icao: r.icao,
        p_token: r.token,
        p_geojson: r.geojson,
        p_etag: r.etag,
        p_bytes: r.bytes,
        p_feature_counts: r.counts,
        p_osm_timestamp: r.osmTimestamp,
      });
    },
    async saveEmpty(iata, icao, token, reason, osmTimestamp) {
      await rpc("terminal_map_save_empty", {
        p_iata: iata,
        p_icao: icao,
        p_token: token,
        p_reason: reason,
        p_osm_timestamp: osmTimestamp,
      });
    },
    saveFailure: (iata, icao, token, error) =>
      rpc<string | null>("terminal_map_save_failure", { p_iata: iata, p_icao: icao, p_token: token, p_error: error }),
    prefetchTargets: async (
      limit,
    ) => ((await rpc<{ iata: string; icao: string }[] | null>("terminal_map_prefetch_targets", { p_limit: limit })) ??
      []),
    fetch: fetch as unknown as FetchLike,
    overpassUrls: overpassUrls(),
    now: () => new Date(),
    log,
    waitUntil: typeof EdgeRuntime !== "undefined" ? (p) => EdgeRuntime!.waitUntil(p) : undefined,
    inflight,
  };
}

function respond(r: HandlerResult): Response {
  const headers: Record<string, string> = { ...baseHeaders, ...(r.headers ?? {}) };
  if (r.status === 304) return new Response(null, { status: 304, headers });
  headers["content-type"] = "application/json";
  return new Response(JSON.stringify(r.body), { status: r.status, headers });
}

serveObserved("terminal-map", async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: baseHeaders });
  if (!Deno.env.get("SUPABASE_URL") || !publishableKey()) {
    return respond({ status: 503, body: { error: "not_configured" } });
  }
  try {
    if (req.method === "POST") {
      const secret = Deno.env.get("CRON_SECRET");
      if (!secret || !safeEqual(req.headers.get("x-cron-secret") ?? "", secret)) {
        return respond({ status: 401, body: { error: "unauthorized" } });
      }
      const stats = await prefetch(buildDeps());
      log("terminal map prefetch", { ...stats });
      return respond({ status: 200, body: { ok: true, ...stats } });
    }
    if (req.method !== "GET") return respond({ status: 405, body: { error: "method" } });
    const result = await handleGet(
      buildDeps(),
      new URL(req.url),
      req.headers.get("authorization") ?? "",
      req.headers.get("if-none-match") ?? "",
    );
    return respond(result);
  } catch {
    log("terminal-map failed");
    return respond({ status: 500, body: { error: "internal" } });
  }
});
