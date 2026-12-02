// Shared pieces of the rule parsers: forward unwrapping, dates, flight numbers, PNRs, airport codes, and the
// layout engine most parsers are built on. Pure functions; nothing here throws on odd input.
import { parseFlightNumber } from "../engine.ts";
import type { ParsedFlight, ParsedTicket } from "../parse-ticket.ts";
import { KNOWN_CARRIERS } from "./carriers.ts";
import type { RuleInput, RuleParser } from "./types.ts";

// ---------- sender ----------

/** "IndiGo <noreply@goindigo.in>" → "goindigo.in"; "" when there is no address. */
export function senderDomain(from: string): string {
  const addr = /<([^<>]+)>/.exec(from)?.[1] ?? from;
  const m = /@([A-Za-z0-9.-]+)\s*$/.exec(addr.trim());
  return m ? m[1].toLowerCase().replace(/\.$/, "") : "";
}

/** "x@mail.goindigo.in" belongs to "goindigo.in". */
export function domainMatches(domain: string, wanted: readonly string[]): boolean {
  return domain !== "" && wanted.some((w) => domain === w || domain.endsWith(`.${w}`));
}

// ---------- forwards ----------

export interface Unwrapped {
  /** The original sender ("IndiGo <noreply@goindigo.in>"), "" when the wrapper names none. */
  from: string;
  subject: string;
  /** The forwarded email's own text. */
  body: string;
}

const HEADER_LINE = /^(From|Sent|Date|To|Cc|Subject|Reply-To)\s*:\s*(.*)$/i;

function readHeaders(lines: string[], start: number): { headers: Record<string, string>; next: number } {
  const headers: Record<string, string> = {};
  let i = start;
  while (i < lines.length && lines[i].trim() === "") i++;
  for (; i < lines.length; i++) {
    const m = HEADER_LINE.exec(lines[i].trim());
    if (!m) break;
    headers[m[1].toLowerCase()] = m[2].trim();
  }
  return { headers, next: i };
}

/**
 * The original email inside a forward: Gmail ("---------- Forwarded message ---------"), Apple Mail
 * ("Begin forwarded message:"), Outlook ("From: / Sent: / To: / Subject:" block, with or without
 * "-----Original Message-----"). Null when the text is not a forward.
 */
export function unwrapForward(text: string): Unwrapped | null {
  const lines = text.replace(/\r\n?/g, "\n").split("\n");
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trim();
    const marker = /^-{2,}\s*Forwarded message\s*-{2,}$/i.test(line) || /^Begin forwarded message:?$/i.test(line) ||
      /^-{2,}\s*Original Message\s*-{2,}$/i.test(line) || /^_{10,}$/.test(line);
    // Outlook without a marker line: a From: line directly followed by Sent:
    const outlook = /^From\s*:/i.test(line) && /^Sent\s*:/i.test((lines[i + 1] ?? "").trim());
    if (!marker && !outlook) continue;
    const { headers, next } = readHeaders(lines, marker ? i + 1 : i);
    if (!("from" in headers) && !("subject" in headers)) continue;
    return {
      from: headers.from ?? "",
      subject: headers.subject ?? "",
      body: lines.slice(next).join("\n").trim(),
    };
  }
  return null;
}

/** What a parser looks at: the sender domains (direct and forwarded), both subjects, and the innermost body. */
export interface RuleContext {
  domains: string[];
  subject: string;
  body: string;
}

export function ruleContext(e: RuleInput): RuleContext {
  const domains: string[] = [];
  const direct = senderDomain(e.from);
  if (direct) domains.push(direct);
  let subject = e.subject ?? "";
  // emailTicketText() puts "Subject: …" first; it is not part of the body
  let body = (e.text ?? "").replace(/^Subject:[^\n]*\n*/i, "");
  for (let depth = 0; depth < 3; depth++) { // a forward of a forward
    const fwd = unwrapForward(body);
    if (!fwd) break;
    const d = senderDomain(fwd.from);
    if (d) domains.push(d);
    if (fwd.subject) subject = `${subject}\n${fwd.subject}`;
    body = fwd.body;
  }
  return { domains, subject, body };
}

