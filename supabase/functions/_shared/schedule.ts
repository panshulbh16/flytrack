import type { FlightSnapshot } from "./types.ts";

/**
 * Adaptive polling: how long until we ask the provider about this flight again?
 * Returns null = stop polling (flight finished / cancelled long ago).
 *
 * Cost thinking (one unique flight, all users together):
 *   far away → almost nothing; "gate window" (T-90m → off-block) and "belt window"
 *   (landing → belt known) are the hot zones where users want INSTANT alerts.
 *
 * Two tiers (docs/PRO_TIERS.md §2): a flight with at least one Pro-for-this-flight tracker (plan, family,
 * trial) or an inbound watch gets the FULL cadence (`CADENCE`). A flight tracked only by free users gets
 * the LITE plan (`LITE`): a few fixed checks (T-24h, T-3h, T-1h, then every 20 min until departure, one look
 * after the expected arrival). About 8 provider calls (16 AeroDataBox units) per flight. Gate and delay changes
 * still reach free users; minute-by-minute updates, live position and landing within minutes stay Pro.
 */
export interface ScheduleContext {
  now: Date;
  /** At least one Pro-for-this-flight tracker (plan, family or trial) or an inbound watch → full cadence; else lite. */
  hasPro: boolean;
  webhookActive: boolean; // provider will push changes; polling is only a safety net
  changedThisPoll: boolean; // something changed → re-check soon (changes come in bursts)
  errorCount: number;
  /** Row is polled only because it is the INBOUND aircraft of a Pro-tracked flight (no own trackers). */
  inboundOnly?: boolean;
  /**
   * Budget pressure (docs/LAUNCH_CORE_SPEC.md A.4): the cadence minutes are multiplied by this (default 1).
   * Applied after the band-boundary clamp; the hard stops still win; never more than 12 hours from now.
   * Error back-off and inbound-only rows are not stretched.
   */
  stretch?: number;
}

const MIN = 60_000;
const H = 60 * MIN;
/** Never poll later than this after the last known departure/arrival time. */
export const MAX_POLL_AFTER_LAST_KNOWN_H = 12;

/** FULL cadence (Pro / trial / inbound watch). Tunables in one place (minutes). */
export const CADENCE = {
  beyond72h: null as null, // no repeated polling; we schedule the first poll at T-72h
  firstPollBeforeDepH: 72,
  h72to24: 360,
  h24to6: 90,
  h6to3: 20,
  h3to90m: 5,
  gateWindow: 2, // T-90m → departed: gate changes, boarding
  airborne: 15,
  approach: 3, // last 40 min before ETA
  beltWindow: 2, // landed → belt known: belt alerts
  afterBelt: 5, // keep watching for belt changes until arrival+45m
  beltStopAfterLandMin: 45,
  cancelledRecheck: 30, // a cancellation can be withdrawn (AeroDataBox: CanceledUncertain)
  unknown: 60,
  burst: 2, // after any change
  // Inbound legs: we only need their departure/arrival ETA, not gates or belts.
  inbound: { far: 30, near: 15, nearDep: 10, airborne: 20, approach: 10 },
} as const;

/**
 * Free flights (no Pro / trial tracker): fixed checks, not a cadence. Minutes unless named otherwise.
 * Before departure: one look at each of `checkpointsBeforeDepMin` (24h, 3h, 1h before the estimated departure,
 * so a delay moves them), then every `gateWindow` minutes until the flight has departed. After departure: one look
 * `arrivalLookAfterMin` after the expected arrival, one more for the belt if it is not known yet, then stop.
 * About 8 calls per flight: 3 checkpoints + 3 gate-window looks + 1 or 2 after arrival (+ the search that added it).
 */
export const LITE = {
  checkpointsBeforeDepMin: [24 * 60, 3 * 60, 60],
  gateWindow: 20, // T-60m → departed: T-40, T-20, T-0 (gate, boarding, delay, departure)
  // Past the (estimated) departure with no departure in the data: every 30 min, at most until 3h past it.
  overdueAfterDepMin: 20,
  overdue: 30,
  overdueStopAfterDepMin: 180,
  arrivalLookAfterMin: 10, // one look 10 min after the expected arrival: landed? belt?
  beltLookAfterMin: 20, // landed and belt not known yet: one more look, then stop
  airborneStopAfterArrMin: 120, // still no landing 2h past the expected arrival: stop
  cancelledRecheck: 60, // a "reinstated" is still caught
  unknown: 360, // no times at all
} as const;

function ms(iso: string | null): number | null {
  return iso ? Date.parse(iso) : null;
}

