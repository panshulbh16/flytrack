import type { BudgetDecision, ProviderCallContext } from "../budget-policy.ts";
import type { FlightKey, FlightSnapshot, FlightStatus } from "../types.ts";
import {
  type AircraftInfo,
  type FlightDataProvider,
  ProviderError,
  type ProviderCallInfo,
  type WebhookSubscription,
} from "./provider.ts";

/**
 * AeroDataBox adapter (RapidAPI or API.Market).
 *
 * Env / secrets (never hardcode):
 *   ADB_API_KEY        required
 *   ADB_BASE_URL       default https://aerodatabox.p.rapidapi.com  (API.Market: its gateway URL)
 *   ADB_KEY_HEADER     default X-RapidAPI-Key                       (API.Market: check their dashboard)
 *   ADB_HOST_HEADER    default aerodatabox.p.rapidapi.com (sent as X-RapidAPI-Host; set "" to omit)
 *   ADB_WEBHOOKS       "true" to enable Flight Alert webhooks (credit-billed, best-effort delivery)
 *   ADB_REMAINING_HEADER  default x-ratelimit-requests-remaining (the plan's remaining quota, when sent)
 *   ADB_LIMIT_HEADER      default x-ratelimit-requests-limit
 *
 * Budget (docs/LAUNCH_CORE_SPEC.md A.3): `beforeCall` runs before EVERY fetch, also before each 12-hour window
 * and each retry. When it throws (ProviderBudgetError) nothing is sent.
 *
 * Verified from the OpenAPI spec mirror (Nov 2026): GET /flights/{searchBy}/{param}/{dateLocal}
 * with searchBy = number | reg | callsign | icao24 | id; movement fields scheduledTime / revisedTime /
 * predictedTime / runwayTime ({utc, local}); there is NO actualTime; status "Canceled" (one L);
 * webhook body = { flights[], subscription, balance }.
 * FlightByNumber confirmed for alerts. Measure unit costs separately.
 */

type AdbTime = { utc?: string; local?: string } | undefined;
interface AdbMovement {
  airport?: { iata?: string; icao?: string; name?: string; timeZone?: string };
  scheduledTime?: AdbTime;
  revisedTime?: AdbTime;
  predictedTime?: AdbTime;
  runwayTime?: AdbTime;
  terminal?: string;
  gate?: string;
  checkInDesk?: string;
  baggageBelt?: string;
  quality?: string[];
}
export interface AdbFlight {
  number?: string;
  callSign?: string;
  status?: string;
  codeshareStatus?: string;
  isCargo?: boolean;
  lastUpdatedUtc?: string;
  departure?: AdbMovement;
  arrival?: AdbMovement;
  aircraft?: { reg?: string; modeS?: string; model?: string };
  airline?: { name?: string; iata?: string; icao?: string };
  location?: {
    lat?: number; lon?: number; reportedAtUtc?: string;
    altitude?: { feet?: number }; pressureAltitude?: { feet?: number };
    groundSpeed?: { kt?: number }; trueTrack?: { deg?: number };
  };
}

/** "2026-11-25 13:20Z" / "2026-11-25T13:20:00Z" → "2026-11-25T13:20:00Z" */
export function adbUtc(t: AdbTime): string | null {
  const v = t?.utc;
  if (!v) return null;
  const ms = Date.parse(v.trim().replace(" ", "T"));
  return Number.isNaN(ms) ? null : new Date(ms).toISOString().replace(".000Z", "Z");
}

// The Flight Alert API can send numeric enum codes instead of the names returned by REST.
// Source: https://doc.aerodatabox.com/docs/openapi-rapidapi-v1.json (FlightStatus, CodeshareStatus).
const WEBHOOK_STATUS: Record<string, string> = {
  0: "Unknown", 1: "Expected", 2: "EnRoute", 3: "CheckIn", 4: "Boarding", 5: "GateClosed",
  6: "Departed", 7: "Delayed", 8: "Approaching", 9: "Arrived", 10: "Canceled",
  11: "Diverted", 12: "CanceledUncertain",
};
const WEBHOOK_CODESHARE: Record<string, string> = { 0: "Unknown", 1: "IsOperator", 2: "IsCodeshared" };

