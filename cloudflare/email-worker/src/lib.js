// Pure helpers of the FlightNudge email worker (docs/LAUNCH_CORE_SPEC.md C.3 and C.4).
//
// Everything here runs the same in Cloudflare Workers and in Node 22 (tests): only Web APIs are used
// (TextEncoder, crypto.subtle, btoa, AbortSignal, fetch passed in). Nothing here logs addresses, subjects
// or bodies; `handleEmail` logs the status, sizes and a 6-character prefix of the token's SHA-256 only.

import { attestCloudflareSender, senderAddress } from "../../../supabase/functions/_shared/sender-auth.js";

/** The inbox token: 10 characters, lower-case letters and digits without 0, 1, i, l, o. */
export const TOKEN_RE = /^[a-hjkmnp-z2-9]{10}$/;

export const DEFAULT_MAX_RAW_BYTES = 5_242_880;

/** Caps of C.3 step 4. */
export const LIMITS = Object.freeze({
  subjectChars: 500,
  textChars: 200_000,
  htmlChars: 400_000,
  maxAttachments: 3,
  maxAttachmentBytes: 2_000_000,
  maxJsonBytes: 6_000_000,
});

/** Delays before the second and third attempt (C.3 step 5). */
export const RETRY_DELAYS_MS = Object.freeze([1_000, 4_000]);
export const REQUEST_TIMEOUT_MS = 10_000;

export const REJECT_UNKNOWN = "Unknown address";
export const REJECT_TOO_LARGE = "Message too large. Please forward the booking email without large attachments.";
export const REJECT_TEMPORARY = "Temporary problem. Please forward the email again in a few minutes.";
export const REJECT_SENDER = "Sender authentication failed. Please forward the booking from your own authenticated email account.";

const enc = new TextEncoder();

/**
 * The inbox token of an envelope recipient, or null. The address must be exactly
 * `trips+<token>@<domain>` (compared lower-cased); anything else is unknown.
 * @param {unknown} to the envelope recipient (`message.to`)
 * @param {string} domain the inbound domain, e.g. "in.flightnudge.com"
 * @returns {string | null}
 */
export function parseRecipient(to, domain) {
  if (typeof to !== "string" || typeof domain !== "string" || domain.trim() === "") return null;
  const addr = to.trim().toLowerCase();
  const dom = domain.trim().toLowerCase();
  const at = addr.lastIndexOf("@");
  if (at < 0 || addr.slice(at + 1) !== dom) return null;
  const local = addr.slice(0, at);
  if (!local.startsWith("trips+")) return null;
  const token = local.slice("trips+".length);
  return TOKEN_RE.test(token) ? token : null;
}

/**
 * True for an envelope sender we never forward: empty (a bounce, "<>"), or a local part of
 * `mailer-daemon` / `postmaster`.
 * @param {unknown} from the envelope sender (`message.from`)
 */
export function isBounceSender(from) {
  if (typeof from !== "string") return true;
  const addr = from.trim().replace(/^<|>$/g, "").trim().toLowerCase();
  if (addr === "") return true;
  const at = addr.lastIndexOf("@");
  const local = at < 0 ? addr : addr.slice(0, at);
  return local === "mailer-daemon" || local === "postmaster";
}

/**
 * `MAX_RAW_BYTES` from the environment, else the default. Only a positive integer counts.
 * @param {unknown} value
 */
export function maxRawBytes(value) {
  const n = typeof value === "number" ? value : typeof value === "string" && /^\d{1,12}$/.test(value.trim()) ? Number(value.trim()) : NaN;
  return Number.isSafeInteger(n) && n > 0 ? n : DEFAULT_MAX_RAW_BYTES;
}

/**
 * Cuts a string to at most `max` UTF-16 code units without leaving half a surrogate pair.
 * @param {unknown} value
 * @param {number} max
 * @returns {{ value: string, cut: boolean }}
 */
export function cap(value, max) {
  const s = typeof value === "string" ? value : "";
  if (s.length <= max) return { value: s, cut: false };
  let out = s.slice(0, max);
  const last = out.charCodeAt(out.length - 1);
  if (last >= 0xd800 && last <= 0xdbff) out = out.slice(0, -1);
  return { value: out, cut: true };
}

/**
 * "Name <address>" or "address" for a postal-mime address; "" when there is none.
 * @param {any} addr
 */
