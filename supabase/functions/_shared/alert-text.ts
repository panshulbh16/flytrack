// Push alert texts. English only since 2026-12-01 (Hindi and Hinglish were removed). docs/P2_CONTRACTS.md section 4.
//
// Rules for every template:
//  * Flight numbers, IATA codes, gates, belts, minutes and times stay in Latin letters and digits.
//  * Times are airport-local ("18:50"). An unknown time is LEFT OUT of the sentence: an alert never shows a
//    placeholder such as "--:--", and never "undefined" or "null".
//  * The templates are a Record over EventType, so the compiler rejects a missing event type.
//  * Functions still take a language argument (old rows and old callers may pass "hi" or "hinglish"); it is
//    ignored and the text is always English.
import type { AlertLanguage, EventType, FlightEvent } from "./types.ts";

export interface Rendered {
  title: string;
  body: string;
}

/** Time zones used to print times: the departure airport's and the (current) arrival airport's. */
export interface Tz {
  dep: string | null;
  arr: string | null;
}

/** Every value → English, including "hi" / "hinglish" from rows written before alerts became English only. */
export function alertLanguage(_v?: unknown): AlertLanguage {
  return "en";
}

/** "18:50" in the given zone (Latin digits), or null when the time is unknown or not a date. */
export function localTime(iso: unknown, tz: string | null): string | null {
  if (typeof iso !== "string" || !iso || Number.isNaN(Date.parse(iso))) return null;
  try {
    return new Intl.DateTimeFormat("en-IN", {
      hour: "2-digit",
      minute: "2-digit",
      hour12: false,
      timeZone: tz ?? "Asia/Kolkata",
    }).format(new Date(iso));
  } catch {
    // a bad zone name must not lose the alert
    return new Intl.DateTimeFormat("en-IN", {
      hour: "2-digit",
      minute: "2-digit",
      hour12: false,
      timeZone: "Asia/Kolkata",
    }).format(new Date(iso));
  }
}

/** City names for the airports the fog alerts cover (the metros of section 1). Others print the IATA code. */
const CITY: Record<string, string> = {
  DEL: "Delhi",
  BOM: "Mumbai",
  BLR: "Bengaluru",
  HYD: "Hyderabad",
  MAA: "Chennai",
  CCU: "Kolkata",
  COK: "Kochi",
  AMD: "Ahmedabad",
  PNQ: "Pune",
  GOI: "Goa",
  GOX: "Goa",
  LKO: "Lucknow",
  ATQ: "Amritsar",
  JAI: "Jaipur",
  VNS: "Varanasi",
  PAT: "Patna",
  IXC: "Chandigarh",
  SXR: "Srinagar",
  GAU: "Guwahati",
  DXB: "Dubai",
};

/** Everything a template needs, already made safe: missing values are null, never "undefined". */
interface Ctx {
  f: string; // "6E 2341"
  route: string; // "DEL→BOM" (or just the flight's dep or arr when one is missing)
  dep: string | null;
  arr: string | null;
  oldV: string | null;
  newV: string | null;
  p: Record<string, unknown>;
  depTime: (key: string) => string | null; // a payload time at the departure airport
  arrTime: (key: string) => string | null; // a payload time at the arrival airport
  str: (key: string) => string | null; // a non-empty payload string or number, as text
  num: (key: string) => number | null;
}

function text(v: unknown): string | null {
  if (typeof v === "number" && Number.isFinite(v)) return String(v);
  if (typeof v === "string" && v.trim() && v !== "undefined" && v !== "null") return v.trim();
  return null;
}

