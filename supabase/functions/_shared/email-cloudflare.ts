// The Cloudflare Email Worker → inbound-email wire format (docs/LAUNCH_CORE_SPEC.md C.4).
//
// The worker (cloudflare/email-worker) receives mail for trips+<token>@in.flightnudge.com and POSTs it
// as JSON with three headers:
//   x-inbound-source:    cloudflare
//   x-inbound-timestamp: Unix seconds
//   x-inbound-signature: "v1=" + hex(HMAC-SHA256(key = INBOUND_EMAIL_WORKER_SIGNING_SECRET, message = timestamp + "." + rawBody))
// rawBody is the exact bytes sent. A valid signature is sufficient (no x-inbound-secret needed); the secret
// itself never travels.
//
// Test vector both sides reproduce: secret "test-secret-do-not-use", timestamp "1796212800", body
// {"v":1,"to":"trips+abcdefghjk@in.flightnudge.com"} →
// v1=0cfb196027b6f6912d91eef8519b1887344d9002d0210fc6cd3d4cdc23795f14
import { safeEqual } from "./http.ts";

export const SIGNATURE_HEADER = "x-inbound-signature";
export const TIMESTAMP_HEADER = "x-inbound-timestamp";
export const SOURCE_HEADER = "x-inbound-source";
/** A signed request is accepted this many seconds either side of now. */
export const SIGNATURE_TOLERANCE_S = 300;

const enc = new TextEncoder();

/** "v1=<hex>" for the given secret, timestamp and exact body bytes. */
export async function signInbound(secret: string, timestamp: string, rawBody: Uint8Array | string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const body = typeof rawBody === "string" ? enc.encode(rawBody) : rawBody;
  const prefix = enc.encode(`${timestamp}.`);
  const message = new Uint8Array(prefix.length + body.length);
  message.set(prefix, 0);
  message.set(body, prefix.length);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, message));
  return "v1=" + [...mac].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** True when the request says it is signed (or says it comes from the worker, which always signs). */
export function claimsSignature(headers: Headers): boolean {
  return headers.get(SIGNATURE_HEADER) !== null || (headers.get(SOURCE_HEADER) ?? "").trim().toLowerCase() === "cloudflare";
}

/**
 * Verifies a signed request: a timestamp within ±300 s of `now` and a constant-time match of the HMAC over
 * the raw body bytes. A request that names the source "cloudflare" without a signature is refused.
 */
export async function verifyInboundSignature(
  headers: Headers,
  rawBody: Uint8Array,
  secret: string,
  now: Date = new Date(),
): Promise<boolean> {
  const signature = (headers.get(SIGNATURE_HEADER) ?? "").trim();
  const timestamp = (headers.get(TIMESTAMP_HEADER) ?? "").trim();
  if (!secret || !/^v1=[0-9a-f]{64}$/.test(signature) || !/^\d{9,11}$/.test(timestamp)) return false;
  const skew = Math.abs(Math.floor(now.getTime() / 1000) - Number(timestamp));
  if (!Number.isFinite(skew) || skew > SIGNATURE_TOLERANCE_S) return false;
  return safeEqual(signature, await signInbound(secret, timestamp, rawBody));
}

/** The worker's additions to the provider-neutral body (all optional, ignored when absent). */
export interface InboundMeta {
  /** SMTP envelope sender; "" for a bounce; null when the provider does not tell. */
  envelopeFrom: string | null;
  messageId: string | null;
  date: string | null;
  truncated: boolean;
  attachmentsDropped: number;
}

const str = (v: unknown): string | null => (typeof v === "string" ? v : null);

export function parseInboundMeta(raw: unknown): InboundMeta {
  const o = raw && typeof raw === "object" && !Array.isArray(raw) ? raw as Record<string, unknown> : {};
  const dropped = typeof o.attachments_dropped === "number" && o.attachments_dropped > 0 ? Math.floor(o.attachments_dropped) : 0;
  return {
    envelopeFrom: str(o.envelope_from),
    messageId: str(o.message_id)?.trim().slice(0, 998) || null,
    date: str(o.date)?.trim().slice(0, 100) || null,
    truncated: o.truncated === true,
    attachmentsDropped: dropped,
  };
}

/** Reads at most `max` bytes of a request body; null when it is longer. */
export async function readBodyCapped(req: Request, max: number): Promise<Uint8Array | null> {
  if (!req.body) return new Uint8Array();
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.length;
    if (total > max) {
      await reader.cancel().catch(() => {});
      return null;
    }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let o = 0;
  for (const c of chunks) {
    out.set(c, o);
    o += c.length;
  }
  return out;
}

const BOUNCE_SUBJECT = /^\s*(?:undeliverable|delivery status notification|automatic reply|out of office)/i;
const BOUNCE_LOCAL = /^(?:mailer-daemon|postmaster)@/i;

/**
 * Bounces and auto-replies (C.5 rule 1): an empty envelope sender, mailer-daemon@ / postmaster@ as the
 * envelope or header sender, or a subject that starts with "Undeliverable", "Delivery Status Notification",
 * "Automatic reply" or "Out of office".
 */
export function isBounce(envelopeFrom: string | null, from: string, subject: string): boolean {
  if (envelopeFrom !== null && envelopeFrom.trim().replace(/^<|>$/g, "") === "") return true;
  const bare = (v: string) => (/<([^<>]*)>/.exec(v)?.[1] ?? v).trim();
  if (envelopeFrom !== null && BOUNCE_LOCAL.test(bare(envelopeFrom))) return true;
  if (BOUNCE_LOCAL.test(bare(from))) return true;
  return BOUNCE_SUBJECT.test(subject);
}
