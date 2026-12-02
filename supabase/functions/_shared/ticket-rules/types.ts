// Rule-based booking email parsers (docs/LAUNCH_CORE_SPEC.md C.8). No network, no model, no logging of the text.
import type { ParsedTicket } from "../parse-ticket.ts";

export interface RuleInput {
  /** The From header ("IndiGo <noreply@goindigo.in>"), or "" when unknown (a ticket PDF's text). */
  from: string;
  subject: string;
  /** Readable text of the email (see emailTicketText): the body, and the text of PDF attachments. */
  text: string;
}

export interface RuleResult {
  /** The parser's id ("indigo", "makemytrip", …) or "generic". */
  parser: string;
  confidence: "high" | "low";
  ticket: ParsedTicket;
}

export interface RuleParser {
  id: string;
  /** Sender domains this parser is written for (also matched against the original sender of a forward). */
  domains: readonly string[];
  /** True when the email is one of this sender's (by domain, or by fixed markers in the subject or body). */
  matches(e: RuleInput): boolean;
  /** Flights in travel order, or null when none was found. Never throws. */
  parse(e: RuleInput, now?: Date): ParsedTicket | null;
}
