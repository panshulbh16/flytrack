import { createClient, type SupabaseClient } from "npm:@supabase/supabase-js@2";
import type { FlightEvent, FlightRow, Recipient, TrackedField } from "./types.ts";
import type { LiveActivityTarget, ProviderCallLog, PushLogRow, Repo, SettledAlertRecipient } from "./repo.ts";
import { secretKey } from "./supabase-keys.ts";
import type { CheckinRule } from "./checkin.ts";
import type { LegHistoryRow } from "./history.ts";
import type { FogCandidate } from "./health.ts";
import type { AircraftRow } from "./aircraft.ts";
import type { ConnectionCandidate, ConnectionRisk } from "./connections.ts";

/** Service-role client (bypasses RLS). Only ever used inside Edge Functions. */
export function serviceClient(): SupabaseClient {
  const url = Deno.env.get("SUPABASE_URL");
  const key = secretKey();
  if (!url || !key) throw new Error("SUPABASE_URL / Supabase secret key not set");
  return createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
}

function must<T>(res: { data: T | null; error: { message: string } | null }, what: string): T {
  if (res.error) throw new Error(`${what}: ${res.error.message}`);
  return res.data as T;
}

export class SupabaseRepo implements Repo {
  private tzCache = new Map<string, string | null>();
  private ruleCache = new Map<string, { rule: CheckinRule | null; at: number }>();
  constructor(private readonly db: SupabaseClient) {}

  async claimDueFlights(limit: number, leaseSeconds: number): Promise<FlightRow[]> {
    return must(await this.db.rpc("claim_due_flights", { p_limit: limit, p_lease_seconds: leaseSeconds }), "claim") ?? [];
  }

  async getFlight(id: string) {
    return must(await this.db.from("flights").select("*").eq("id", id).maybeSingle(), "getFlight") as FlightRow | null;
  }

  async getFlightByKey(c: string, n: string, d: string, dep: string) {
    return must(
      await this.db.from("flights").select("*").eq("carrier_iata", c).eq("flight_number", n).eq("flight_date", d)
        .eq("dep_iata", dep).maybeSingle(),
      "getFlightByKey",
    ) as FlightRow | null;
  }

  async getFlightsByNumberDate(c: string, n: string, d: string) {
    return must(
      await this.db.from("flights").select("*").eq("carrier_iata", c).eq("flight_number", n).eq("flight_date", d),
      "getFlightsByNumberDate",
    ) as FlightRow[];
  }

  async insertFlight(row: Partial<FlightRow>): Promise<FlightRow> {
    // ON CONFLICT DO NOTHING, then read back — two concurrent searches can't create duplicates.
    const ins = await this.db.from("flights").upsert(row, {
      onConflict: "carrier_iata,flight_number,flight_date,dep_iata",
      ignoreDuplicates: true,
    }).select("*");
    if (ins.error) throw new Error(`insertFlight: ${ins.error.message}`);
    if (ins.data?.length) return ins.data[0] as FlightRow;
    const existing = await this.getFlightByKey(row.carrier_iata!, row.flight_number!, row.flight_date!, row.dep_iata!);
    if (!existing) throw new Error("insertFlight: conflict but row not found");
    return existing;
  }

  async updateFlight(id: string, patch: Partial<FlightRow>): Promise<FlightRow> {
    return must(await this.db.from("flights").update(patch).eq("id", id).select("*").single(), "updateFlight") as FlightRow;
  }

  async insertHistory(flightId: string, source: string, changed: TrackedField[], snapshot: unknown) {
    const { raw: _raw, ...snap } = (snapshot ?? {}) as Record<string, unknown>; // don't store provider raw twice
    must(
      await this.db.from("flight_status_history").insert({ flight_id: flightId, source, changed_fields: changed, snapshot: snap }),
      "insertHistory",
    );
  }

  async insertEventIfNew(flightId: string, e: FlightEvent): Promise<string | null> {
    const res = await this.db.from("flight_events").upsert({
      flight_id: flightId, type: e.type, severity: e.severity, pro_only: e.proOnly,
      old_value: e.oldValue, new_value: e.newValue, payload: e.payload, dedupe_key: e.dedupeKey,
    }, { onConflict: "dedupe_key", ignoreDuplicates: true }).select("id");
    if (res.error) throw new Error(`insertEvent: ${res.error.message}`);
    return res.data?.[0]?.id != null ? String(res.data[0].id) : null;
  }

  async markEventsPushed(ids: string[]) {
    if (!ids.length) return;
    must(await this.db.from("flight_events").update({ pushed_at: new Date().toISOString() }).in("id", ids), "markPushed");
  }

