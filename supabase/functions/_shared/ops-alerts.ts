// Owner alerts (docs/LAUNCH_CORE_SPEC.md A.7): budget thresholds and breaker openings are queued in
// public.ops_alerts by the database; this sends them as a generic JSON POST (for example a Telegram bot's
// sendMessage URL in the secret OPS_ALERT_WEBHOOK_URL). The URL carries a token: it is never logged.
export interface OpsAlertRow {
  id: number;
  kind: string;
  dedupe_key: string;
  payload: Record<string, unknown> | null;
  attempts?: number;
}

export interface OpsAlertsDb {
  rpc(fn: string, args?: Record<string, unknown>): PromiseLike<{ data: unknown; error: { message: string } | null }>;
}

export type OpsAlertsEnv = (key: string) => string | undefined;

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const num = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);
const str = (v: unknown): string | null => (typeof v === "string" && v !== "" ? v : null);

/** "2026-12-01" → "1 Dec". */
export function shortDay(iso: string | null): string {
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(iso ?? "");
  if (!m) return "?";
  return `${Number(m[3])} ${MONTHS[Number(m[2]) - 1] ?? "?"}`;
}

/** "2026-12-08T14:05:00+00:00" → "14:05 on 8 Dec". */
function utcTime(iso: string | null): string {
  const t = iso ? Date.parse(iso) : NaN;
  if (Number.isNaN(t)) return "?";
  const d = new Date(t).toISOString();
  return `${d.slice(11, 16)} on ${shortDay(d)}`;
}

/** The one line the owner reads. */
export function opsAlertText(kind: string, p: Record<string, unknown>): string {
  if (kind === "budget_month") {
    const used = num(p.used) ?? 0, budget = num(p.budget) ?? 0, threshold = num(p.threshold) ?? 0;
    const from = shortDay(str(p.period_start));
    if (threshold >= 100) {
      return `FlightNudge: flight-data budget used up (${used} of ${budget} units, month from ${from}). ` +
        `Free polls and searches are paused until ${shortDay(str(p.period_end))}.`;
    }
    return `FlightNudge: flight-data budget at ${threshold}% (${used} of ${budget} units, month from ${from}). ` +
      `Remaining ${num(p.remaining) ?? Math.max(budget - used, 0)}.`;
  }
  if (kind === "budget_day") {
    return `FlightNudge: today's flight-data budget is used up (${num(p.budget) ?? 0} units).`;
  }
  if (kind === "breaker_open") {
    const status = num(p.status);
    return `FlightNudge: flight-data provider is failing (${str(p.reason) ?? "errors"}, ` +
      `${status == null ? "no answer" : `HTTP ${status}`}). Calls paused until ${utcTime(str(p.open_until))} UTC.`;
  }
  return `FlightNudge: ${kind}`;
}

/** The POST body: the text plus the alert's own fields, and chat_id when OPS_ALERT_CHAT_ID is set. */
export function opsAlertBody(row: OpsAlertRow, chatId: string | undefined): Record<string, unknown> {
  const payload = row.payload && typeof row.payload === "object" ? row.payload : {};
  const body: Record<string, unknown> = { ...payload, text: opsAlertText(row.kind, payload), kind: row.kind };
  if (chatId) body.chat_id = chatId;
  return body;
}

/**
 * Sends up to five pending alerts. Returns how many were delivered. No OPS_ALERT_WEBHOOK_URL → nothing is
 * claimed (the alerts wait). A 2xx marks an alert sent; anything else stores a short error (never the URL)
 * and a later cycle retries, at most five attempts in all. Never throws.
 */
export async function sendPendingOpsAlerts(
  db: OpsAlertsDb,
  env: OpsAlertsEnv,
  fetchImpl: typeof fetch = fetch,
  log: (msg: string, extra?: Record<string, unknown>) => void = () => {},
): Promise<number> {
  const url = env("OPS_ALERT_WEBHOOK_URL")?.trim();
  if (!url || !/^https:\/\//i.test(url)) return 0;
  const chatId = env("OPS_ALERT_CHAT_ID")?.trim() || undefined;
  let rows: OpsAlertRow[];
  try {
    const { data, error } = await db.rpc("claim_ops_alerts", { p_limit: 5 });
    if (error) throw new Error("claim failed");
    rows = Array.isArray(data) ? data as OpsAlertRow[] : [];
  } catch {
    log("ops alerts: claim failed");
    return 0;
  }
  let sent = 0;
  for (const row of rows) {
    let failure: string | null = null;
    try {
      const res = await fetchImpl(url, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(opsAlertBody(row, chatId)),
        signal: AbortSignal.timeout(5_000),
      });
      await res.body?.cancel().catch(() => {});
      if (!res.ok) failure = `HTTP ${res.status}`;
    } catch (e) {
      // The error text of fetch can contain the URL (and so the bot token): keep only its kind.
      failure = e instanceof Error && e.name === "TimeoutError" ? "timeout" : "network";
    }
    try {
      await db.rpc("mark_ops_alert", { p_id: row.id, p_error: failure });
    } catch {
      // the row stays claimed; attempts caps the retries
    }
    if (failure) log("ops alert not sent", { kind: row.kind, error: failure });
    else sent++;
  }
  if (sent) log("ops alerts sent", { sent });
  return sent;
}