export function nextPollAt(s: FlightSnapshot, ctx: ScheduleContext): Date | null {
  const now = ctx.now.getTime();
  const lite = !ctx.hasPro;
  const C = CADENCE; // free flights return early through litePollMinutes
  const dep = ms(s.actDep) ?? ms(s.estDep) ?? ms(s.schedDep);
  const arr = ms(s.actArr) ?? ms(s.estArr) ?? ms(s.schedArr);

  let minutes: number | null;

  // Hard stop, whatever the status/errors: 12h after the latest known dep/arr time (or the flight date).
  // Covers "departed but never landed in the data", "arrived" without a time, endless provider errors.
  const lastKnown = dep != null || arr != null
    ? Math.max(dep ?? -Infinity, arr ?? -Infinity)
    : s.date ? Date.parse(`${s.date}T00:00:00Z`) + 24 * H : NaN; // no times at all → end of the flight date
  if (Number.isFinite(lastKnown) && now > lastKnown + MAX_POLL_AFTER_LAST_KNOWN_H * H) return null;
  if ((s.status === "arrived" || s.status === "landed") && !s.actArr && arr != null && now > arr + 2 * H) return null;

  if (ctx.inboundOnly && ctx.errorCount === 0) {
    if (s.actArr || s.status === "landed" || s.status === "arrived" || s.status === "cancelled") return null; // ETA final
    const I = CADENCE.inbound;
    if (s.actDep || ["departed", "en_route", "approaching", "diverted"].includes(s.status)) {
      minutes = arr != null && now >= arr - 40 * MIN ? I.approach : I.airborne;
    } else if (dep != null && dep - now <= 90 * MIN) minutes = I.nearDep;
    else if (dep != null && dep - now <= 3 * H) minutes = I.near;
    else minutes = I.far;
    if (ctx.changedThisPoll) minutes = Math.min(minutes, CADENCE.burst);
    return new Date(now + minutes * MIN);
  }

  if (lite && ctx.errorCount === 0) {
    const m = litePollMinutes(s, now, dep, arr);
    if (m == null) return null;
    // Budget pressure stretches only the repeating looks (gate window, overdue, cancelled), never a fixed
    // checkpoint: sleeping past T-1h or the arrival look would miss the one update a free user gets.
    const repeating = [LITE.gateWindow, LITE.overdue, LITE.cancelledRecheck, LITE.unknown].includes(m as never);
    return finish(m, s, repeating ? ctx : { ...ctx, stretch: 1 }, now, arr, lastKnown);
  }

  if (ctx.errorCount > 0) {
    // exponential backoff 1,2,4,8,15 min — but never longer than the normal cadence would be
    const backoff = Math.min(2 ** (ctx.errorCount - 1), 15);
    const normal = nextPollAt(s, { ...ctx, errorCount: 0, stretch: 1 });
    const t = now + backoff * MIN;
    return normal ? new Date(Math.min(t, normal.getTime())) : new Date(t);
  }

  if (s.status === "cancelled") {
    // re-check twice within ~1h, then stop (handled by caller via sched time)
    if (dep != null && now > dep + 2 * H) return null;
    minutes = C.cancelledRecheck;
  } else if (s.actArr || s.status === "landed" || s.status === "arrived") {
    const landed = ms(s.actArr) ?? now;
    if (now > landed + C.beltStopAfterLandMin * MIN) return null; // done: belt window closed
    minutes = s.baggageBelt ? C.afterBelt : C.beltWindow;
  } else if (s.actDep || ["departed", "en_route", "approaching", "diverted"].includes(s.status)) {
    if (arr != null && now >= arr - 40 * MIN) minutes = C.approach;
    else {
      minutes = C.airborne;
      // wake up right at the approach window if it's sooner
      if (arr != null) minutes = Math.min(minutes, Math.max(1, (arr - 40 * MIN - now) / MIN));
    }
    // safety: a flight "airborne" 6h past ETA with no landing data → slow down
    if (arr != null && now > arr + 6 * H) minutes = C.unknown;
  } else if (dep == null) {
    minutes = C.unknown;
  } else {
    const until = dep - now; // ms until (estimated) departure
    const first = C.firstPollBeforeDepH * H;
    if (until > first) {
      return new Date(dep - first); // first real poll at T-72h
    } else if (until > 24 * H) minutes = C.h72to24;
    else if (until > 6 * H) minutes = C.h24to6;
    else if (until > 3 * H) minutes = C.h6to3;
    else if (until > 90 * MIN) minutes = C.h3to90m;
    else minutes = C.gateWindow; // includes "past STD but not yet departed"

    // Don't overshoot the next band boundary (e.g. sleeping 6h at T-25h would skip T-24h band).
    const boundaries = [72 * H, 24 * H, 6 * H, 3 * H, 90 * MIN].map((b) => dep - b).filter((t) => t > now);
    if (boundaries.length) {
      const nextBoundary = Math.min(...boundaries);
      minutes = Math.min(minutes, Math.max(1, (nextBoundary - now) / MIN));
    }
    // Stale schedule: 12h past departure and still nothing → stop
    if (now > dep + 12 * H) return null;
  }

  if (minutes == null) return null;
  if (ctx.changedThisPoll && !lite) minutes = Math.min(minutes, CADENCE.burst);
  return finish(minutes, s, ctx, now, arr, lastKnown);
}