function webhookEnum(value: unknown, codes: Record<string, string>): string | undefined {
  if (typeof value !== "number" && typeof value !== "string") return undefined;
  const key = String(value);
  return Object.hasOwn(codes, key) ? codes[key] : key;
}

const STATUS: Record<string, FlightStatus> = {
  Unknown: "unknown", Expected: "scheduled", Delayed: "scheduled", CheckIn: "check_in",
  Boarding: "boarding", GateClosed: "gate_closed", Departed: "departed", EnRoute: "en_route",
  Approaching: "approaching", Arrived: "arrived", Canceled: "cancelled", Diverted: "diverted",
  // "CanceledUncertain": we do NOT push "cancelled" on a guess — correctness over speed.
  CanceledUncertain: "unknown",
};

const DEPARTED_STATES = new Set(["Departed", "EnRoute", "Approaching", "Arrived", "Diverted"]);
const blank = (s?: string) => (s && s.trim() ? s.trim() : null);

export function mapAdbFlight(f: AdbFlight): FlightSnapshot | null {
  const dep = f.departure ?? {};
  const arr = f.arrival ?? {};
  const depIata = dep.airport?.iata;
  const arrIata = arr.airport?.iata;
  const schedDep = adbUtc(dep.scheduledTime);
  const localDate = dep.scheduledTime?.local?.slice(0, 10);
  if (!depIata || !arrIata || !localDate) return null;

  const rawNo = (f.number ?? "").replace(/\s+/g, "");
  const carrier = (f.airline?.iata ?? rawNo.slice(0, 2)).toUpperCase();
  const numberPart = rawNo.toUpperCase().startsWith(carrier) ? rawNo.slice(carrier.length) : rawNo.slice(2);
  const m = /^0*(\d{1,4})([A-Z]?)$/.exec(numberPart.toUpperCase());
  if (!m) return null;

  const status: FlightStatus = f.status && Object.hasOwn(STATUS, f.status) ? STATUS[f.status] : "unknown";
  const departed = DEPARTED_STATES.has(f.status ?? "");
  const depRevised = adbUtc(dep.revisedTime);
  const depRunway = adbUtc(dep.runwayTime);
  const arrRevised = adbUtc(arr.revisedTime);
  const arrRunway = adbUtc(arr.runwayTime);
  const arrived = f.status === "Arrived";

  // Actual departure: runway (takeoff) if present, else revised time once status says departed.
  const actDep = depRunway ?? (departed ? depRevised : null);
  const actArr = arrRunway ?? (arrived ? arrRevised : null);

  let finalStatus = status;
  if (arrRunway && status !== "arrived" && status !== "diverted") finalStatus = "landed";

  const loc = f.location;
  return {
    carrier, number: `${Number(m[1])}${m[2]}`, date: localDate, depIata, arrIata,
    carrierIcao: f.airline?.icao ?? null, airlineName: f.airline?.name ?? null,
    status: finalStatus,
    schedDep,
    estDep: departed ? null : depRevised, // airline-revised only; predictedTime is ADB's ML guess
    actDep,
    depTerminal: blank(dep.terminal), depGate: blank(dep.gate), depCheckin: blank(dep.checkInDesk),
    schedArr: adbUtc(arr.scheduledTime),
    estArr: actArr ? null : (arrRevised ?? adbUtc(arr.predictedTime)),
    actArr,
    arrTerminal: blank(arr.terminal), arrGate: blank(arr.gate), baggageBelt: blank(arr.baggageBelt),
    aircraftModel: blank(f.aircraft?.model), aircraftReg: blank(f.aircraft?.reg),
    // Block times (P3 A2): ADB has no explicit off/on-block fields. Once a flight has departed its revised
    // departure time is the off-block time; once Arrived its revised arrival time is the on-block time.
    depOffblockAt: departed ? depRevised : null,
    depRunwayAt: depRunway,
    arrRunwayAt: arrRunway,
    arrOnblockAt: arrived ? arrRevised : null,
    delayReason: null, // AeroDataBox doesn't provide reasons; we derive (inbound late) ourselves
    live: loc?.lat != null && loc?.lon != null
      ? {
        lat: loc.lat, lon: loc.lon,
        altFt: loc.altitude?.feet ?? loc.pressureAltitude?.feet ?? null,
        headingDeg: loc.trueTrack?.deg ?? null,
        speedKts: loc.groundSpeed?.kt ?? null,
        at: adbUtc({ utc: loc.reportedAtUtc }) ?? new Date().toISOString(),
      }
      : null,
    providerRef: f.callSign ?? null,
    providerUpdatedAt: adbUtc({ utc: f.lastUpdatedUtc }),
    raw: f,
  };
}