  async getUnpushedEvents(minAgeMin: number, maxAgeMin: number, limit: number) {
    const now = Date.now();
    const rows = must(
      await this.db.from("flight_events").select("*").is("pushed_at", null)
        .lte("created_at", new Date(now - minAgeMin * 60_000).toISOString())
        .gte("created_at", new Date(now - maxAgeMin * 60_000).toISOString())
        .order("created_at").limit(limit),
      "unpushed",
    ) as Record<string, unknown>[];
    return rows.map((r) => ({
      id: String(r.id), flightId: String(r.flight_id), type: r.type, severity: r.severity, proOnly: r.pro_only,
      oldValue: r.old_value, newValue: r.new_value, payload: r.payload, dedupeKey: r.dedupe_key,
    })) as (FlightEvent & { id: string; flightId: string })[];
  }

  async getRecipients(flightId: string): Promise<Recipient[]> {
    // Production keeps the legacy RPC tracker-only. Migration 64 installs the grant-aware
    // implementation under its original name. Never downgrade on an empty result or auth error.
    const args = { p_flight_id: flightId };
    const checked = await this.db.rpc("get_flight_recipients_checked", args);
    return must(checked.error?.code === "PGRST202" ? await this.db.rpc("get_flight_recipients", args) : checked,
      "recipients") ?? [];
  }

  async canSendFriendAlert(grantId: string, deviceId: string, token: string, eventId: string): Promise<boolean> {
    return must(await this.db.rpc("can_send_friend_alert", {
      p_grant_id: grantId, p_device_id: deviceId, p_token: token, p_event_id: eventId,
    }), "canSendFriendAlert") === true;
  }

  async getDependentsOfInbound(inboundId: string) {
    return must(await this.db.from("flights").select("*").eq("inbound_flight_id", inboundId), "dependents") as FlightRow[];
  }

  async getSettledAlertRecipients(eventIds: string[]): Promise<SettledAlertRecipient[]> {
    const settled = new Map<string, SettledAlertRecipient>();
    // Bound URL/filter size as well as response size. Do not infer EOF from a short response:
    // a project's PostgREST row cap can be lower than our requested page size.
    for (let offset = 0; offset < eventIds.length; offset += 50) {
      const batch = eventIds.slice(offset, offset + 50);
      let after: number | string | null = null;
      while (true) {
        let query = this.db.from("push_log").select("id,event_id,device_id,user_id")
          .in("event_id", batch).eq("kind", "alert")
          .or("status.in.(sent,invalid_token,dry_run),and(status.eq.failed,retryable.eq.false)")
          .order("id", { ascending: true }).limit(500);
        if (after !== null) query = query.gt("id", after);
        const rows = must(await query, "settledAlertRecipients") ?? [];
        if (!rows.length) break;
        for (const row of rows) {
          if (!row.device_id || !row.user_id) continue;
          const recipient = { eventId: String(row.event_id), deviceId: row.device_id, userId: row.user_id };
          settled.set(JSON.stringify([recipient.eventId, recipient.deviceId, recipient.userId]), recipient);
        }
        const last = rows[rows.length - 1].id;
        if ((typeof last !== "number" && typeof last !== "string") || last === after) {
          throw new Error("settledAlertRecipients: non-advancing page");
        }
        after = last;
      }
    }
    return [...settled.values()];
  }

  async logPushes(rows: PushLogRow[]) {
    if (!rows.length) return;
    must(
      await this.db.from("push_log").insert(rows.map((r) => ({
        event_id: r.eventId, device_id: r.deviceId, user_id: r.userId, kind: r.kind,
        status: r.result.dryRun ? "dry_run" : r.result.ok ? "sent" : r.result.invalidToken ? "invalid_token" : "failed",
        fcm_message_id: r.result.messageId ?? null, error: r.result.error ?? null,
        retryable: !(r.result.ok || r.result.dryRun || r.result.invalidToken || r.result.retryable === false),
      }))),
      "logPushes",
    );
  }

  async deleteDeviceByToken(token: string) {
    must(await this.db.from("devices").delete().eq("fcm_token", token), "deleteDevice");
  }

  async activityRoute(dep: string, arr: string) {
    const airports = must(await this.db.from("airports").select("iata,lat,lon").in("iata", [dep, arr]), "route");
    const from = airports?.find(a => a.iata === dep);
    const to = airports?.find(a => a.iata === arr);
    return from && to ? { dep: from, arr: to } : null;
  }