// ---------- dates ----------

const MONTHS: Record<string, number> = {
  jan: 1, january: 1, feb: 2, february: 2, mar: 3, march: 3, apr: 4, april: 4, may: 5, jun: 6, june: 6,
  jul: 7, july: 7, aug: 8, august: 8, sep: 9, sept: 9, september: 9, oct: 10, october: 10, nov: 11, november: 11,
  dec: 12, december: 12,
};
const MON = "(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)";

function iso(y: number, m: number, d: number): string | null {
  if (!(y >= 2000 && y <= 2100) || !(m >= 1 && m <= 12) || !(d >= 1 && d <= 31)) return null;
  const t = new Date(Date.UTC(y, m - 1, d));
  if (t.getUTCFullYear() !== y || t.getUTCMonth() !== m - 1 || t.getUTCDate() !== d) return null; // 31 Feb
  return `${y}-${String(m).padStart(2, "0")}-${String(d).padStart(2, "0")}`;
}
const fullYear = (y: string): number => (y.length === 2 ? 2000 + Number(y) : Number(y));

/** A date without a year: the first one that is not more than 30 days before `hint`. */
function withHintYear(m: number, d: number, hint: Date): string | null {
  const y = hint.getUTCFullYear();
  for (const year of [y, y + 1]) {
    const v = iso(year, m, d);
    if (v && Date.parse(`${v}T00:00:00Z`) >= hint.getTime() - 30 * 86_400_000) return v;
  }
  return iso(y, m, d);
}

export interface FoundDate {
  date: string; // YYYY-MM-DD
  index: number;
}

/**
 * Every date in `text`, in order: "12 Dec 2026", "Sat, 12 Dec 26", "12-Dec-2026", "12Dec2026", "12 December
 * 2026", "December 12, 2026", "Dec 12 2026", "2026-12-12", "12/12/2026" and "12.12.2026" (day first), and,
 * without a year, "12Dec" / "12 Dec" (the year comes from `hint`).
 */
export function findDates(text: string, hint: Date = new Date()): FoundDate[] {
  const out: FoundDate[] = [];
  const taken: [number, number][] = [];
  const free = (a: number, b: number) => taken.every(([x, y]) => b <= x || a >= y);
  const add = (m: RegExpMatchArray, date: string | null) => {
    const a = m.index!, b = a + m[0].length;
    if (!date || !free(a, b)) return;
    taken.push([a, b]);
    out.push({ date, index: a });
  };
  // 2026-12-12
  for (const m of text.matchAll(/(?<![\d-])(\d{4})-(\d{2})-(\d{2})(?![\d-])/g)) add(m, iso(+m[1], +m[2], +m[3]));
  // 12 Dec 2026 · 12-Dec-2026 · 12Dec2026 · 12 Dec 26 · 12th December, 2026
  const dmy = new RegExp(`(?<![\\d:])(\\d{1,2})(?:st|nd|rd|th)?[ \\-./]?(${MON})[ \\-.,/']{0,2}(\\d{4}|\\d{2})(?![\\d:])`, "gi");
  for (const m of text.matchAll(dmy)) add(m, iso(fullYear(m[3]), MONTHS[m[2].toLowerCase()], +m[1]));
  // December 12, 2026 · Dec 12 2026
  const mdy = new RegExp(`(?<![A-Za-z])(${MON})\\.? (\\d{1,2})(?:st|nd|rd|th)?,? (\\d{4})(?!\\d)`, "gi");
  for (const m of text.matchAll(mdy)) add(m, iso(+m[3], MONTHS[m[1].toLowerCase()], +m[2]));
  // 12/12/2026 · 12.12.2026 (day first)
  for (const m of text.matchAll(/(?<![\d/.])(\d{1,2})[/.](\d{1,2})[/.](\d{4})(?![\d/.])/g)) add(m, iso(+m[3], +m[2], +m[1]));
  // 12Dec · 12 Dec (no year)
  const dm = new RegExp(`(?<![\\d:])(\\d{1,2})(?:st|nd|rd|th)?[ \\-]?(${MON})(?![A-Za-z])`, "gi");
  for (const m of text.matchAll(dm)) add(m, withHintYear(MONTHS[m[2].toLowerCase()], +m[1], hint));
  return out.sort((a, b) => a.index - b.index);
}