/** Prefer the operating carrier's record; drop codeshare duplicates of the same leg. */
export function dedupeCodeshares(flights: AdbFlight[]): AdbFlight[] {
  const operators = flights.filter((f) => f.codeshareStatus !== "IsCodeshared");
  return operators.length ? operators : flights;
}

/** GET /aircrafts/reg/{reg} body (fields we use; UNVERIFIED beyond the OpenAPI mirror). */
export interface AdbAircraft {
  reg?: string;
  model?: string;
  modelCode?: string;
  icaoCode?: string;
  typeName?: string;
  firstFlightDate?: string;
  deliveryDate?: string;
  rolloutDate?: string;
  registrationDate?: string;
  ageYears?: number;
  numSeats?: number;
  airlineName?: string;
  airline?: { iata?: string; icao?: string; name?: string };
}

const isoDay = (v?: string) => (v && /^\d{4}-\d{2}-\d{2}/.test(v) ? v.slice(0, 10) : null);

/** Years between a "YYYY-MM-DD" day and now, one decimal. */
export function ageYearsSince(day: string | null, now: Date): number | null {
  const t = day ? Date.parse(`${day}T00:00:00Z`) : NaN;
  if (Number.isNaN(t) || t > now.getTime()) return null;
  return Math.round(((now.getTime() - t) / (365.25 * 86400_000)) * 10) / 10;
}

export function mapAdbAircraft(a: AdbAircraft, reg: string, now: Date = new Date()): AircraftInfo {
  const first = isoDay(a.firstFlightDate);
  const delivery = isoDay(a.deliveryDate) ?? isoDay(a.registrationDate);
  const age = typeof a.ageYears === "number" && Number.isFinite(a.ageYears)
    ? Math.round(a.ageYears * 10) / 10
    : ageYearsSince(first ?? delivery ?? isoDay(a.rolloutDate), now);
  return {
    reg: (blank(a.reg) ?? reg).toUpperCase(),
    model: blank(a.typeName) ?? blank(a.model),
    icaoType: blank(a.icaoCode)?.toUpperCase() ?? null,
    firstFlightDate: first,
    deliveryDate: delivery,
    ageYears: age,
    airlineIata: blank(a.airline?.iata)?.toUpperCase() ?? null,
    seatConfig: typeof a.numSeats === "number" && a.numSeats > 0 ? `${a.numSeats} seats` : null,
  };
}

const LOCAL_RE = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})$/;

/** Naive local "YYYY-MM-DDTHH:mm" ↔ minutes since epoch (as if UTC; only differences matter). */
function localMinutes(v: string): number | null {
  const m = LOCAL_RE.exec(v);
  if (!m) return null;
  return Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5]) / 60_000;
}
function localString(min: number): string {
  return new Date(min * 60_000).toISOString().slice(0, 16);
}

/**
 * Splits [from, to] (airport-local, inclusive) into windows of at most 12 h, the largest range the
 * FIDS endpoint accepts. Throws on a malformed or reversed range.
 */