  async getLiveActivities(flightId: string): Promise<LiveActivityTarget[]> {
    const rows = must(
      await this.db.from("live_activities").select("id, user_id, device_id, activity_token, devices(fcm_token)")
        .eq("flight_id", flightId),
      "liveActivities",
    ) as unknown as { id: string; user_id: string; device_id: string; activity_token: string; devices: { fcm_token: string } }[];
    // devices is many-to-one, so PostgREST embeds one object (the untyped client guesses an array).
    return rows.map(({ devices, ...r }) => ({ ...r, fcm_token: devices.fcm_token }));
  }

  async deleteLiveActivities(ids: string[]) {
    if (!ids.length) return;
    must(await this.db.from("live_activities").delete().in("id", ids), "deleteLiveActivities");
  }

  async airportTz(iata: string) {
    if (this.tzCache.has(iata)) return this.tzCache.get(iata)!;
    const r = must(await this.db.from("airports").select("tz").eq("iata", iata).maybeSingle(), "tz") as { tz: string } | null;
    this.tzCache.set(iata, r?.tz ?? null);
    return r?.tz ?? null;
  }

  async logProviderCall(c: ProviderCallLog) {
    const { error } = await this.db.from("provider_calls").insert({
      provider: c.provider, endpoint: c.endpoint, status_code: c.status, units: c.units,
      duration_ms: c.durationMs, flight_id: c.flightId ?? null, user_id: c.userId ?? null,
      budget_class: c.budgetClass ?? null, reserved_units: c.reservedUnits ?? null,
    });
    if (error) console.error("logProviderCall failed"); // never fail a poll because of metering
  }

  async countUserProviderCalls(userId: string, sinceIso: string) {
    const res = await this.db.from("provider_calls").select("id", { count: "exact", head: true })
      .eq("user_id", userId).gte("created_at", sinceIso);
    if (res.error) throw new Error(`countCalls: ${res.error.message}`);
    return res.count ?? 0;
  }

  async getDueCheckins(limit: number): Promise<FlightRow[]> {
    return must(await this.db.rpc("due_checkin_flights", { p_limit: limit }), "dueCheckins") ?? [];
  }

  /** Rules change rarely; a warm isolate re-reads them every 10 minutes. */
  async getCheckinRule(carrier: string): Promise<CheckinRule | null> {
    const hit = this.ruleCache.get(carrier);
    if (hit && Date.now() - hit.at < 10 * 60_000) return hit.rule;
    const rule = must(
      await this.db.from("checkin_rules")
        .select("carrier_iata, opens_hours_before, closes_minutes_before, closes_minutes_before_intl, checkin_url, verified, notes")
        .eq("carrier_iata", carrier).maybeSingle(),
      "checkinRule",
    ) as CheckinRule | null;
    this.ruleCache.set(carrier, { rule, at: Date.now() });
    return rule;
  }

  async upsertLegHistory(row: LegHistoryRow) {
    must(await this.db.from("flight_leg_history").upsert(row, { onConflict: "flight_id" }), "upsertLegHistory");
  }

  async getSharedFlight(token: string): Promise<Record<string, unknown> | null> {
    return must(await this.db.rpc("get_shared_flight", { p_token: token }).abortSignal(AbortSignal.timeout(8_000)), "sharedFlight") as Record<string, unknown> | null;
  }

  async getFogCandidates(limit: number): Promise<FogCandidate[]> {
    return must(await this.db.rpc("fog_alert_candidates", { p_limit: limit }), "fogCandidates") ?? [];
  }

  async getAircraftFetchedAt(reg: string): Promise<string | null> {
    const r = must(
      await this.db.from("aircraft").select("fetched_at").eq("reg", reg).maybeSingle(),
      "aircraft",
    ) as { fetched_at: string } | null;
    return r?.fetched_at ?? null;
  }

  async upsertAircraft(row: AircraftRow) {
    must(await this.db.from("aircraft").upsert(row, { onConflict: "reg" }), "upsertAircraft");
  }

  async getConnectionCandidates(limit: number): Promise<ConnectionCandidate[]> {
    return must(await this.db.rpc("connection_alert_candidates", { p_limit: limit }), "connectionCandidates") ?? [];
  }

  async saveConnectionState(inFlightId: string, outFlightId: string, risk: ConnectionRisk, gen: number) {
    must(
      await this.db.rpc("save_connection_state", { p_in: inFlightId, p_out: outFlightId, p_risk: risk, p_gen: gen }),
      "saveConnectionState",
    );
  }
}
