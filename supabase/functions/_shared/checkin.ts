// Web check-in reminders (docs/P1_CONTRACTS.md section 3). Pure logic, no I/O.
// The window itself lives in Postgres (trigger flights_checkin_window); MemoryRepo mirrors it with
// checkinWindow() below so tests and the simulator behave like the database.
import type { FlightEvent, FlightRow } from "./types.ts";

const MIN = 60_000;
/** One row of public.checkin_rules. */
export interface CheckinRule {
  carrier_iata: string;
  opens_hours_before: number;
  closes_minutes_before: number;
  closes_minutes_before_intl: number;
  checkin_url: string | null;
  verified: boolean;
  notes?: string | null;
}

/** Same values as the seed in 20261126000010_share_checkin.sql. */
export const SEED_RULES: CheckinRule[] = [
  { carrier_iata: "AA", opens_hours_before: 24, closes_minutes_before: 45, closes_minutes_before_intl: 90, checkin_url: "https://www.aa.com/pubcontent/en_US/travel-info/check-in-and-arrival.html", verified: true },
  { carrier_iata: "EK", opens_hours_before: 48, closes_minutes_before: 90, closes_minutes_before_intl: 90, checkin_url: "https://www.emirates.com/us/english/manage-booking/online-check-in/", verified: true },
  { carrier_iata: "SQ", opens_hours_before: 48, closes_minutes_before: 90, closes_minutes_before_intl: 90, checkin_url: "https://www.singaporeair.com/checkInSecuredUser.form", verified: true },
  { carrier_iata: "6E", opens_hours_before: 48, closes_minutes_before: 60, closes_minutes_before_intl: 75, checkin_url: "https://www.goindigo.in/web-check-in.html", verified: true },
  { carrier_iata: "AI", opens_hours_before: 48, closes_minutes_before: 60, closes_minutes_before_intl: 75, checkin_url: "https://www.airindia.com/in/en/manage/web-checkin.html", verified: false },
  { carrier_iata: "IX", opens_hours_before: 48, closes_minutes_before: 60, closes_minutes_before_intl: 75, checkin_url: "https://www.airindiaexpress.com/checkin-home", verified: false },
  { carrier_iata: "QP", opens_hours_before: 48, closes_minutes_before: 60, closes_minutes_before_intl: 75, checkin_url: "https://www.akasaair.com/check-in", verified: false },
  { carrier_iata: "SG", opens_hours_before: 48, closes_minutes_before: 60, closes_minutes_before_intl: 75, checkin_url: "https://www.spicejet.com/check-in", verified: false },
];

/**
 * The window counted from the estimated departure when known, else the timetable. International
 * (countries differ, or one is unknown) uses the international close. Mirrors flights_set_checkin().
 */
export function checkinWindow(
  rule: CheckinRule | null | undefined,
  row: Pick<FlightRow, "est_dep" | "sched_dep">,
  international: boolean,
): { opensAt: string; closesAt: string } | null {
  const base = Date.parse(row.est_dep ?? row.sched_dep ?? "");
  if (!rule || Number.isNaN(base)) return null;
  const closeMin = international ? rule.closes_minutes_before_intl : rule.closes_minutes_before;
  return {
    opensAt: new Date(base - Math.max(rule.opens_hours_before, 0) * 60 * MIN).toISOString(),
    closesAt: new Date(base - Math.max(closeMin, 0) * MIN).toISOString(),
  };
}

const GONE = new Set(["cancelled", "diverted", "boarding", "gate_closed", "departed", "en_route", "approaching", "landed", "arrived"]);

/** Live Activity and push use the same half-open window, including after a retime. */
export function isCheckinOpen(r: FlightRow, now: Date): boolean {
  if (r.act_dep || GONE.has(r.status)) return false;
  const t = now.getTime();
  // Missing or invalid windows are never evidence that the airline has opened check-in.
  return Date.parse(r.checkin_opens_at ?? "") <= t && t < Date.parse(r.checkin_closes_at ?? "");
}

/** Same predicate as public.due_checkin_flights(). */
export function isCheckinDue(r: FlightRow, now: Date): boolean {
  return r.tracker_count > 0 && !r.checkin_open_notified && !r.checkin_closing_notified && isCheckinOpen(r, now);
}

/** Only an absolute https link ever reaches a phone. */
export function safeCheckinUrl(url: unknown): string | null {
  if (typeof url !== "string") return null;
  const s = url.trim();
  if (!s || /\s/.test(s)) return null;
  try {
    const u = new URL(s);
    return u.protocol === "https:" && u.hostname ? s : null;
  } catch {
    return null;
  }
}

export interface CheckinDecision {
  event: FlightEvent;
  /** Flags to store once the event row exists. */
  patch: Pick<FlightRow, "checkin_open_notified">;
}

/** A new tracker inside the window can still receive an opening reminder. Never send a second one. */
export function decideCheckin(r: FlightRow, checkinUrl: string | null, now: Date): CheckinDecision | null {
  if (!isCheckinDue(r, now)) return null;
  const url = safeCheckinUrl(checkinUrl);
  const event: FlightEvent = {
    type: "CHECKIN_OPEN",
    severity: "info",
    proOnly: false,
    oldValue: null,
    newValue: r.checkin_closes_at ?? null,
    payload: {
      flight: `${r.carrier_iata} ${r.flight_number}`,
      dep: r.dep_iata,
      arr: r.arr_iata,
      checkin_url: url,
      opens_at: r.checkin_opens_at ?? null,
      closes_at: r.checkin_closes_at ?? null,
      estDep: r.est_dep ?? r.sched_dep,
      terminal: r.dep_terminal,
    },
    dedupeKey: `${r.id}:checkin_open`,
  };
  return {
    event,
    patch: { checkin_open_notified: true },
  };
}