/** Wait before retrying an airport-departures window that was answered 429 (per-second rate limit). */
export const ADB_RATE_LIMIT_RETRY_MS = 1_100;

/** setTimeout as a promise that rejects as soon as `signal` aborts. */
export function abortableSleep(ms: number, signal?: AbortSignal): Promise<void> {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) return reject(signal.reason ?? new Error("aborted"));
    const t = setTimeout(() => {
      signal?.removeEventListener("abort", onAbort);
      resolve();
    }, ms);
    const onAbort = () => {
      clearTimeout(t);
      reject(signal!.reason ?? new Error("aborted"));
    };
    signal?.addEventListener("abort", onAbort, { once: true });
  });
}

export function departureWindows(fromLocal: string, toLocal: string): [string, string][] {
  const a = localMinutes(fromLocal), b = localMinutes(toLocal);
  if (a == null || b == null || b < a) throw new ProviderError("bad local time range", null, false);
  const out: [string, string][] = [];
  for (let s = a; s <= b; s += 12 * 60) out.push([localString(s), localString(Math.min(b, s + 12 * 60 - 1))]);
  return out;
}

/** One FIDS departure (withLeg=true) → a snapshot; the departure airport may be implied by the query. */
export function mapAdbDeparture(f: AdbFlight, iata: string): FlightSnapshot | null {
  const dep = { ...(f.departure ?? {}) };
  if (!dep.airport?.iata) dep.airport = { ...(dep.airport ?? {}), iata };
  return mapAdbFlight({ ...f, departure: dep });
}

export class AeroDataBoxProvider implements FlightDataProvider {
  readonly name = "aerodatabox";
  readonly supportsWebhooks: boolean;
  onCall?: (info: ProviderCallInfo) => void;
  beforeCall?: (info: { endpoint: string; ctx: ProviderCallContext | null }) => Promise<BudgetDecision | void>;
  /** Set on a scoped view; null on the provider itself. */
  ctx: ProviderCallContext | null = null;
  lastDecision: BudgetDecision | null = null;

  constructor(
    private readonly cfg: {
      apiKey: string;
      baseUrl: string;
      keyHeader: string;
      hostHeader: string | null;
      webhooks: boolean;
      remainingHeader?: string;
      limitHeader?: string;
    },
    private readonly fetchImpl: typeof fetch = fetch,
    private readonly sleep: (ms: number, signal?: AbortSignal) => Promise<void> = abortableSleep,
  ) {
    this.supportsWebhooks = cfg.webhooks;
  }

  static fromEnv(): AeroDataBoxProvider {
    const apiKey = Deno.env.get("ADB_API_KEY");
    if (!apiKey) throw new Error("ADB_API_KEY secret is not set");
    const host = Deno.env.get("ADB_HOST_HEADER");
    return new AeroDataBoxProvider({
      apiKey,
      baseUrl: (Deno.env.get("ADB_BASE_URL") ?? "https://aerodatabox.p.rapidapi.com").replace(/\/$/, ""),
      keyHeader: Deno.env.get("ADB_KEY_HEADER") ?? "X-RapidAPI-Key",
      hostHeader: host === "" ? null : host ?? "aerodatabox.p.rapidapi.com",
      webhooks: Deno.env.get("ADB_WEBHOOKS") === "true",
      remainingHeader: Deno.env.get("ADB_REMAINING_HEADER") || undefined,
      limitHeader: Deno.env.get("ADB_LIMIT_HEADER") || undefined,
    });
  }

  /**
   * The same provider (same key, same hooks), whose requests carry `ctx`. The view shares everything with
   * this object through the prototype chain; only `ctx` and `lastDecision` are its own.
   */
  scoped(ctx: ProviderCallContext): AeroDataBoxProvider {
    const view = Object.create(this) as AeroDataBoxProvider;
    view.ctx = ctx;
    view.lastDecision = null;
    return view;
  }