export function formatAddress(addr) {
  if (!addr || typeof addr !== "object") return "";
  const box = typeof addr.address === "string" ? addr : Array.isArray(addr.group) ? addr.group[0] : null;
  if (!box || typeof box.address !== "string") return "";
  const name = typeof box.name === "string" ? box.name.replace(/[\r\n<>"]/g, " ").replace(/\s+/g, " ").trim() : "";
  return name ? `${name} <${box.address}>` : box.address;
}

/**
 * The message date as "YYYY-MM-DDTHH:MM:SSZ", or null when it does not parse.
 * @param {unknown} value
 */
export function normaliseDate(value) {
  if (typeof value !== "string" || value.trim() === "") return null;
  const t = Date.parse(value);
  if (!Number.isFinite(t)) return null;
  return new Date(t).toISOString().replace(/\.\d{3}Z$/, "Z");
}

/**
 * Byte length of an attachment's content (ArrayBuffer, typed array or string).
 * @param {unknown} content
 */
export function byteLength(content) {
  if (content instanceof ArrayBuffer) return content.byteLength;
  if (ArrayBuffer.isView(content)) return content.byteLength;
  if (typeof content === "string") return enc.encode(content).length;
  return 0;
}

/** @param {unknown} content @returns {Uint8Array} */
function toBytes(content) {
  if (content instanceof ArrayBuffer) return new Uint8Array(content);
  if (ArrayBuffer.isView(content)) return new Uint8Array(content.buffer, content.byteOffset, content.byteLength);
  if (typeof content === "string") return enc.encode(content);
  return new Uint8Array();
}

/**
 * Standard base64 of some bytes (chunked, so large files do not overflow the argument list).
 * @param {Uint8Array} bytes
 */
export function toBase64(bytes) {
  let out = "";
  const CHUNK = 0x6000; // a multiple of 3, so chunks concatenate into one valid base64 string
  for (let i = 0; i < bytes.length; i += CHUNK) {
    out += btoa(String.fromCharCode.apply(null, /** @type {any} */ (bytes.subarray(i, i + CHUNK))));
  }
  return out;
}

/**
 * True for a PDF: content type `application/pdf` or a file name ending in `.pdf`.
 * @param {any} a a postal-mime attachment
 */
export function isPdf(a) {
  const type = typeof a?.mimeType === "string" ? a.mimeType.toLowerCase().split(";")[0].trim() : "";
  const name = typeof a?.filename === "string" ? a.filename.trim().toLowerCase() : "";
  return type === "application/pdf" || name.endsWith(".pdf");
}

/**
 * Keeps at most `maxAttachments` PDFs of at most `maxAttachmentBytes` each, in message order; everything
 * else is counted as dropped.
 * @param {any[]} attachments postal-mime attachments
 * @param {typeof LIMITS} [limits]
 * @returns {{ kept: { filename: string, content_type: string, content_base64: string }[], dropped: number }}
 */
export function selectAttachments(attachments, limits = LIMITS) {
  const kept = [];
  let dropped = 0;
  for (const a of Array.isArray(attachments) ? attachments : []) {
    if (!isPdf(a) || kept.length >= limits.maxAttachments || byteLength(a.content) > limits.maxAttachmentBytes || byteLength(a.content) === 0) {
      dropped += 1;
      continue;
    }
    const filename = cap(typeof a.filename === "string" && a.filename.trim() ? a.filename.trim() : "attachment.pdf", 200).value;
    kept.push({ filename, content_type: "application/pdf", content_base64: toBase64(toBytes(a.content)) });
  }
  return { kept, dropped };
}

/**
 * The C.4 body for one email.
 * @param {{ to: string, token: string, envelopeFrom: string, email: any, senderAuth?: object | null }} input
 *   `to` the envelope recipient, `token` its +tag, `email` the postal-mime result
 * @param {typeof LIMITS} [limits]
 */
export function buildPayload({ to, token, envelopeFrom, email, senderAuth = null }, limits = LIMITS) {
  const e = email && typeof email === "object" ? email : {};
  const subject = cap(e.subject, limits.subjectChars);
  const text = cap(e.text, limits.textChars);
  const html = cap(e.html, limits.htmlChars);
  const { kept, dropped } = selectAttachments(e.attachments, limits);
  return {
    v: 1,
    sender_auth: senderAuth,
    sender_address: senderAddress(e.from?.address),
    to: String(to).trim().toLowerCase(),
    token,
    envelope_from: typeof envelopeFrom === "string" ? envelopeFrom.trim() : "",
    from: formatAddress(e.from),
    subject: subject.value,
    message_id: typeof e.messageId === "string" && e.messageId.trim() ? e.messageId.trim().slice(0, 998) : null,
    date: normaliseDate(e.date),
    text: text.value,
    html: html.value,
    truncated: subject.cut || text.cut || html.cut,
    attachments: kept,
    attachments_dropped: dropped,
  };
}

/**
 * Serialises the payload, dropping attachments (largest first) and then the HTML until the JSON is at most
 * `maxJsonBytes` bytes. Returns the exact body to sign and send.
 * @param {ReturnType<typeof buildPayload>} payload
 * @param {number} [maxJsonBytes]
 * @returns {{ body: string, bytes: number, payload: ReturnType<typeof buildPayload> }}
 */
export function fitPayload(payload, maxJsonBytes = LIMITS.maxJsonBytes) {
  const p = { ...payload, attachments: [...payload.attachments] };
  let body = JSON.stringify(p);
  let bytes = enc.encode(body).length;
  while (bytes > maxJsonBytes && p.attachments.length > 0) {
    let largest = 0;
    for (let i = 1; i < p.attachments.length; i++) {
      if (p.attachments[i].content_base64.length > p.attachments[largest].content_base64.length) largest = i;
    }
    p.attachments.splice(largest, 1);
    p.attachments_dropped += 1;
    body = JSON.stringify(p);
    bytes = enc.encode(body).length;
  }
  if (bytes > maxJsonBytes && p.html) {
    p.html = "";
    p.truncated = true;
    body = JSON.stringify(p);
    bytes = enc.encode(body).length;
  }
  return { body, bytes, payload: p };
}

/**
 * "v1=" + hex(HMAC-SHA256(key = secret, message = timestamp + "." + body)).
 * @param {string} secret
 * @param {string} timestamp Unix seconds, decimal
 * @param {string | Uint8Array} body the exact bytes sent
 */
export async function sign(secret, timestamp, body) {
  const key = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const raw = typeof body === "string" ? enc.encode(body) : body;
  const prefix = enc.encode(`${timestamp}.`);
  const message = new Uint8Array(prefix.length + raw.length);
  message.set(prefix, 0);
  message.set(raw, prefix.length);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, message));
  return "v1=" + Array.from(mac, (b) => b.toString(16).padStart(2, "0")).join("");
}

