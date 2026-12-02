// Rule-based ticket parsing (docs/LAUNCH_CORE_SPEC.md C.8): booking emails and ticket text become flights
// without a model. Order: the parser written for the sender (confidence "high") → the generic parser ("low").
// The caller tries the model only when this returns null and ANTHROPIC_API_KEY is set.
//
// A result with NO flights is a decision too: the email is a cancellation, and nothing must be added.
import airIndia from "./airlines/air-india.ts";
import airIndiaExpress from "./airlines/air-india-express.ts";
import akasa from "./airlines/akasa.ts";
import emirates from "./airlines/emirates.ts";
import indigo from "./airlines/indigo.ts";
import singaporeAirlines from "./airlines/singapore-airlines.ts";
import spicejet from "./airlines/spicejet.ts";
import vistara from "./airlines/vistara.ts";
import { domainMatches, ruleContext } from "./common.ts";
import generic from "./generic.ts";
import cleartrip from "./otas/cleartrip.ts";
import easemytrip from "./otas/easemytrip.ts";
import flipkart from "./otas/flipkart.ts";
import goibibo from "./otas/goibibo.ts";
import ixigo from "./otas/ixigo.ts";
import makemytrip from "./otas/makemytrip.ts";
import yatra from "./otas/yatra.ts";
import type { RuleInput, RuleParser, RuleResult } from "./types.ts";

/** Airlines. Air India Express before Air India: its emails name both. */
export const AIRLINE_PARSERS: readonly RuleParser[] = [
  indigo, airIndiaExpress, airIndia, akasa, spicejet, vistara, emirates, singaporeAirlines,
];
/** Travel sites. Their emails name the airline too, so without a sender they are asked first. */
export const OTA_PARSERS: readonly RuleParser[] = [makemytrip, cleartrip, flipkart, goibibo, ixigo, easemytrip, yatra];
export const GENERIC_PARSER: RuleParser = generic;

/**
 * The parsers to try, in order: those whose domain is the sender's (or the original sender's of a forward);
 * when no sender is known to us, those whose markers are in the text, travel sites first.
 */
export function candidateParsers(e: RuleInput): RuleParser[] {
  const { domains } = ruleContext(e);
  const all = [...OTA_PARSERS, ...AIRLINE_PARSERS];
  // the innermost sender (the original email of a forward) is the most telling: ask its parser first
  const byDomain: RuleParser[] = [];
  for (const d of [...domains].reverse()) {
    for (const p of all) if (domainMatches(d, p.domains) && !byDomain.includes(p)) byDomain.push(p);
  }
  if (byDomain.length) return byDomain;
  return all.filter((p) => p.matches(e));
}

/**
 * Flights from a booking email (or a ticket's text). Null when no rule found a flight: the caller may then
 * ask the model. `now` resolves dates printed without a year.
 */
export function parseTicketRules(email: RuleInput, now: Date = new Date()): RuleResult | null {
  try {
    for (const p of candidateParsers(email)) {
      const ticket = p.parse(email, now);
      if (ticket) return { parser: p.id, confidence: "high", ticket };
    }
    if (generic.matches(email)) {
      const ticket = generic.parse(email, now);
      if (ticket) return { parser: generic.id, confidence: "low", ticket };
    }
  } catch {
    // a parser must never break an import
  }
  return null;
}

export type { RuleInput, RuleParser, RuleResult } from "./types.ts";