  /** An integer response header ("x-ratelimit-requests-remaining: 412"), or null. */
  private headerInt(res: Response, name: string): number | null {
    const v = res.headers.get(name)?.trim() ?? "";
    return /^\d{1,9}$/.test(v) ? Number(v) : null;
  }

  private async request(endpoint: string, path: string, init: RequestInit = {}): Promise<unknown | null> {
    const headers: Record<string, string> = { [this.cfg.keyHeader]: this.cfg.apiKey, accept: "application/json" };
    if (this.cfg.hostHeader) headers["X-RapidAPI-Host"] = this.cfg.hostHeader;
    if (init.body) headers["content-type"] = "application/json";
    // The budget gate: once per HTTP request, before it. A refusal throws and nothing is sent.
    const ctx = this.ctx;
    const decision = await this.beforeCall?.({ endpoint, ctx });
    if (decision) this.lastDecision = decision;
    const reservedUnits = decision?.units ?? 0;
    const t0 = Date.now();
    let res: Response;
    try {
      const timeout = AbortSignal.timeout(12_000);
      const signal = init.signal ? AbortSignal.any([timeout, init.signal]) : timeout;
      res = await this.fetchImpl(`${this.cfg.baseUrl}${path}`, { ...init, headers, signal });
    } catch (e) {
      this.onCall?.({ endpoint, status: null, units: 0, durationMs: Date.now() - t0, ctx, reservedUnits });
      throw new ProviderError(`network: ${String(e)}`, null, true);
    }
    this.onCall?.({
      endpoint, status: res.status, units: res.ok ? 1 : 0, durationMs: Date.now() - t0, ctx, reservedUnits,
      remaining: this.headerInt(res, this.cfg.remainingHeader ?? "x-ratelimit-requests-remaining"),
      limit: this.headerInt(res, this.cfg.limitHeader ?? "x-ratelimit-requests-limit"),
    });
    if (res.status === 204 || res.status === 404) return null; // no such flight
    if (res.status === 429) throw new ProviderError("rate limited / quota", 429, true);
    if (res.status === 401 || res.status === 403) {
      // Keep the gateway's own reason (e.g. RapidAPI "You are not subscribed to this API."); it never echoes the key.
      const why = (await res.text().catch(() => "")).replace(/\s+/g, " ").slice(0, 160);
      throw new ProviderError(`auth failed (${res.status}) — check ADB_API_KEY${why ? `: ${why}` : ""}`, res.status, false);
    }
    if (!res.ok) throw new ProviderError(`HTTP ${res.status}: ${(await res.text()).slice(0, 200)}`, res.status, res.status >= 500);
    const text = await res.text();
    return text ? JSON.parse(text) : null;
  }

  private toSnapshots(body: unknown): FlightSnapshot[] {
    const arr = Array.isArray(body) ? body as AdbFlight[] : [];
    return dedupeCodeshares(arr).filter((f) => !f.isCargo).map(mapAdbFlight).filter((s): s is FlightSnapshot => !!s);
  }

  async getFlight(key: FlightKey): Promise<FlightSnapshot[]> {
    const q = "withAircraftImage=false&withLocation=true&dateLocalRole=Departure";
    const body = await this.request(
      "flight_by_number",
      `/flights/number/${encodeURIComponent(key.carrier + key.number)}/${key.date}?${q}`,
    );
    const snaps = this.toSnapshots(body);
    return key.depIata ? snaps.filter((s) => s.depIata === key.depIata) : snaps;
  }

  async getFlightsByRegistration(reg: string, date: string): Promise<FlightSnapshot[]> {
    const body = await this.request(
      "flight_by_registration",
      `/flights/reg/${encodeURIComponent(reg)}/${date}?withAircraftImage=false&withLocation=true&dateLocalRole=Both`,
    );
    return this.toSnapshots(body);
  }