/** The first date in `text` as YYYY-MM-DD, or null. `hintYear`: a Date, or a year, for dates without one. */
export function parseDate(text: string, hintYear?: Date | number): string | null {
  const hint = typeof hintYear === "number" ? new Date(Date.UTC(hintYear, 0, 1)) : hintYear ?? new Date();
  return findDates(text, hint)[0]?.date ?? null;
}

// ---------- flight numbers ----------

export interface FoundFlight {
  flight: string; // "6E 2341"
  carrier: string;
  index: number;
}

/**
 * Flight numbers of known carriers ("6E 2341", "6E-2341", "AI101", "QP 1342"), in order. Amounts ("SG 4,500",
 * "QR 250.00") and longer tokens are not flight numbers. `carriers` narrows the accepted airline codes.
 */
export function findFlights(text: string, carriers: ReadonlySet<string> = KNOWN_CARRIERS): FoundFlight[] {
  const out: FoundFlight[] = [];
  const re = /(?<![A-Za-z0-9])([A-Z][A-Z0-9]|[0-9][A-Z])[ \-]?(\d{1,4})([A-Z]?)(?![A-Za-z0-9])(?![,.]\d)/g;
  for (const m of text.matchAll(re)) {
    if (!carriers.has(m[1])) continue;
    if (/^0+$/.test(m[2])) continue;
    const parsed = parseFlightNumber(`${m[1]} ${m[2]}${m[3]}`);
    if (!parsed) continue;
    out.push({ flight: `${parsed.carrier} ${parsed.number}`, carrier: parsed.carrier, index: m.index! });
  }
  return out;
}

// ---------- PNR ----------

const PNR_LABEL =
  /\b(?:airline\s+pnr|pnr|booking\s+ref(?:erence)?|booking\s+code|confirmation\s+(?:code|number)|reservation\s+(?:code|number)|record\s+locator)\b/gi;
const NOT_A_PNR = new Set(["NUMBER", "STATUS", "TICKET", "ONLINE", "DETAIL", "PLEASE", "FLIGHT", "NAME"]);

/** Every distinct PNR the text names next to a PNR label, in order. */
export function findPnrs(text: string): string[] {
  const out: string[] = [];
  for (const m of text.matchAll(PNR_LABEL)) {
    const rest = text.slice(m.index! + m[0].length, m.index! + m[0].length + 60).split("\n")[0];
    // label words and punctuation between the label and the code ("PNR No. : ", "PNR is ", "(PNR): ")
    const after = rest.replace(/^(?:[^A-Za-z0-9\n]|(?:no|number|code|is|was|ref|reference|id)\b\.?|\(pnr\))*/i, "");
    const c = /^([A-Z0-9]{6})(?![A-Za-z0-9])/.exec(after); // upper case only: "PNR is confirmed" names none
    if (!c) continue;
    const code = c[1];
    if (NOT_A_PNR.has(code)) continue;
    if (!out.includes(code)) out.push(code);
  }
  return out;
}

/** The email's PNR when it names exactly one; null for none or several (a PNR per airline). */
export function findPnr(text: string): string | null {
  const all = findPnrs(text);
  return all.length === 1 ? all[0] : null;
}

// ---------- airports ----------

const NOT_AN_AIRPORT = new Set([
  "PNR", "INR", "USD", "AED", "SGD", "EUR", "GBP", "GST", "IST", "UTC", "GMT", "FEE", "TAX", "NET", "VIA", "AND",
  "THE", "FOR", "YOU", "ADT", "CHD", "INF", "ETA", "ETD", "STD", "STA", "MRS", "NON", "MON", "TUE", "WED", "THU",
  "FRI", "SAT", "SUN", "JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC", "PCS",
  "KGS", "ECO", "BAG", "WEB", "APP", "FAQ", "PDF", "SMS", "OTP", "UPI", "EMI", "COD", "FWD", "NEW", "OLD", "ONE",
  "TWO", "ALL", "ANY", "NOT", "OUR", "HRS", "MIN", "DEP", "ARR", "REF", "TKT", "SSR", "VAT", "CGST", "ROW", "YES",
]);