/**
 * The headers of one signed request.
 * @param {string} secret
 * @param {string} body
 * @param {number} nowMs
 */
export async function signedHeaders(secret, body, nowMs) {
  const timestamp = String(Math.floor(nowMs / 1000));
  return {
    "content-type": "application/json",
    "x-inbound-source": "cloudflare",
    "x-inbound-timestamp": timestamp,
    "x-inbound-signature": await sign(secret, timestamp, body),
  };
}

/**
 * What to do after one attempt: `done` (2xx), `drop` (a retry cannot help: 400, 401 and every other 4xx
 * except 401, 403, 408 and 429), `retry` (credential/proof mismatch, throttling, 5xx, network error or timeout = `null`).
 * @param {number | null} status
 * @returns {"done" | "drop" | "retry"}
 */
export function retryDecision(status) {
  if (status === null || status === undefined) return "retry";
  if (status >= 200 && status < 300) return "done";
  if (status === 401 || status === 403 || status === 429 || status === 408 || status >= 500) return "retry";
  return "drop";
}

/**
 * First six hex characters of the token's SHA-256: enough to match log lines, useless to send mail.
 * @param {string} token
 */
export async function tokenRef(token) {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(token)));
  return Array.from(digest.slice(0, 3), (b) => b.toString(16).padStart(2, "0")).join("");
}

/**
 * POSTs the body with a fresh signature per attempt, at most 1 + RETRY_DELAYS_MS.length attempts.
 * @param {{ url: string, secret: string, body: string, fetch: typeof fetch, sleep?: (ms: number) => Promise<void>,
 *           now?: () => number, timeoutMs?: number, delays?: readonly number[] }} opts
 * @returns {Promise<{ outcome: "delivered" | "dropped" | "failed", status: number | null, attempts: number }>}
 */