  async getAirportDepartures(
    iata: string,
    fromLocal: string,
    toLocal: string,
    opts: { signal?: AbortSignal } = {},
  ): Promise<FlightSnapshot[]> {
    opts?.signal?.throwIfAborted();
    const code = iata.trim().toUpperCase();
    if (!/^[A-Z0-9]{3}$/.test(code)) throw new ProviderError("bad airport code", null, false);
    const q = "withLeg=true&direction=Departure&withCancelled=true&withCodeshared=false&withCargo=false" +
      "&withPrivate=false&withLocation=false";
    // The 12-hour windows are fetched in parallel: a whole day costs the same units but half the wall time
    // (search-route must answer inside the gateway's limit).
    // Two requests in the same second can trip a per-second rate limit on the smaller plans: a window answered
    // 429 is retried once, a little later (a 429 is not billed). A second 429 (e.g. the monthly quota is used
    // up) fails the search as before.
    const fetchWindow = async (from: string, to: string) => {
      const path = `/flights/airports/iata/${code}/${from}/${to}?${q}`;
      const init = opts.signal ? { signal: opts.signal } : {};
      try {
        return await this.request("airport_departures", path, init) as { departures?: AdbFlight[] } | null;
      } catch (e) {
        if (!(e instanceof ProviderError) || e.status !== 429 || opts.signal?.aborted) throw e;
        await this.sleep(ADB_RATE_LIMIT_RETRY_MS, opts.signal);
        // The retry reserves again through beforeCall; once the 429 has opened the breaker it is refused.
        return await this.request("airport_departures", path, init) as { departures?: AdbFlight[] } | null;
      }
    };
    const bodies = await Promise.all(departureWindows(fromLocal, toLocal).map(([from, to]) => fetchWindow(from, to)));
    const out = new Map<string, FlightSnapshot>();
    for (const body of bodies) {
      const flights = dedupeCodeshares(body?.departures ?? []).filter((f) => !f.isCargo);
      for (const f of flights) {
        const s = mapAdbDeparture(f, code);
        if (!s || s.depIata !== code) continue;
        out.set(`${s.carrier}${s.number}:${s.date}:${s.depIata}`, s);
      }
    }
    return [...out.values()].sort((a, b) => Date.parse(a.schedDep ?? "") - Date.parse(b.schedDep ?? ""));
  }

  async getAircraft(reg: string): Promise<AircraftInfo | null> {
    const r = reg.trim().toUpperCase();
    if (!/^[A-Z0-9-]{2,10}$/.test(r)) return null;
    const body = await this.request("aircraft_by_registration", `/aircrafts/reg/${encodeURIComponent(r)}`) as
      | AdbAircraft
      | null;
    return body && typeof body === "object" ? mapAdbAircraft(body, r) : null;
  }

  async subscribe(key: FlightKey, callbackUrl: string): Promise<WebhookSubscription> {
    const body = await this.request(
      "webhook_subscribe",
      `/subscriptions/webhook/FlightByNumber/${encodeURIComponent(key.carrier + key.number)}`,
      { method: "POST", body: JSON.stringify({ url: callbackUrl }) },
    ) as { id?: string; expiresOnUtc?: string } | null;
    if (!body?.id) throw new ProviderError("subscribe returned no id", null, false);
    return { id: body.id, expiresAt: body.expiresOnUtc ? adbUtc({ utc: body.expiresOnUtc }) : null };
  }

  async unsubscribe(id: string): Promise<void> {
    await this.request("webhook_unsubscribe", `/subscriptions/webhook/${encodeURIComponent(id)}`, { method: "DELETE" });
  }

  parseWebhook(body: unknown): FlightSnapshot[] {
    const flights = (body as { flights?: AdbFlight[] })?.flights;
    if (!Array.isArray(flights)) return [];
    return this.toSnapshots(flights.map((f) => ({
      ...f,
      status: webhookEnum(f?.status, WEBHOOK_STATUS),
      codeshareStatus: webhookEnum(f?.codeshareStatus, WEBHOOK_CODESHARE),
    })));
  }
}
