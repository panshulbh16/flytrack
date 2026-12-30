import { serveObserved } from "../_shared/security.ts";
import type { AccountPrincipal } from "../_shared/access-token.ts";
// POST { "dep": "DEL", "arr"?: "BOM", "date": "2026-11-28", "airline"?: "6E", "limit"?: 200, "offset"?: 0 }
// (Authorization: Bearer <user JWT>). docs/P3_CONTRACTS.md B5: that day's departures from `dep`, filtered by
// arrival airport and airline, 200 per page unless `limit` says fewer.
// Response { flights: [<search-flight row shape>], total, next_offset }, so the apps reuse the add-flight result
// list. The airport-day is cached for 6 h in route_search_cache; a provider fetch costs 2 units of the same
// daily search quota as search-flight (reserve_search_units). Results are never ingested here: the page is
// written with one bulk insert of inert rows (see _shared/route-search.ts), and the flight is first polled
// when someone tracks it.
import { authenticateAccount } from "../_shared/authenticate-account.ts";
import { SearchError } from "../_shared/engine.ts";
import { buildDeps } from "../_shared/deps.ts";
import { NOT_CONFIGURED_MESSAGE } from "../_shared/providers/index.ts";
import { budgetResponse, cors, json, log } from "../_shared/http.ts";
import { type RouteCacheEntry, type RouteSearchStore, searchRoute } from "../_shared/route-search.ts";
import { saveLegsBulk } from "./save-legs.ts";
import { publishableKey } from "../_shared/supabase-keys.ts";
import { serviceClient } from "../_shared/supabase-repo.ts";
import type { FlightSnapshot } from "../_shared/types.ts";
import { searchResponse } from "../search-flight/respond.ts";

const STATUS: Record<SearchError["code"], number> = {
  bad_input: 400,
  rate_limited: 429,
  not_found: 404,
  provider_error: 502,
  provider_budget: 503,
};

serveObserved("search-route", async (req) => {
  const startedAt = Date.now();
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method" }, 405);

  const auth = req.headers.get("authorization") ?? "";
  const url = Deno.env.get("SUPABASE_URL");
  const key = publishableKey();
  if (!url || !key) return json({ error: "not_configured" }, 503);
  const token = /^Bearer\s+(\S+)$/i.exec(auth)?.[1];
  if (!token) return json({ error: "unauthorized" }, 401);
  let user: AccountPrincipal | null;
  try {
    user = await authenticateAccount(token, url, key);
  } catch {
    return json({ error: "auth_unavailable" }, 503);
  }
  if (!user) return json({ error: "unauthorized" }, 401);

  let body: {
    dep?: string;
    arr?: string | null;
    date?: string;
    airline?: string | null;
    limit?: number | null;
    offset?: number | null;
  };
  try {
    body = await req.json();
  } catch {
    return json({ error: "bad_input", message: "JSON body required" }, 400);
  }

  let settle: (() => Promise<void>) | undefined;
  try {
    const db = serviceClient();
    const limit = 30; // SQL clamps Free to 5, including guests. Pro guests keep all 30 units.
    const store: RouteSearchStore = {
      async getCache(dep, date): Promise<RouteCacheEntry | null> {
        const { data, error: e } = await db.from("route_search_cache").select("payload, fetched_at")
          .eq("dep", dep).eq("date", date).maybeSingle();
        if (e) throw new Error(`route_search_cache read: ${e.message}`);
        if (!data) return null;
        const r = data as { payload: FlightSnapshot[]; fetched_at: string };
        return { payload: Array.isArray(r.payload) ? r.payload : [], fetchedAt: r.fetched_at };
      },
      async putCache(dep, date, payload, fetchedAt) {
        const { error: e } = await db.from("route_search_cache")
          .upsert({ dep, date, payload, fetched_at: fetchedAt }, { onConflict: "dep,date" });
        if (e) throw new Error(`route_search_cache write: ${e.message}`);
        // rows for past dates are dead weight; trim now and then (cheap, indexed)
        if (Math.random() < 0.05) await db.rpc("trim_route_search_cache");
      },
      async reserveUnits(cost) {
        const { data, error: e } = await db.rpc("reserve_search_units", {
          p_user: user.id,
          p_limit: limit,
          p_cost: cost,
        });
        if (e) throw new Error(`reserve_search_units: ${e.message}`);
        return data === true;
      },
      saveLegs: (rows) => saveLegsBulk(db, rows),
    };

    const deps = buildDeps({ userId: user.id, budgetClass: "route_search" });
    settle = deps.settle;
    if (deps.provider.name === "unconfigured") {
      // Hosted project without real flight data: never show the mock's invented flights.
      return json({ error: "not_configured", message: NOT_CONFIGURED_MESSAGE }, 503);
    }
    const page = await searchRoute(deps, store, {
      dep: body.dep ?? "",
      arr: body.arr ?? null,
      date: body.date ?? "",
      airline: body.airline ?? null,
      limit: body.limit ?? null,
      offset: body.offset ?? null,
    }, { startedAt, userId: user.id });
    const res = await searchResponse(db, user.id, page.rows);
    return json({ ...res, total: page.total, next_offset: page.nextOffset });
  } catch (e) {
    if (e instanceof SearchError) {
      if (e.code === "provider_budget") return budgetResponse(e.message, e.retryAfterS);
      return json({ error: e.code, message: e.message }, STATUS[e.code]);
    }
    log("route search failed");
    return json({ error: "internal" }, 500);
  } finally {
    await settle?.().catch(() => {}); // the breaker reports and the cost-log rows of this request
  }
});