export interface FoundIata {
  code: string;
  index: number;
}

/**
 * Airport codes the text prints as codes: in brackets "(DEL)" / "[DEL]", as a route "DEL → BOM" / "DEL-BOM" /
 * "DEL to BOM", next to a time "06:10 BLR" / "BLR 06:10", or alone in a table cell. Never from a city name.
 */
export function findIata(text: string): FoundIata[] {
  const found = new Map<number, string>();
  const add = (code: string, index: number) => {
    if (!NOT_AN_AIRPORT.has(code)) found.set(index, code);
  };
  for (const m of text.matchAll(/[(\[]([A-Z]{3})[)\]]/g)) add(m[1], m.index! + 1);
  for (const m of text.matchAll(/(?<![A-Za-z0-9])([A-Z]{3})\s*(?:→|->|–|—|-|>|to|✈)\s*([A-Z]{3})(?![A-Za-z0-9])/g)) {
    if (NOT_AN_AIRPORT.has(m[1]) || NOT_AN_AIRPORT.has(m[2])) continue;
    add(m[1], m.index!);
    add(m[2], m.index! + m[0].length - 3);
  }
  for (const m of text.matchAll(/\b\d{1,2}:\d{2}(?:\s?[AaPp][Mm])?\s+([A-Z]{3})(?![A-Za-z0-9])/g)) add(m[1], m.index! + m[0].length - 3);
  for (const m of text.matchAll(/(?<![A-Za-z0-9])([A-Z]{3})\s+\d{1,2}:\d{2}\b/g)) add(m[1], m.index!);
  // alone in a cell: between line start / "|" / "·" and line end / "|" / "·"
  for (const m of text.matchAll(/(?:^|[|·])[ \t]*([A-Z]{3})[ \t]*(?=$|[|·])/gm)) add(m[1], m.index! + m[0].lastIndexOf(m[1]));
  return [...found.entries()].sort((a, b) => a[0] - b[0]).map(([index, code]) => ({ code, index }));
}

/** Bare three-letter codes ("6E 6344 GAU CCU 07:20"): only trusted on a line that has a flight number. */
export function findBareIata(text: string): string[] {
  const out: string[] = [];
  for (const m of text.matchAll(/(?<![A-Za-z0-9])([A-Z]{3})(?![A-Za-z0-9])/g)) {
    if (!NOT_AN_AIRPORT.has(m[1])) out.push(m[1]);
  }
  return out;
}

/** The email is about a booking: it names a PNR, an e-ticket, an itinerary or a booking reference. */
export const BOOKING_MARKER =
  /\b(?:pnr|e-?ticket|itinerary|booking\s+(?:ref|reference|id|confirm\w*|code|status)|confirmation\s+(?:code|number)|record\s+locator|boarding\s+pass|reservation\s+(?:code|number)|trip\s+id)\b/i;

// ---------- cancellations ----------

/** A subject or heading that says the booking was cancelled (not "free cancellation", not the fare rules). */
export function isCancellation(subject: string, body: string): boolean {
  const cancelled = /\bcancel(?:l?ed|lation)\b/i;
  const notOne = /cancellation\s+(?:policy|charges?|fees?|protection|rules?|penalt)|free\s+cancellation|(?:change|date change)\s*(?:\/|and|or)\s*cancellation|cancellation\s*(?:\/|and|or)\s*(?:change|refund)/i;
  for (const s of subject.split("\n")) if (cancelled.test(s) && !notOne.test(s)) return true;
  const head = body.split("\n").map((l) => l.trim()).filter((l) => l !== "").slice(0, 12);
  return head.some((l) =>
    l.length <= 120 && !notOne.test(l) &&
    /\b(?:booking|flight|itinerary|ticket|reservation|trip|pnr)\b.{0,60}\b(?:has been|have been|is|was|stands)\s+cancel(?:l?ed)\b/i.test(l)
  );
}

// ---------- the layout engine ----------

