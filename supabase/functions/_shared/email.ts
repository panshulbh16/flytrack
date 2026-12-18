// Email forwarding import (docs/P2_WAVE2_CONTRACTS.md section 2). A Pro user forwards a booking
// confirmation to their forwarding address (app_config 'inbound_email_template', default
// trips+{inbox_token}@in.flightnudge.com). Either a provider adapter POSTs it here in the provider-neutral
// shape, or Postmark's inbound webhook POSTs its own JSON, which parsePostmarkInbound() maps; every
// flight found is tracked with source 'email'.
//
// Since the launch-core work (docs/LAUNCH_CORE_SPEC.md C) the usual path is the Cloudflare Email Worker
// (cloudflare/email-worker), which attests receiving-MX sender authentication and signs each request.
// Legacy Postmark/shared-secret payloads no longer authorize automatic imports without sender proof.
// Flights are found by the rule parsers (./ticket-rules) first; the model is only asked when they find
// nothing and ANTHROPIC_API_KEY is set. Gmail's forwarding confirmation is kept for the app to show.
//
// Data minimisation (DPDP): the body, the addresses and attachments are only held in memory while the
// request runs. email_imports keeps the sender's domain, a SHA-256 of the subject and the outcome.
// Logs never contain the body, the subject or an address.
import { focusText, normaliseText, pdfText, pickEmailText } from "./domain/email-text.ts";
export {
  contentStreamText, decodeEntities, focusText, htmlToText, looksLikeText,
  normaliseText, pdfText, pickEmailText,
} from "./domain/email-text.ts";
import type { EmailAdmission } from "./email-admission.ts";
import { validSenderAttestation } from "./sender-auth.js";
import { CHANNEL_UPDATES, type FcmMessage } from "./notify.ts";
import { MAX_TEXT_CHARS, type ParsedFlight, type ParsedTicket, type ParseTicketError } from "./parse-ticket.ts";
import type { PushResult } from "./domain/notifications.ts";
import { cors, json, safeEqual } from "./http.ts";
import {
  claimsSignature,
  type InboundMeta,
  isBounce,
  parseInboundMeta,
  readBodyCapped,
  SOURCE_HEADER,
  verifyInboundSignature,
} from "./email-cloudflare.ts";
import { detectGmailConfirmation, type GmailConfirmation } from "./gmail-confirmation.ts";
import { parseTicketRules } from "./ticket-rules/mod.ts";
import type { RuleInput, RuleResult } from "./ticket-rules/types.ts";

export const MAX_EMAIL_BYTES = 5 * 1024 * 1024;
/** Raw request bodies above this are not even parsed (base64 makes attachments 4/3 larger). */
export const MAX_REQUEST_BYTES = 8 * 1024 * 1024;
/** A confirmation rarely has more legs; this caps provider searches per email. */
export const MAX_LEGS = 8;
export const MAX_PDFS = 3;
/** C.5: emails one user may send per UTC day, and provider searches one email may start. */
export const MAX_EMAILS_PER_DAY = 30;
export const MAX_SEARCHES_PER_EMAIL = 10;
/** The same message for the same user within this many days is a duplicate. */
export const DUPLICATE_WINDOW_DAYS = 7;

export type InboundSource = "postmark" | "cloudflare" | "other";
/** Inbox tokens: 10 characters, lowercase, no look-alikes (migration 18). */
export const INBOX_TOKEN_RE = /^[a-hjkmnp-z2-9]{10}$/;

// ---- input ------------------------------------------------------------------------------------------

export interface InboundAttachment {
  filename: string;
  content_type: string;
  content_base64: string;
}

export interface InboundEmail {
  to: string;
  from: string;
  subject: string;
  text: string;
  html: string;
  attachments: InboundAttachment[];
  /** The inbox token when the provider names it (Postmark's MailboxHash); else it is read from `to`. */
  token?: string | null;
  /** Envelope sender, Message-ID and date, when the provider sends them (the worker and Postmark do). */
  meta?: InboundMeta;
}

const s = (v: unknown): string => (typeof v === "string" ? v : "");

