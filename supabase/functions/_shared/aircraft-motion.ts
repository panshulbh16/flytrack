import type { FlightRow, FlightSnapshot, LivePosition } from "./types.ts";

export type Point = { lat: number; lon: number };
export type Route = { dep: Point; arr: Point };
export type Motion = { routeProgress: number; positionAt: number };
const minute = 60_000;
const appleEpoch = Date.UTC(2001, 0, 1);
const freshFor = 5 * minute;
const minInterval = 10 * minute;

export function validPoint({ lat, lon }: Point) {
  return Number.isFinite(lat) && Number.isFinite(lon) && Math.abs(lat) <= 90 &&
    Math.abs(lon) <= 180 &&
    (lat !== 0 || lon !== 0);
}

// Require a real UTC timestamp. Date.parse alone accepts day rollovers, local times and numeric strings.
export function observationTime(value: unknown): number | null {
  if (
    typeof value !== "string" ||
    !/^\d{4}-\d\d-\d\d[T ](?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(Z|\+00:00)$/
      .test(value)
  ) return null;
  const time = Date.parse(value.replace(" ", "T"));
  return Number.isFinite(time) &&
      new Date(time).toISOString().slice(0, 10) === value.slice(0, 10)
    ? time
    : null;
}

// A provider status update and an aircraft observation have separate clocks.
export function acceptedFix(
  fix: LivePosition | null,
  previous: FlightRow | null,
  now: Date,
) {
  if (!fix || !validPoint(fix)) return null;
  const at = observationTime(fix.at);
  if (at === null || at > now.getTime() || now.getTime() - at > 20 * minute) {
    return null;
  }
  const last = observationTime(previous?.live_updated_at);
  const watermark = previous?.alert_state?.lastMotion?.at;
  if (at < Math.max(last ?? 0, watermark ?? 0)) return null;
  if (at === last && previous && (fix.lat !== previous.live_lat || fix.lon !== previous.live_lon)) return null;
  return fix;
}

function distance(a: Point, b: Point) {
  const rad = Math.PI / 180;
  const h = Math.sin((a.lat - b.lat) * rad / 2) ** 2 +
    Math.cos(a.lat * rad) * Math.cos(b.lat * rad) *
      Math.sin((a.lon - b.lon) * rad / 2) ** 2;
  return 2 * Math.asin(Math.sqrt(Math.min(1, h)));
}

export function eligibleFix(s: FlightSnapshot, now: Date): LivePosition | null {
  if (
    !["departed", "en_route", "approaching"].includes(s.status) || s.actArr ||
    s.arrRunwayAt || s.arrOnblockAt
  ) return null;
  const fix = acceptedFix(s.live, null, now);
  if (!fix) return null;
  const at = Date.parse(fix.at);
  const departure = Date.parse(s.actDep ?? s.estDep ?? s.schedDep ?? "");
  const arrival = Date.parse(s.estArr ?? s.schedArr ?? "");
  if (
    !(departure <= at && now.getTime() < arrival) ||
    now.getTime() - at > freshFor
  ) return null;
  return fix;
}

// Match GreatCircle.fractionAlong in FlyTrackCore. Never forward the raw point or airport records.
export function motionFor(
  fix: LivePosition,
  route: Route | null,
): Motion | null {
  if (
    !route || !validPoint(route.dep) || !validPoint(route.arr) ||
    !validPoint(fix)
  ) return null;
  const at = observationTime(fix.at);
  const direct = distance(route.dep, route.arr);
  if (at === null || direct < 1e-6) return null;
  const flown = distance(route.dep, fix);
  const total = flown + distance(fix, route.arr);
  // Discard grossly off-route fixes instead of turning them into convincing halfway progress.
  if (total > direct * 1.5 + 50 / 6371) return null;
  return { routeProgress: flown / total, positionAt: (at - appleEpoch) / 1000 };
}

export function motionTime(m: Motion) {
  return Math.round(m.positionAt * 1000) + appleEpoch;
}

export function freshMotion(m: Motion, now: Date) {
  const age = now.getTime() - motionTime(m);
  return Number.isFinite(m.routeProgress) && m.routeProgress >= 0 &&
    m.routeProgress <= 1 && age >= 0 && age <= freshFor;
}

export function shouldUpdate(previous: FlightRow, m: Motion, now: Date) {
  const last = previous.alert_state?.lastMotion;
  const at = motionTime(m);
  if (at <= (observationTime(previous.live_updated_at) ?? 0)) return false;
  return !last || (now.getTime() - last.sent >= minInterval && at > last.at &&
    m.routeProgress >= last.progress + 0.01);
}