function context(e: FlightEvent, tz: Tz): Ctx {
  const p = (e.payload ?? {}) as Record<string, unknown>;
  const dep = text(p.dep), arr = text(p.arr);
  return {
    f: text(p.flight) ?? "",
    route: dep && arr ? `${dep}→${arr}` : dep ?? arr ?? "",
    dep,
    arr,
    oldV: text(e.oldValue),
    newV: text(e.newValue),
    p,
    depTime: (k) => localTime(p[k], tz.dep),
    arrTime: (k) => localTime(p[k], tz.arr),
    str: (k) => text(p[k]),
    num: (k) => {
      const n = typeof p[k] === "number"
        ? p[k] as number
        : typeof p[k] === "string" && p[k] !== ""
        ? Number(p[k])
        : NaN;
      return Number.isFinite(n) ? n : null;
    },
  };
}

/** Joins sentence parts, dropping the empty ones. */
const join = (...parts: (string | null | false | undefined)[]) => parts.filter(Boolean).join(" ");

/** 300 → "300 m", 1200 → "1.2 km". */
function visibility(m: number | null): string | null {
  if (m == null || m < 0) return null;
  if (m >= 9999) return "10 km+";
  return m < 1000 ? `${Math.round(m)} m` : `${(m / 1000).toFixed(1).replace(/\.0$/, "")} km`;
}

/** The language argument is ignored (English only); it stays so older callers keep compiling. */
export function city(iata: string | null, _lang: AlertLanguage | string | null, fallback: string | null): string {
  const c = iata ? CITY[iata.toUpperCase()] : undefined;
  return c ?? fallback ?? iata ?? "";
}

function inbound(c: Ctx): { flight: string | null; from: string | null } {
  const ib = (c.p.inbound ?? {}) as Record<string, unknown>;
  return { flight: text(ib.flight), from: text(ib.from) };
}

/** "Airbus A320neo VT-ISR", "VT-ISR" or null (AIRCRAFT_SWAP). */
function plane(c: Ctx, side: "old" | "new"): string | null {
  const reg = c.str(`${side}_reg`) ?? (side === "old" ? c.oldV : c.newV), model = c.str(`${side}_model`);
  return join(model, reg) || null;
}

/** Minutes the connection is short of the minimum connection time (positive), or null. */
function shortBy(c: Ctx): number | null {
  const b = c.num("buffer_min");
  return b != null && b < 0 ? Math.abs(Math.round(b)) : null;
}

type Templates = Record<EventType, (c: Ctx) => Rendered>;

