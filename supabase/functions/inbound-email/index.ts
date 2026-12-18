// Receiving-MX email import. verify_jwt=false: the Cloudflare worker authenticates exact body bytes
// with a dedicated INBOUND_EMAIL_WORKER_SIGNING_SECRET and includes sender-domain attestation.
// Legacy INBOUND_EMAIL_SECRET authenticates only a legacy HTTP adapter; it never grants the
// receiving worker's original-sender authority. Missing/weak/reused worker keys fail closed.
// Rule parsers run before optional model extraction. Terminal outcomes ACK; transient failures
// return503 with bounded/idempotent recovery. Bodies/addresses are never persisted or logged.
import { buildDeps } from "../_shared/deps.ts";
import {
  type EmailImportRow,
  handleInboundEmail,
  type InboundUser,
  sendImportPush,
  type TrackResult,
} from "../_shared/email.ts";
import { SearchError, searchFlight } from "../_shared/engine.ts";
import { pusherFromEnv } from "../_shared/fcm.ts";
import { log } from "../_shared/http.ts";
import { DAILY_LIMIT, parseTicket } from "../_shared/parse-ticket.ts";
import { serviceClient } from "../_shared/supabase-repo.ts";
import { supabaseEmailAdmission } from "../_shared/supabase-email-admission.ts";
import { withSearchQuota } from "../search-flight/view.ts";

/** Searches an import may start per user and day (shared with search-flight's quota). */
const SEARCH_LIMIT = 30;

function db() {
  return serviceClient();
}

async function usedToday(userId: string): Promise<number> {
  const day = new Date().toISOString().slice(0, 10);
  const res = await db().from("ticket_parse_usage").select("uses").eq("user_id", userId).eq("day", day).maybeSingle();
  if (res.error) throw new Error(res.error.message);
  return (res.data as { uses?: number } | null)?.uses ?? 0;
}

async function reserve(userId: string): Promise<boolean> {
  const { data, error } = await db().rpc("reserve_ticket_parse", { p_user: userId, p_limit: DAILY_LIMIT });
  if (error) throw new Error(error.message);
  return data === true;
}

Deno.serve((req) =>
  handleInboundEmail(req, {
    secret: Deno.env.get("INBOUND_EMAIL_SECRET") || undefined,
    workerSigningSecret: Deno.env.get("INBOUND_EMAIL_WORKER_SIGNING_SECRET") || undefined,
    admission: supabaseEmailAdmission(db()),

    async findUser(token) {
      const { data, error } = await db().rpc("inbound_email_user", { p_token: token });
      if (error) throw new Error(`inbound_email_user: ${error.message}`);
      const row = (data as { user_id: string; is_pro: boolean; alert_language: string | null }[] | null)?.[0];
      return row ? { userId: row.user_id, isPro: row.is_pro === true, alertLanguage: row.alert_language } : null;
    },

    parse: (userId, text) =>
      parseTicket(
        { fetch, apiKey: Deno.env.get("ANTHROPIC_API_KEY") || undefined, usedToday, reserve, log },
        userId,
        text,
      ),

    async search(userId, flight, date) {
      const deps = buildDeps({ userId, budgetClass: "search" });
      deps.repo = withSearchQuota(deps.repo, async () => {
        const { data, error } = await db().rpc("reserve_search_quota", { p_user: userId, p_limit: SEARCH_LIMIT });
        if (error) throw new Error(`reserve_search_quota: ${error.message}`);
        return data === true;
      }, SEARCH_LIMIT);
      try {
        const rows = await searchFlight(deps, userId, { flight, date }, {
          perUserPerDay: SEARCH_LIMIT,
          freshForMinutes: 10,
        });
        return {
          ok: true,
          legs: rows.map((r) => ({ id: r.id, dep_iata: r.dep_iata, arr_iata: r.arr_iata, sched_dep: r.sched_dep })),
        };
      } catch (e) {
        if (e instanceof SearchError) return { ok: false, error: e.code };
        throw e;
      } finally {
        await deps.settle?.().catch(() => {});
      }
    },

    async track(userId, flightId, pnr) {
      const { data, error } = await db().rpc("import_track_flight", { p_user: userId, p_flight: flightId, p_pnr: pnr });
      if (error) throw new Error(`import_track_flight: ${error.message}`);
      return data as TrackResult;
    },

    async record(row: EmailImportRow) {
      const { error } = await db().from("email_imports").insert({
        user_id: row.userId,
        from_domain: row.fromDomain,
        subject_hash: row.subjectHash,
        status: row.status,
        flights_added: row.flightsAdded,
        error: row.error,
        message_hash: row.messageHash ?? null,
        parser: row.parser ?? null,
        source: row.source ?? "other",
      });
      if (error) throw new Error(error.message);
    },

    async seenMessage(userId, messageHash, sinceIso) {
      const res = await db().from("email_imports").select("id", { count: "exact", head: true })
        .eq("user_id", userId).eq("message_hash", messageHash).gte("received_at", sinceIso)
        // An import that ended in an error (provider budget, internal) may be forwarded again (C.5.3).
        .neq("status", "error");
      if (res.error) throw new Error(res.error.message);
      return (res.count ?? 0) > 0;
    },

    async countToday(userId) {
      const { data, error } = await db().rpc("forwarding_recent_count", { p_user: userId });
      if (error) throw new Error(error.message);
      return typeof data === "number" ? data : 0;
    },

    async storeConfirmation(userId, c) {
      const { error } = await db().rpc("store_forwarding_confirmation", {
        p_user: userId,
        p_link: c.link,
        p_code: c.code,
        p_account: c.account,
      });
      if (error) throw new Error(error.message);
    },

    async notify(user: InboundUser, count, firstFlightId) {
      try {
        const client = db();
        const res = await client.from("devices").select("id, fcm_token").eq("user_id", user.userId).eq(
          "notifications_enabled",
          true,
        );
        if (res.error) throw new Error(res.error.message);
        const pusher = pusherFromEnv();
        const sent = await sendImportPush(res.data ?? [], user, count, firstFlightId, (m) => pusher.send(m));
        if (!sent.length) return;
        await client.from("push_log").insert(sent.map((s) => ({
          event_id: null,
          device_id: s.deviceId,
          user_id: user.userId,
          kind: "import",
          status: s.result.dryRun
            ? "dry_run"
            : s.result.ok
            ? "sent"
            : s.result.invalidToken
            ? "invalid_token"
            : "failed",
          fcm_message_id: s.result.messageId ?? null,
          error: s.result.error ?? null,
        })));
        const stale = sent.filter((s) => s.result.invalidToken).map((s) => s.token);
        if (stale.length) await client.from("devices").delete().in("fcm_token", stale);
      } catch (e) {
        log("inbound-email push failed", { userId: user.userId, error: e instanceof Error ? e.message : "error" });
      }
    },

    log,
  })
);