/**
 * The request body as an InboundEmail: Postmark's inbound JSON (detected by its shape) or the
 * provider-neutral body. Null when it is not an object with a recipient.
 */
export function parseInboundEmail(raw: unknown): InboundEmail | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  if (isPostmarkInbound(raw)) return parsePostmarkInbound(raw);
  const o = raw as Record<string, unknown>;
  // "to" may be a string or a list of strings (some providers send every recipient)
  const to = Array.isArray(o.to) ? o.to.filter((x) => typeof x === "string").join(", ") : s(o.to);
  if (!to) return null;
  const attachments: InboundAttachment[] = [];
  if (Array.isArray(o.attachments)) {
    for (const a of o.attachments) {
      if (!a || typeof a !== "object") continue;
      const r = a as Record<string, unknown>;
      attachments.push({
        filename: s(r.filename),
        content_type: s(r.content_type),
        content_base64: s(r.content_base64),
      });
    }
  }
  return {
    to,
    from: s(o.from),
    subject: s(o.subject),
    text: s(o.text),
    html: s(o.html),
    attachments,
    // the worker names the token it read from the envelope recipient's +tag; `to` is the fallback
    token: normaliseInboxToken(o.token),
    meta: parseInboundMeta(o),
  };
}

/** A well-formed inbox token (lowercased), or null. */
export function normaliseInboxToken(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const token = value.trim().toLowerCase();
  return INBOX_TOKEN_RE.test(token) ? token : null;
}

/**
 * The inbox token from the recipients, lowercased; null when there is none. A trips+{token}@ address
 * wins; otherwise the first {anything}+{token}@ address, so a custom template such as
 * '<postmarkhash>+{token}@inbound.postmarkapp.com' (app_config 'inbound_email_template') works too.
 */