// ---------------------------------------------------------------- English
const EN: Templates = {
  GATE_CHANGE: (c) => {
    const t = c.str("terminal"), d = c.depTime("estDep");
    return {
      title: `Gate change: ${c.f} → Gate ${c.newV ?? ""}${t ? ` (T${t})` : ""}`,
      body: join(c.oldV && `Was gate ${c.oldV}.`, `${c.route}${d ? `, departs ${d}` : ""}.`),
    };
  },
  GATE_ASSIGNED: (c) => {
    const t = c.str("terminal"), d = c.depTime("estDep");
    return {
      title: `${c.f}: Gate ${c.newV ?? ""}`,
      body: t && d ? `Terminal ${t}, departs ${d}.` : t ? `Terminal ${t}.` : d ? `Departs ${d}.` : `${c.route}.`,
    };
  },
  TERMINAL_CHANGE: (c) => ({
    title: `Terminal change: ${c.f} now T${c.newV ?? ""}`,
    body: join(c.oldV && `Was T${c.oldV}${c.str("airport") ? ` at ${c.str("airport")}` : ""}.`, "Leave extra time."),
  }),
  DELAY: (c) => {
    const est = c.depTime("estDep"), was = c.depTime("schedDep"), r = c.str("reason");
    return {
      title: `Delayed ${c.num("delayMin") ?? c.newV ?? ""} min: ${c.f}`,
      body: join(
        est ? `${c.route} now departs ${est}${was ? ` (was ${was})` : ""}.` : `${c.route} is delayed.`,
        r && `Reason: ${r}`,
      ),
    };
  },
  SCHEDULE_CHANGE: (c) => {
    const nw = c.depTime("newDep"), old = c.depTime("oldDep"), shift = Math.abs(c.num("shiftMin") ?? 0);
    const dir = c.p.direction === "earlier" ? "earlier" : "later";
    return {
      title: nw ? `Rescheduled: ${c.f} now ${nw}` : `Rescheduled: ${c.f}`,
      body: `The airline moved ${c.route} ${shift} min ${dir}${old ? ` (was ${old})` : ""}.`,
    };
  },
  DELAY_REDUCED: (c) => {
    const m = c.num("delayMin") ?? 0, d = c.depTime("estDep");
    return {
      title: m < 5 ? `${c.f} back on time` : `${c.f}: delay reduced to ${m} min`,
      body: d ? `${c.route} now departs ${d}.` : `${c.route}.`,
    };
  },
  BOARDING: (c) => {
    const g = c.str("gate"), t = c.str("terminal");
    return { title: `Boarding now: ${c.f}`, body: g ? `Gate ${g}${t ? `, T${t}` : ""}.` : c.route };
  },
  DEPARTED: (c) => {
    const off = c.depTime("actDep"), eta = c.arrTime("estArr");
    return {
      title: `${c.f} has departed`,
      body: join(off && `Took off ${off}.`, eta ? `Expected at ${c.arr ?? ""} ${eta}.` : `Heading to ${c.arr ?? ""}.`),
    };
  },
  LANDED: (c) => {
    const on = c.arrTime("actArr"), belt = c.str("belt");
    return {
      title: `${c.f} landed at ${c.arr ?? ""}`,
      body: join(on && `Landed ${on}.`, belt && `Baggage belt ${belt}.`) || `Welcome to ${c.arr ?? ""}.`,
    };
  },
  BELT_ASSIGNED: (c) => {
    const t = c.str("arrTerminal");
    return { title: `Baggage belt ${c.newV ?? ""}: ${c.f}`, body: `${t ? `Terminal ${t}, ` : ""}${c.arr ?? ""}.` };
  },
  BELT_CHANGE: (c) => ({
    title: `Belt change: ${c.f} → Belt ${c.newV ?? ""}`,
    body: c.oldV ? `Was belt ${c.oldV}.` : "Check the screens at baggage claim.",
  }),
  CANCELLED: (c) => ({
    title: `Cancelled: ${c.f}`,
    body: `${c.route} has been cancelled. Check with the airline for rebooking/refund.`,
  }),
  REINSTATED: (c) => {
    const d = c.depTime("estDep");
    return { title: `${c.f} is back on`, body: join("The cancellation was withdrawn.", d && `Departs ${d}.`) };
  },
  DIVERTED: (c) => {
    // tz.arr is the row's CURRENT arrival airport (= diversion airport once known)
    const orig = c.str("origArr") ?? c.arr ?? "", nw = c.str("newArr");
    const eta = nw ? c.arrTime("estArr") : null;
    return {
      title: `Diverted: ${c.f}`,
      body: nw
        ? `Not landing at ${orig}. Now heading to ${nw}${eta ? `, ETA ${eta} local` : ""}.`
        : `Not landing at ${orig} as planned. New destination not announced yet.`,
    };
  },
  DIVERTED_DEST: (c) => {
    const orig = c.str("origArr"), nw = c.str("newArr") ?? c.arr ?? "", eta = c.arrTime("estArr");
    return {
      title: `${c.f} diverted to ${nw}`,
      body: join(orig && `Was going to ${orig}.`, `Now landing at ${nw}${eta ? `, ETA ${eta} local` : ""}.`),
    };
  },
  CHECKIN_OPEN: (c) => {
    if (c.str("reminder") === "availability") return {
      title: `Check-in reminder: ${c.f}`,
      body: `${c.route}. Check your operating airline’s app or website for online check-in availability.`,
    };
    const closes = c.depTime("closes_at"), d = c.depTime("estDep");
    return {
      title: `Web check-in is open: ${c.f}`,
      body: join(`${c.route}${d ? ` departs ${d}` : ""}.`, closes && `Check in online before ${closes}.`),
    };
  },
  CHECKIN_CLOSING: (c) => {
    const closes = c.depTime("closes_at");
    return {
      title: `Check-in closes soon: ${c.f}`,
      body: `Web check-in for ${c.route} closes${closes ? ` at ${closes}` : " soon"}. Check in now.`,
    };
  },
  INBOUND_LATE: (c) => {
    const ib = inbound(c), pred = c.depTime("predictedDep");
    const plane = ib.flight ? `Your plane (${ib.flight}${ib.from ? ` from ${ib.from}` : ""})` : "Your plane";
    return {
      title: `${c.f} likely ~${c.num("lateMin") ?? ""} min late`,
      body: join(`${plane} is running late.`, pred && `Expected departure ~${pred}.`, "Airline hasn't announced yet."),
    };
  },
  FOG_ALERT: (c) => {
    const ap = c.str("airport"), vis = visibility(c.num("visibility_m"));
    const where = city(ap, "en", c.str("city"));
    return {
      title: `Fog at ${where}${vis ? `: visibility ${vis}` : ""}`,
      body: c.p.side === "arr"
        ? (c.f ? `Arrival delays or holding likely for ${c.f}.` : "Arrival delays or holding likely.")
        : (c.f ? `Delays likely for ${c.f}.` : "Delays likely."),
    };
  },
  GATE_CLOSED: (c) => {
    const g = c.str("gate"), t = c.str("terminal");
    return {
      title: `Gate closed: ${c.f}`,
      body: g ? `Boarding at gate ${g}${t ? ` (T${t})` : ""} has closed.` : `Boarding for ${c.route} has closed.`,
    };
  },
  TAKEOFF: (c) => {
    const up = c.depTime("runwayAt"), eta = c.arrTime("estArr");
    return {
      title: `${c.f} took off`,
      body: join(up && `Wheels up ${up}.`, eta ? `Expected at ${c.arr ?? ""} ${eta}.` : `Heading to ${c.arr ?? ""}.`),
    };
  },
  AT_GATE: (c) => {
    const on = c.arrTime("onblockAt"), g = c.str("arrGate"), belt = c.str("belt");
    return {
      title: `${c.f} is at the gate${c.arr ? ` in ${c.arr}` : ""}`,
      body: join(g ? `Gate ${g}${on ? `, ${on}` : ""}.` : on && `Parked ${on}.`, belt && `Baggage belt ${belt}.`) ||
        "You can get off soon.",
    };
  },
  AIRCRAFT_SWAP: (c) => {
    const nw = plane(c, "new"), old = plane(c, "old");
    return {
      title: `Aircraft change: ${c.f}`,
      body: join(
        nw ? `${c.route} will now fly on ${nw}${old ? ` (was ${old})` : ""}.` : `${c.route} has a different aircraft.`,
        "Check your seat in the airline app.",
      ),
    };
  },
  CONNECTION_AT_RISK: (c) => {
    const out = c.str("out_flight"), ap = c.str("airport") ?? c.arr, d = c.arrTime("out_dep"), short = shortBy(c);
    return {
      title: out ? `Connection at risk: ${c.f} → ${out}` : `Connection at risk after ${c.f}`,
      body: join(
        `${c.f} is running late${ap ? ` into ${ap}` : ""}.`,
        out && `${out}${d ? ` departs ${d}` : " departs soon"}${short ? `, ${short} min short of the minimum connection time` : ""}.`,
        "Talk to the airline about your options.",
      ),
    };
  },
};

export const TEMPLATES: Record<AlertLanguage, Templates> = { en: EN };

/** Title and body of one alert. Always English; `lang` is accepted and ignored (old rows may hold "hi"). */
export function renderAlert(e: FlightEvent, tz: Tz, _lang: AlertLanguage | string | null = "en"): Rendered {
  const tpl = EN[e.type];
  if (!tpl) return { title: text((e.payload as Record<string, unknown>)?.flight) ?? "Flight update", body: "" };
  return tpl(context(e, tz));
}