export async function deliver(opts) {
  const sleep = opts.sleep ?? ((ms) => new Promise((r) => setTimeout(r, ms)));
  const now = opts.now ?? Date.now;
  const delays = opts.delays ?? RETRY_DELAYS_MS;
  const timeoutMs = opts.timeoutMs ?? REQUEST_TIMEOUT_MS;
  let status = null;
  for (let attempt = 0; attempt <= delays.length; attempt++) {
    if (attempt > 0) await sleep(delays[attempt - 1]);
    status = null;
    try {
      const res = await opts.fetch(opts.url, {
        method: "POST",
        headers: await signedHeaders(opts.secret, opts.body, now()),
        body: opts.body,
        signal: AbortSignal.timeout(timeoutMs),
      });
      status = res.status;
      // the body is not needed; release the connection (never let this change the outcome)
      try {
        await res.body?.cancel();
      } catch {
        // ignored
      }
    } catch {
      status = null;
    }
    const decision = retryDecision(status);
    if (decision === "done") return { outcome: "delivered", status, attempts: attempt + 1 };
    if (decision === "drop") return { outcome: "dropped", status, attempts: attempt + 1 };
  }
  return { outcome: "failed", status, attempts: delays.length + 1 };
}

/**
 * The whole `email()` flow with its effects injected, so it is tested without Cloudflare or a network.
 * @param {{ from: string, to: string, rawSize: number, raw: unknown, setReject(reason: string): void }} message
 * @param {{ INBOUND_DOMAIN?: string, INBOUND_URL?: string, MAX_RAW_BYTES?: string, INBOUND_EMAIL_WORKER_SIGNING_SECRET?: string }} env
 * @param {{ parse: (raw: unknown) => Promise<any>, fetch: typeof fetch, log?: (entry: object) => void,
 *           sleep?: (ms: number) => Promise<void>, now?: () => number }} deps
 * @returns {Promise<string>} what happened, for tests and the log line
 */
export async function handleEmail(message, env, deps) {
  const log = deps.log ?? ((entry) => console.log(JSON.stringify(entry)));
  const token = parseRecipient(message.to, env.INBOUND_DOMAIN ?? "");
  if (!token) {
    message.setReject(REJECT_UNKNOWN);
    log({ event: "rejected", reason: "unknown_address" });
    return "rejected_unknown";
  }
  const ref = await tokenRef(token);
  const rawSize = Number(message.rawSize) || 0;
  if (rawSize > maxRawBytes(env.MAX_RAW_BYTES)) {
    message.setReject(REJECT_TOO_LARGE);
    log({ event: "rejected", reason: "too_large", token: ref, raw_bytes: rawSize });
    return "rejected_too_large";
  }
  if (isBounceSender(message.from)) {
    log({ event: "dropped", reason: "bounce", token: ref, raw_bytes: rawSize });
    return "dropped_bounce";
  }
  const url = typeof env.INBOUND_URL === "string" ? env.INBOUND_URL.trim() : "";
  const secret = typeof env.INBOUND_EMAIL_WORKER_SIGNING_SECRET === "string" ? env.INBOUND_EMAIL_WORKER_SIGNING_SECRET : "";
  if (!url.startsWith("https://") || url.includes("<") || !/^[a-f0-9]{64}$/i.test(secret)) {
    // not deployed correctly yet: tell the sender to try later rather than losing the mail silently
    log({ event: "deferred", reason: "not_configured", token: ref });
    throw new Error("Inbound email temporarily unavailable");
  }
  let email;
  try {
    email = await deps.parse(message.raw);
  } catch {
    log({ event: "dropped", reason: "unparseable", token: ref, raw_bytes: rawSize });
    return "dropped_unparseable";
  }
  const sender = attestCloudflareSender(email);
  if (sender.status === "unavailable") {
    log({ event: "deferred", reason: "sender_authentication_unavailable", token: ref });
    throw new Error("Sender authentication temporarily unavailable");
  }
  if (sender.status !== "verified") {
    message.setReject(REJECT_SENDER);
    log({ event: "rejected", reason: "sender_authentication_failed", token: ref });
    return "rejected_sender";
  }
  const built = buildPayload({ to: message.to, token, envelopeFrom: message.from, email, senderAuth: sender.proof });
  const { body, bytes, payload } = fitPayload(built);
  const result = await deliver({ url, secret, body, fetch: deps.fetch, sleep: deps.sleep, now: deps.now });
  const base = {
    token: ref,
    raw_bytes: rawSize,
    json_bytes: bytes,
    attachments: payload.attachments.length,
    attachments_dropped: payload.attachments_dropped,
    truncated: payload.truncated,
    status: result.status,
    attempts: result.attempts,
  };
  if (result.outcome === "failed") {
    log({ event: "deferred", reason: "backend_unavailable", ...base });
    throw new Error("Inbound email temporarily unavailable");
  }
  log({ event: result.outcome, ...base });
  return result.outcome;
}
