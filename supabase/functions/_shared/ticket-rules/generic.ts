// Last resort: a flight number of a known carrier with a date within three lines, in an email that looks
// like a booking (it names a PNR, an e-ticket, an itinerary or a booking reference) and with a time, an
// airport code or the word "flight" next to the number. Confidence "low": promo codes such as "SG500" in a
// newsletter must not become flights, because every flight found costs a provider search.
import type { ParsedTicket } from "../parse-ticket.ts";
import { BOOKING_MARKER, extractLegs, findFlights, findIata, findPnr, isCancellation, ruleContext } from "./common.ts";
import type { RuleInput, RuleParser } from "./types.ts";

const NEAR_FLIGHT = /\b\d{1,2}:\d{2}\b|\bflights?\b|\bflt\b/i;

/** Keeps the lines around flight numbers that also carry a time, an airport code or the word "flight". */
function plausibleLines(body: string): string {
  const lines = body.split("\n").map((l) => l.trim()).filter((l) => l !== "");
  const keep = lines.map((line, i) => {
    if (!findFlights(line).length) return line;
    const near = [lines[i - 1] ?? "", line, lines[i + 1] ?? ""].join("\n");
    return NEAR_FLIGHT.test(near) || findIata(near).length > 0 ? line : line.replace(/[A-Z0-9]{2}[ -]?\d{1,4}/g, " ");
  });
  return keep.join("\n");
}

const generic: RuleParser = {
  id: "generic",
  domains: [],
  matches(e: RuleInput): boolean {
    const ctx = ruleContext(e);
    return BOOKING_MARKER.test(`${ctx.subject}\n${ctx.body}`);
  },
  parse(e: RuleInput, now?: Date): ParsedTicket | null {
    try {
      const ctx = ruleContext(e);
      if (isCancellation(ctx.subject, ctx.body)) return { pnr: findPnr(ctx.body) ?? findPnr(ctx.subject), flights: [] };
      const flights = extractLegs(plausibleLines(ctx.body), { now }).filter((f) => f.date !== null);
      if (!flights.length) return null;
      return { pnr: findPnr(ctx.body) ?? findPnr(ctx.subject), flights };
    } catch {
      return null;
    }
  },
};
export default generic;