/** Lines that carry a date which is not a travel date. */
const NOT_TRAVEL_DATE = /\b(?:book(?:ed|ing)\s+(?:on|date)|date\s+of\s+(?:booking|issue)|issued?\b|issue\s+date|payment|invoice|generated\s+on|printed\s+on|purchas|transaction|valid\s+(?:till|until)|expir|date\s+of\s+birth|dob)\b/i;

export interface LayoutOptions {
  /** Airline codes accepted in flight numbers (an airline's own); default: every known carrier. */
  carriers?: ReadonlySet<string>;
  /**
   * Where a flight's date and airports are when they are not on its own line. "auto" looks at the first
   * flight: lines above it first when they hold a date (a header per journey), else the lines below it.
   */
  direction?: "auto" | "above" | "below";
  /** How many lines away a date or an airport code may be (default 3 for dates, 6 for airports). */
  dateLines?: number;
  airportLines?: number;
  /** Dates without a year are resolved against this (default: now). */
  now?: Date;
}

interface Line {
  text: string;
  dates: string[];
  codes: string[];
  flights: FoundFlight[];
}

/**
 * Flights with their dates and airports from text where each flight number is near its date and airport
 * codes: on the same line (itinerary tables), under a journey header, or in a block that starts with the
 * flight number. Flights come back in travel order, each one once.
 */
export function extractLegs(body: string, opts: LayoutOptions = {}): ParsedFlight[] {
  const carriers = opts.carriers ?? KNOWN_CARRIERS;
  const now = opts.now ?? new Date();
  const dateLines = opts.dateLines ?? 3, airportLines = opts.airportLines ?? 6;
  const lines: Line[] = body.replace(/\r\n?/g, "\n").split("\n").map((l) => l.trim()).filter((l) => l !== "").map((text) => ({
    text,
    dates: NOT_TRAVEL_DATE.test(text) ? [] : findDates(text, now).map((d) => d.date),
    codes: findIata(text).map((c) => c.code),
    flights: findFlights(text, carriers),
  }));
  // a flight's own line may print its airports as bare codes in columns ("6E 6344 GAU CCU 29 Dec 2026 07:20")
  for (const l of lines) {
    if (l.flights.length === 1 && l.codes.length < 2) {
      const bare = findBareIata(l.text);
      if (bare.length >= 2) l.codes = bare;
    }
  }
  const at: { line: number; f: FoundFlight }[] = [];
  lines.forEach((l, i) => l.flights.forEach((f) => at.push({ line: i, f })));
  if (!at.length) return [];

  const flightLines = [...new Set(at.map((a) => a.line))];
  const prevFlightLine = (line: number) => Math.max(-1, ...flightLines.filter((l) => l < line));
  const nextFlightLine = (line: number) => Math.min(lines.length, ...flightLines.filter((l) => l > line));

  let direction = opts.direction ?? "auto";
  if (direction === "auto") {
    const first = flightLines[0];
    const above = lines.slice(Math.max(0, first - dateLines), first).some((l) => l.dates.length > 0);
    direction = above ? "above" : "below";
  }

  /** Lines of this flight's own block in the given direction, nearest first. */
  const reach = (line: number, dir: "above" | "below", max: number): Line[] => {
    const out: Line[] = [];
    if (dir === "above") {
      for (let i = line - 1; i > prevFlightLine(line) && i >= line - max; i--) out.push(lines[i]);
    } else {
      for (let i = line + 1; i < nextFlightLine(line) && i <= line + max; i++) out.push(lines[i]);
    }
    return out;
  };
  const other = direction === "above" ? "below" : "above";
  const codesIn = (ls: Line[], dir: "above" | "below") => (dir === "above" ? [...ls].reverse() : ls).flatMap((l) => l.codes);
  // Airports are looked for separately: under a journey header ("Mumbai - Lucknow, 30 Dec") the codes are
  // usually on the lines after the flight number. The first flight decides for the whole email.
  let airportDir: "above" | "below" = "below";
  {
    const first = at[0].line;
    if (lines[first].codes.length < 2 && codesIn(reach(first, "below", airportLines), "below").length < 2) airportDir = "above";
  }
  const airportOther = airportDir === "above" ? "below" : "above";

  const legs: (ParsedFlight & { order: number })[] = [];
  let carryDate: string | null = null;
  at.forEach(({ line, f }, order) => {
    const own = lines[line];
    const sameLineCount = own.flights.length;
    // date: own line, else the nearest line in the layout's direction, else the other way
    let date: string | null = null;
    if (own.dates.length) {
      // several flights on one line (rare): the n-th date belongs to the n-th flight when there are enough
      const nth = own.flights.indexOf(f);
      date = sameLineCount > 1 && own.dates.length >= sameLineCount ? own.dates[nth] : own.dates[0];
    }
    if (!date) date = reach(line, direction as "above" | "below", dateLines).find((l) => l.dates.length)?.dates[0] ?? null;
    if (!date) date = reach(line, other, dateLines).find((l) => l.dates.length)?.dates[0] ?? null;
    // a connection listed under one journey header: the next flight of the block shares the header's date
    if (!date && direction === "above" && carryDate && line - prevFlightLine(line) <= 2) date = carryDate;
    carryDate = date;

    // airports: two codes on the own line, else the own line plus the block in the airports' direction
    let codes = own.codes;
    if (sameLineCount > 1) codes = []; // cannot tell which codes belong to which flight
    else if (codes.length < 2) {
      const join = (dir: "above" | "below", have: string[]) => {
        const extra = codesIn(reach(line, dir, airportLines), dir);
        return dir === "above" ? [...extra, ...have] : [...have, ...extra];
      };
      codes = join(airportDir, own.codes);
      if (codes.length < 2) codes = join(airportOther, codes);
    }
    const from = codes[0] ?? null;
    const to = codes.find((c, i) => i > 0 && c !== from) ?? null;
    legs.push({ flight: f.flight, date, from: from && to ? from : null, to: from && to ? to : null, order });
  });

  // one row per flight and day; a mention without a date is dropped when the same flight has one elsewhere
  const best = new Map<string, ParsedFlight & { order: number }>();
  for (const l of legs) {
    const key = `${l.flight}|${l.date ?? ""}`;
    const prev = best.get(key);
    if (!prev || (!prev.from && l.from)) best.set(key, prev ? { ...l, order: prev.order } : l);
  }
  let out = [...best.values()];
  const dated = new Set(out.filter((l) => l.date).map((l) => l.flight));
  out = out.filter((l) => l.date || !dated.has(l.flight));
  out.sort((a, b) => (a.date && b.date && a.date !== b.date ? (a.date < b.date ? -1 : 1) : a.order - b.order));
  return out.map(({ order: _o, ...leg }) => leg);
}