export function extractInboxToken(to: string): string | null {
  for (const m of to.matchAll(/(?:^|[\s<,;:"'(])trips\+([A-Za-z0-9]{10})@/gi)) {
    const token = normaliseInboxToken(m[1]);
    if (token) return token;
  }
  for (const m of to.matchAll(/[A-Za-z0-9._%-]\+([A-Za-z0-9]{10})@/g)) {
    const token = normaliseInboxToken(m[1]);
    if (token) return token;
  }
  return null;
}

// ---- Postmark inbound ---------------------------------------------------------------------------------
// Postmark POSTs { From, FromName, FromFull {Email, Name}, To, ToFull [{Email, Name, MailboxHash}],
// Cc, CcFull, OriginalRecipient, Subject, MessageID, Date, MailboxHash, TextBody, HtmlBody,
// StrippedTextReply, Headers, Attachments [{Name, Content (base64), ContentType, ContentLength}] }.
// MailboxHash is the "+tag" of the inbound address the mail was sent to: our inbox token.
// StrippedTextReply is not used: for a forwarded confirmation it would drop the forwarded part.

/** Postmark's inbound JSON is PascalCase with no lowercase "to"; any two of its keys identify it. */
export function isPostmarkInbound(raw: unknown): boolean {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return false;
  const o = raw as Record<string, unknown>;
  if ("to" in o) return false;
  const keys = ["FromFull", "ToFull", "OriginalRecipient", "MailboxHash", "TextBody", "HtmlBody", "MessageID"];
  return keys.filter((k) => k in o).length >= 2;
}

function postmarkList(v: unknown): Record<string, unknown>[] {
  return Array.isArray(v) ? v.filter((x): x is Record<string, unknown> => !!x && typeof x === "object") : [];
}

/** Token: MailboxHash, else the +tag of OriginalRecipient, else ToFull[].MailboxHash / +tag, else To. */
export function postmarkToken(o: Record<string, unknown>): string | null {
  const direct = normaliseInboxToken(o.MailboxHash);
  if (direct) return direct;
  const original = extractInboxToken(s(o.OriginalRecipient));
  if (original) return original;
  for (const r of postmarkList(o.ToFull)) {
    const t = normaliseInboxToken(r.MailboxHash) ?? extractInboxToken(s(r.Email));
    if (t) return t;
  }
  return extractInboxToken(s(o.To));
}

export function parsePostmarkInbound(raw: unknown): InboundEmail | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const o = raw as Record<string, unknown>;
  const recipients = [s(o.OriginalRecipient), s(o.To), ...postmarkList(o.ToFull).map((r) => s(r.Email))]
    .map((x) => x.trim())
    .filter((x) => x !== "");
  const to = [...new Set(recipients)].join(", ");
  if (!to) return null;
  const fromFull = o.FromFull && typeof o.FromFull === "object" ? o.FromFull as Record<string, unknown> : {};
  const attachments: InboundAttachment[] = postmarkList(o.Attachments).map((a) => ({
    filename: s(a.Name),
    content_type: s(a.ContentType),
    content_base64: s(a.Content),
  }));
  return {
    to,
    from: s(fromFull.Email) || s(o.From),
    subject: s(o.Subject),
    text: s(o.TextBody),
    html: s(o.HtmlBody),
    attachments,
    token: postmarkToken(o),
    meta: {
      envelopeFrom: null, // Postmark does not pass the envelope sender
      messageId: s(o.MessageID).trim() || null,
      date: s(o.Date).trim() || null,
      truncated: false,
      attachmentsDropped: 0,
    },
  };
}

// ---- authentication -------------------------------------------------------------------------------------

/** The password of an `Authorization: Basic` header, or null. */
export function basicAuthPassword(header: string | null): string | null {
  const m = /^Basic\s+([A-Za-z0-9+/=_-]+)\s*$/i.exec(header ?? "");
  if (!m) return null;
  let decoded: string;
  try {
    const bin = atob(m[1].replace(/-/g, "+").replace(/_/g, "/"));
    decoded = new TextDecoder("utf-8", { fatal: true }).decode(Uint8Array.from(bin, (c) => c.charCodeAt(0)));
  } catch {
    return null;
  }
  const colon = decoded.indexOf(":");
  return colon < 0 ? null : decoded.slice(colon + 1);
}

/**
 * The caller knows INBOUND_EMAIL_SECRET: in the x-inbound-secret header (our own adapters), or as the
 * password of HTTP Basic auth (Postmark, whose webhook URL carries https://user:secret@host/...; the
 * user name is not checked). Both comparisons are constant-time. The body shape never authenticates.
 */
export function inboundAuthorized(headers: Headers, secret: string): boolean {
  const header = headers.get("x-inbound-secret");
  const viaHeader = header !== null && safeEqual(header, secret);
  const password = basicAuthPassword(headers.get("authorization"));
  const viaBasic = password !== null && safeEqual(password, secret);
  return viaHeader || viaBasic;
}

/** The sender's domain ("IndiGo <noreply@goindigo.in>" → "goindigo.in"), or null. */
export function fromDomain(from: string): string | null {
  const addr = /<([^>]+)>/.exec(from)?.[1] ?? from;
  const m = /@([A-Za-z0-9.-]+)\s*$/.exec(addr.trim());
  if (!m) return null;
  const domain = m[1].toLowerCase().replace(/\.$/, "");
  return /^[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(domain) && domain.length <= 253 ? domain : null;
}

export async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** Decoded size of the email: text + html + attachments (base64 decodes to 3/4 of its length). */
export function emailSizeBytes(e: InboundEmail): number {
  const enc = new TextEncoder();
  let n = enc.encode(e.text).length + enc.encode(e.html).length + enc.encode(e.subject).length;
  for (const a of e.attachments) n += Math.floor(a.content_base64.replace(/\s+/g, "").length * 3 / 4);
  return n;
}

function base64Bytes(b64: string): Uint8Array | null {
  try {
    const bin = atob(b64.replace(/\s+/g, ""));
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  } catch {
    return null;
  }
}

function isPdf(a: InboundAttachment): boolean {
  return /^application\/(pdf|x-pdf)\b/i.test(a.content_type) || /\.pdf$/i.test(a.filename);
}

/** The text the parser sees: subject, the better body part and readable PDF text, within the model's limit. */
export async function emailTicketText(e: InboundEmail): Promise<string> {
  const pieces: string[] = [];
  const subject = normaliseText(e.subject);
  if (subject) pieces.push(`Subject: ${subject}`);
  const body = pickEmailText(e.text, e.html);
  if (body) pieces.push(body);
  for (const a of e.attachments.filter(isPdf).slice(0, MAX_PDFS)) {
    const bytes = base64Bytes(a.content_base64);
    const text = bytes ? await pdfText(bytes) : null;
    if (text) pieces.push(`Attachment ${a.filename || "ticket.pdf"}:\n${text}`);
  }
  return focusText(pieces.join("\n\n"), MAX_TEXT_CHARS);
}

// ---- push ("Added 2 flights from your email") ----------------------------------------------------------

/** Always English; `lang` is accepted and ignored (old profiles may still hold "hi" or "hinglish"). */
export function importPushText(count: number, _lang?: string | null): { title: string; body: string } {
  const one = count === 1;
  return {
    title: "Flights added from email",
    body: `Added ${count} ${one ? "flight" : "flights"} from your email`,
  };
}

/** kind="import": a visible, non-urgent notification; tapping opens the first added flight. */
export function buildImportMessage(
  token: string,
  count: number,
  firstFlightId: string | null,
  lang?: string | null,
): FcmMessage {
  const { title, body } = importPushText(count, lang);
  const data: Record<string, string> = { kind: "import", title, body, count: String(count) };
  if (firstFlightId) data.flight_id = firstFlightId;
  return {
    token,
    data,
    android: {
      priority: "NORMAL",
      ttl: `${24 * 3600}s`,
      notification: { title, body, channel_id: CHANNEL_UPDATES, tag: "import" },
    },
    apns: {
      headers: { "apns-push-type": "alert", "apns-priority": "5", "apns-collapse-id": "import" },
      payload: {
        aps: { alert: { title, body }, sound: "default", "thread-id": "import", "interruption-level": "active" },
        ...data,
      },
    },
  };
}

// ---- processing --------------------------------------------------------------------------------------

export type ImportStatus = "added" | "no_flights" | "not_pro" | "error";
export type TrackResult = "added" | "exists" | "limit";

export interface InboundUser {
  userId: string;
  isPro: boolean;
  alertLanguage: string | null;
}

/** The legs searchFlight returned (FlightRow subset). */
export interface FoundLeg {
  id: string;
  dep_iata: string;
  arr_iata: string;
  sched_dep?: string | null;
}

export type SearchOutcome =
  | { ok: true; legs: FoundLeg[] }
  | { ok: false; error: "bad_input" | "not_found" | "rate_limited" | "provider_error" | "provider_budget" };

export interface EmailImportRow {
  userId: string;
  fromDomain: string | null;
  subjectHash: string | null;
  status: ImportStatus;
  flightsAdded: number;
  error: string | null;
  /** sha256 of the Message-ID (or of from + subject + date): de-duplication. Never the message itself. */
  messageHash?: string | null;
  /** Which parser found the flights: a rule parser's id, "generic" or "llm"; null when nothing was parsed. */
  parser?: string | null;
  source?: InboundSource;
}

export interface InboundDeps {
  secret: string | undefined;
  /** Dedicated receiving-worker signing key; must not equal a legacy adapter credential. */
  workerSigningSecret?: string;
  /** Production uses an atomic repository admission; legacy read hooks remain for adapter compatibility. */
  admission?: EmailAdmission;
  findUser(token: string): Promise<InboundUser | null>;
  /** parseTicket() with the user's daily parse quota. */
  parse(
    userId: string,
    text: string,
  ): Promise<{ ok: true; ticket: ParsedTicket } | { ok: false; error: ParseTicketError }>;
  /** searchFlight() as the user (their search quota applies). */
  search(userId: string, flight: string, date: string): Promise<SearchOutcome>;
  /** import_track_flight(): tracks with source 'email'. */
  track(userId: string, flightId: string, pnr: string | null): Promise<TrackResult>;
  record(row: EmailImportRow): Promise<void>;
  /** Sends the import push to the user's devices; failures are logged, never thrown. */
  notify(user: InboundUser, count: number, firstFlightId: string | null): Promise<void>;
  log(msg: string, extra?: Record<string, unknown>): void;
  now?: () => Date;
  /** The rule parsers (default: parseTicketRules). They run before `parse` and cost no quota. */
  rules?: (input: RuleInput, now: Date) => RuleResult | null;
  /** True when this user already sent a message with this hash since `sinceIso` whose import did not end in
   *  `status: "error"` (so a Gmail auto-forward of a failed import can be retried). Absent: no de-duplication. */
  seenMessage?(userId: string, messageHash: string, sinceIso: string): Promise<boolean>;
  /** Emails of this user in the current UTC day (forwarding_recent_count). Absent: no daily limit. */
  countToday?(userId: string): Promise<number>;
  /** Stores a Gmail forwarding confirmation for the app to show. Absent: confirmations are not handled. */
  storeConfirmation?(userId: string, confirmation: GmailConfirmation): Promise<void>;
}

export interface ImportOutcome {
  status: ImportStatus;
  flightsAdded: number;
  error: string | null;
  flightIds: string[];
  parser?: string | null;
}

/**
 * The legs of one parsed flight: the leg from "from" to "to" (following a through flight's legs when the
 * ticket names the final stop), else the leg from "from", else the leg to "to", else the only leg.
 * Several legs and no airport to choose by → none (we never guess).
 */
export function pickLegs(legs: FoundLeg[], from: string | null, to: string | null): FoundLeg[] {
  if (legs.length <= 1) return legs;
  const start = from ? legs.find((l) => l.dep_iata === from) : undefined;
  if (start) {
    if (!to || start.arr_iata === to) return [start];
    const chain = [start];
    let cur = start;
    for (let i = 0; i < 4; i++) {
      const next = legs.find((l) => l.dep_iata === cur.arr_iata && !chain.includes(l));
      if (!next) break;
      chain.push(next);
      cur = next;
      if (cur.arr_iata === to) return chain;
    }
    return [start];
  }
  const end = to ? legs.find((l) => l.arr_iata === to) : undefined;
  return end ? [end] : [];
}

function dedupeFlights(flights: ParsedFlight[]): ParsedFlight[] {
  const seen = new Set<string>();
  return flights.filter((f) => {
    const key = `${f.flight}|${f.date}|${f.from}`;
    if (seen.has(key)) return false;
    seen.add(key);
    return true;
  });
}

/** Steps 3–6 of the contract for a known user. Never throws for flight-level problems. */
/**
 * parse-ticket returns one PNR per ticket. A booking with a PNR per airline (an OTA round trip on two
 * carriers) would put the wrong one on a leg, so the PNR is only kept when the email names one PNR.
 */
export function singlePnr(text: string, pnr: string | null): string | null {
  if (!pnr) return null;
  const named = new Set<string>();
  for (const m of text.matchAll(/\bPNR\b[^\n]{0,40}?\b([A-Z0-9]{6})\b/g)) named.add(m[1]);
  return named.size > 1 ? null : pnr;
}

export async function importEmail(deps: InboundDeps, user: InboundUser, email: InboundEmail): Promise<ImportOutcome> {
  let parser: string | null = null;
  const done = (status: ImportStatus, error: string | null, ids: string[] = []): ImportOutcome => ({
    status,
    flightsAdded: ids.length,
    error,
    flightIds: ids,
    parser,
  });
  const text = await emailTicketText(email);
  if (!text.replace(/^Subject:.*$/m, "").trim()) return done("no_flights", "empty");

  // 1) The rule parsers: no model, no quota. A result without flights is final too (a cancellation).
  // 2) Only when they find nothing: the model, if a key is configured (deps.parse answers not_configured
  //    without one, which simply means "no flights").
  let ticket: ParsedTicket;
  const now = deps.now?.() ?? new Date();
  const ruled = (deps.rules ?? parseTicketRules)({ from: email.from, subject: email.subject, text }, now);
  if (ruled) {
    ticket = ruled.ticket;
    parser = ruled.parser;
  } else {
    const parsed = await deps.parse(user.userId, text);
    if (!parsed.ok) return parsed.error === "not_configured" ? done("no_flights", null) : done("error", `parse_${parsed.error}`);
    ticket = parsed.ticket;
    parser = "llm";
  }
  const flights = dedupeFlights(ticket.flights).slice(0, MAX_LEGS);
  const pnr = singlePnr(text, ticket.pnr);
  if (!flights.length) return done("no_flights", null);

  const added: string[] = [];
  let exists = 0, limit = 0, notFound = 0, noDate = 0;
  let searchError: string | null = null;
  let searches = 0;
  for (const f of flights) {
    if (!f.date) {
      noDate++;
      continue;
    }
    if (++searches > MAX_SEARCHES_PER_EMAIL) break;
    const found = await deps.search(user.userId, f.flight, f.date);
    if (!found.ok) {
      if (found.error === "rate_limited" || found.error === "provider_error" || found.error === "provider_budget") {
        searchError = `search_${found.error}`;
        // the user's daily searches are used up, or flight lookups are paused: no point trying the next legs
        if (found.error !== "provider_error") break;
      } else notFound++; // not_found, or a date outside yesterday … +1 year
      continue;
    }
    for (const leg of pickLegs(found.legs, f.from, f.to)) {
      if (added.includes(leg.id)) continue;
      const r = await deps.track(user.userId, leg.id, pnr);
      if (r === "added") added.push(leg.id);
      else if (r === "exists") exists++;
      else limit++;
    }
  }

  if (added.length) return done("added", searchError ?? (limit ? "tracking_limit" : null), added);
  if (exists) return done("added", searchError ?? "already_tracked");
  if (limit) return done("error", "tracking_limit");
  if (searchError) return done("error", searchError);
  return done("no_flights", notFound ? "not_found" : noDate ? "no_date" : null);
}

/** The hash that identifies one message of one sender: of the Message-ID, else of from + subject + date. */
export async function messageHash(email: InboundEmail): Promise<string | null> {
  const id = email.meta?.messageId?.trim();
  if (id) return await sha256Hex(`id:${id}`);
  const date = email.meta?.date?.trim();
  if (!date) return null; // without an id or a date two different emails could collide
  return await sha256Hex(`fsd:${email.from.trim().toLowerCase()}\n${email.subject.trim()}\n${date}`);
}

/**
 * POST handler. 401 on bad credentials; 503 for recoverable storage/provider failures; otherwise
 * 200 for completed/terminal outcomes. Order: authentication → size → bounce → recipient → duplicate → daily limit → too large →
 * Gmail confirmation (before the Pro gate, so the Gmail setup can always be finished) → Pro gate → import.
 */
export async function handleInboundEmail(req: Request, deps: InboundDeps): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method" }, 405);
  const now = deps.now?.() ?? new Date();
  const unauthorized = (challenge: boolean) => {
    const res = json({ error: "unauthorized" }, 401);
    // The challenge lets an HTTP client that only sends URL credentials after a 401 (rather than
    // preemptively) retry with Basic auth. It names no secret.
    if (challenge) res.headers.set("www-authenticate", 'Basic realm="inbound-email", charset="UTF-8"');
    return res;
  };

  // A signed request (the Cloudflare worker) is verified over the exact body bytes, so the body is read
  // first, never more than the cap. Everything else uses the shared secret as before (Postmark, adapters).
  const signed = claimsSignature(req.headers);
  let buf: Uint8Array | null = null;
  if (signed) {
    const workerKey = deps.workerSigningSecret;
    if (!workerKey || !/^[a-f0-9]{64}$/i.test(workerKey) ||
      (deps.secret && safeEqual(workerKey.toLowerCase(), deps.secret.toLowerCase()))) return json({ error: "not_configured" }, 503);
    buf = await readBodyCapped(req, MAX_REQUEST_BYTES).catch(() => new Uint8Array());
    // too long to verify: nothing was checked, so it is an authentication failure, not an "ignored"
    if (buf === null) return unauthorized(false);
    if (!(await verifyInboundSignature(req.headers, buf, workerKey, now))) return unauthorized(false);
  } else {
    if (!deps.secret) return json({ error: "not_configured" }, 503);
    if (!inboundAuthorized(req.headers, deps.secret)) return unauthorized(true);
  }

  let raw: unknown;
  try {
    if (buf === null) {
      const declared = Number(req.headers.get("content-length") ?? "0");
      if (declared > MAX_REQUEST_BYTES) return json({ ok: true, status: "ignored", reason: "too_large" });
      buf = await readBodyCapped(req, MAX_REQUEST_BYTES);
      if (buf === null) return json({ ok: true, status: "ignored", reason: "too_large" });
    }
    raw = JSON.parse(new TextDecoder().decode(buf));
  } catch {
    return json({ error: "bad_input", message: "JSON body required" }, 400);
  }
  const email = parseInboundEmail(raw);
  if (!email) return json({ error: "bad_input", message: "to required" }, 400);
  const source: InboundSource = signed && (req.headers.get(SOURCE_HEADER) ?? "").trim().toLowerCase() === "cloudflare"
    ? "cloudflare"
    : isPostmarkInbound(raw)
    ? "postmark"
    : "other";

  // Bounces and auto-replies: nothing to import, nothing to record.
  if (isBounce(email.meta?.envelopeFrom ?? null, email.from, email.subject)) {
    return json({ ok: true, status: "ignored", reason: "bounce" });
  }

  // The HTTP credential authenticates the adapter, not the original SMTP sender. Only the receiving-MX
  // worker can attest DMARC alignment, and the proof must be inside its verified HMAC payload.
  // Legacy Basic/shared-secret adapters remain authenticated but cannot bypass this sender boundary.
  if (source !== "cloudflare" || !signed || !validSenderAttestation(raw, email.from)) {
    return json({ error: "sender_unverified" }, 403);
  }

  const token = normaliseInboxToken(email.token) ?? extractInboxToken(email.to);
  const user = token ? await deps.findUser(token) : null;
  if (!user) return json({ ok: true, status: "ignored", reason: "unknown_recipient" });

  const hash = await messageHash(email);
  const base = {
    userId: user.userId,
    fromDomain: fromDomain(email.from),
    subjectHash: email.subject ? await sha256Hex(email.subject) : null,
    messageHash: hash,
    source,
  };
  const record = async (row: Pick<EmailImportRow, "status" | "flightsAdded" | "error" | "parser">) => {
    try {
      await deps.record({ ...base, ...row });
      return true;
    } catch (e) {
      deps.log("inbound-email record failed", { userId: user.userId, error: e instanceof Error ? e.name : "error" });
      return false;
    }
  };

  const unavailable = () => {
    const response = json({ error: "temporarily_unavailable" }, 503);
    response.headers.set("retry-after", "60");
    return response;
  };
  let leaseId: string | null = null;
  if (deps.admission) {
    try {
      const admission = await deps.admission.claim(user.userId, hash);
      if (admission.outcome === "in_progress" || admission.outcome === "recovery_exhausted") return unavailable();
      if (admission.outcome === "duplicate") return json({ ok: true, status: "duplicate" });
      if (admission.outcome === "sender_rate") return json({ ok: true, status: "ignored", reason: "sender_rate" });
      leaseId = admission.leaseId;
    } catch {
      deps.log("inbound-email admission unavailable", { userId: user.userId });
      return unavailable();
    }
  }

  // Legacy adapters also fail closed if their protection storage is unavailable.
  if (!deps.admission && hash && deps.seenMessage) {
    try {
      const since = new Date(now.getTime() - DUPLICATE_WINDOW_DAYS * 86_400_000).toISOString();
      if (await deps.seenMessage(user.userId, hash, since)) return json({ ok: true, status: "duplicate" });
    } catch (e) {
      deps.log("inbound-email duplicate check failed", { userId: user.userId, error: e instanceof Error ? e.name : "error" });
      return unavailable();
    }
  }

  // Daily limit per user. The first email over the limit is recorded (so the app can show it); the flood
  // after it is not, and nothing over the limit is parsed.
  if (!deps.admission && deps.countToday) {
    let today = 0;
    try {
      today = await deps.countToday(user.userId);
    } catch (e) {
      deps.log("inbound-email count failed", { userId: user.userId, error: e instanceof Error ? e.name : "error" });
      return unavailable();
    }
    if (today >= MAX_EMAILS_PER_DAY) {
      if (today === MAX_EMAILS_PER_DAY && !(await record({ status: "error", flightsAdded: 0, error: "sender_rate", parser: null }))) return unavailable();
      deps.log("inbound-email", { userId: user.userId, status: "ignored", error: "sender_rate", from: base.fromDomain });
      return json({ ok: true, status: "ignored", reason: "sender_rate" });
    }
  }

  let outcome: ImportOutcome;
  let confirmation = false;
  if (emailSizeBytes(email) > MAX_EMAIL_BYTES) {
    outcome = { status: "error", flightsAdded: 0, error: "too_large", flightIds: [] };
  } else {
    // Gmail's "confirm forwarding" email: handled for every user, Pro or not.
    const gmail = deps.storeConfirmation ? detectGmailConfirmation(email) : null;
    if (gmail && deps.storeConfirmation) {
      confirmation = true;
      try {
        await deps.storeConfirmation(user.userId, gmail);
        outcome = { status: "no_flights", flightsAdded: 0, error: "gmail_confirmation", flightIds: [] };
      } catch (e) {
        deps.log("inbound-email confirmation failed", { userId: user.userId, error: e instanceof Error ? e.name : "error" });
        outcome = { status: "error", flightsAdded: 0, error: "internal", flightIds: [] };
        confirmation = false;
      }
    } else if (!user.isPro) {
      outcome = { status: "not_pro", flightsAdded: 0, error: null, flightIds: [] };
    } else {
      try {
        outcome = await importEmail(deps, user, email);
      } catch (e) {
        deps.log("inbound-email failed", { userId: user.userId, error: e instanceof Error ? e.name : "error" });
        outcome = { status: "error", flightsAdded: 0, error: "internal", flightIds: [] };
      }
    }
  }

  const recorded = await record({
    status: outcome.status,
    flightsAdded: outcome.flightsAdded,
    error: outcome.error,
    parser: outcome.parser ?? null,
  });
  if (outcome.flightsAdded > 0) await deps.notify(user, outcome.flightsAdded, outcome.flightIds[0] ?? null);
  // A transport success makes the delivery worker stop. Only terminal/user-input outcomes may ACK;
  // temporary provider/database failures must retry even when we managed to retain an error history row.
  const retryable = !recorded ||
    ["internal", "parse_provider_error", "search_provider_error", "search_provider_budget"].includes(outcome.error ?? "");
  if (leaseId && deps.admission) {
    try {
      await deps.admission.finish(leaseId, retryable);
    } catch {
      // Leave the lease in place: immediate replay must not duplicate in-flight effects.
      deps.log("inbound-email completion unavailable", { userId: user.userId });
      return unavailable();
    }
  }
  deps.log("inbound-email", {
    userId: user.userId,
    status: confirmation ? "confirmation" : outcome.status,
    added: outcome.flightsAdded,
    error: outcome.error,
    from: base.fromDomain,
    parser: outcome.parser ?? null,
    source,
  });
  if (retryable) return unavailable();
  if (confirmation) return json({ ok: true, status: "confirmation" });
  return json({ ok: true, status: outcome.status, flights_added: outcome.flightsAdded });
}

/** Pushes the import notice to every device of the user with notifications on. */
export async function sendImportPush(
  devices: { id: string; fcm_token: string }[],
  user: InboundUser,
  count: number,
  firstFlightId: string | null,
  send: (m: FcmMessage) => Promise<PushResult>,
): Promise<{ deviceId: string; token: string; result: PushResult }[]> {
  const out: { deviceId: string; token: string; result: PushResult }[] = [];
  for (const d of devices) {
    let result: PushResult;
    try {
      result = await send(buildImportMessage(d.fcm_token, count, firstFlightId, user.alertLanguage));
    } catch (e) {
      result = { ok: false, error: e instanceof Error ? e.message : "error" };
    }
    out.push({ deviceId: d.id, token: d.fcm_token, result });
  }
  return out;
}