/** Budget stretch and webhook slow-down, shared by the full cadence and the free plan. */
function finish(
  minutesIn: number,
  s: FlightSnapshot,
  ctx: ScheduleContext,
  now: number,
  arr: number | null,
  lastKnown: number,
): Date {
  let minutes = minutesIn;
  const stretch = ctx.stretch != null && Number.isFinite(ctx.stretch) && ctx.stretch > 1 ? ctx.stretch : 1;
  if (stretch > 1) {
    const plain = minutes;
    let stretched = Math.min(plain * stretch, MAX_POLL_AFTER_LAST_KNOWN_H * 60);
    // A stretched wait never jumps over the hard stop: the last look happens no later than it would have.
    if (Number.isFinite(lastKnown)) {
      stretched = Math.min(stretched, (lastKnown + MAX_POLL_AFTER_LAST_KNOWN_H * H - now) / MIN);
    }
    // In the air: never sleep past the expected arrival, so "landed" is not hours late under pressure.
    const airborne = !s.actArr && (s.actDep != null || ["departed", "en_route", "approaching", "diverted"].includes(s.status));
    if (airborne && arr != null && arr > now) stretched = Math.min(stretched, (arr - now) / MIN);
    minutes = Math.max(plain, stretched); // stretching never shortens a wait
  }
  if (ctx.webhookActive && !ctx.changedThisPoll) {
    // Webhooks are best-effort: keep polling, but 2x slower (hot windows max 5 min).
    minutes = minutes <= 5 ? Math.min(minutes * 2, 5) : minutes * 2;
  }
  return new Date(now + minutes * MIN);
}

/**
 * Free plan (no Pro tracker): minutes until the next fixed check, or null to stop.
 * Checkpoints follow the estimated departure, so a delay announced at T-3h moves the T-1h look with it.
 */
export function litePollMinutes(s: FlightSnapshot, now: number, dep: number | null, arr: number | null): number | null {
  const L = LITE;
  if (s.status === "cancelled") {
    if (dep != null && now > dep + 2 * H) return null;
    return L.cancelledRecheck;
  }
  if (s.actArr || s.status === "landed" || s.status === "arrived") {
    // Landed: one more look for the belt if we do not have it yet, then stop.
    if (s.baggageBelt) return null;
    const landed = ms(s.actArr) ?? arr ?? now;
    const beltLook = landed + L.beltLookAfterMin * MIN;
    return beltLook > now + MIN ? (beltLook - now) / MIN : null;
  }
  if (s.actDep || ["departed", "en_route", "approaching", "diverted"].includes(s.status)) {
    if (arr == null) return L.unknown;
    const look = arr + L.arrivalLookAfterMin * MIN;
    if (look > now + MIN) return (look - now) / MIN; // sleep until just after the expected arrival
    if (now > arr + L.airborneStopAfterArrMin * MIN) return null;
    return L.overdue; // no landing yet: every 30 min, at most 2h past the expected arrival
  }
  if (dep == null) return L.unknown;
  const until = dep - now;
  // The next checkpoint more than a minute away (so a poll made at T-24h goes on to T-3h, not T-24h again).
  const next = L.checkpointsBeforeDepMin.map((m) => dep - m * MIN).filter((t) => t > now + MIN);
  if (until > L.checkpointsBeforeDepMin[L.checkpointsBeforeDepMin.length - 1] * MIN + MIN && next.length) {
    return (Math.min(...next) - now) / MIN;
  }
  if (-until > L.overdueStopAfterDepMin * MIN) return null; // 3h past departure and never departed: stop
  if (-until > L.overdueAfterDepMin * MIN) return L.overdue;
  return L.gateWindow;
}