export interface SenderSpec extends LayoutOptions {
  id: string;
  domains: readonly string[];
  /** Fixed markers for an email without a usable sender (a ticket PDF's text, a forward without headers). */
  markers: readonly RegExp[];
  /** Applied to the body before the layout engine (drop a fare table, cut a footer…). */
  prepare?: (body: string) => string;
}

/** A parser for one sender, built on the layout engine. */
export function senderParser(spec: SenderSpec): RuleParser {
  return {
    id: spec.id,
    domains: spec.domains,
    matches(e: RuleInput): boolean {
      const ctx = ruleContext(e);
      if (ctx.domains.some((d) => domainMatches(d, spec.domains))) return true;
      const hay = `${ctx.subject}\n${ctx.body}`;
      return spec.markers.length > 0 && spec.markers.every((m) => m.test(hay));
    },
    parse(e: RuleInput, now?: Date): ParsedTicket | null {
      try {
        const ctx = ruleContext(e);
        if (isCancellation(ctx.subject, ctx.body)) return { pnr: findPnr(ctx.body) ?? findPnr(ctx.subject), flights: [] };
        // marketing from the same sender ("use code SG500 before 15 Dec") is not a booking
        if (!BOOKING_MARKER.test(`${ctx.subject}\n${ctx.body}`)) return null;
        const body = spec.prepare ? spec.prepare(ctx.body) : ctx.body;
        const flights = extractLegs(body, { ...spec, now: now ?? spec.now });
        if (!flights.length) return null;
        return { pnr: findPnr(ctx.body) ?? findPnr(ctx.subject), flights };
      } catch {
        return null;
      }
    },
  };
}
