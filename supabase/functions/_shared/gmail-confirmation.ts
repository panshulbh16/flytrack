// Gmail forwarding confirmation (docs/LAUNCH_CORE_SPEC.md C.6). When a user adds their FlightNudge address as
// a forwarding address, Gmail sends that address an email with a link and a code. We keep the link, the code
// and a masked form of the Gmail account so the app can show them; nothing else of the email is kept.
// Pure: no network, no logging. The check never depends on the subject's language.
import { decodeEntities } from "./email.ts";

export interface GmailConfirmation {
  /** https://mail.google.com/mail/… or https://mail-settings.google.com/mail/… */
  link: string;
  /** The 6 to 12 digit confirmation code, or null. */
  code: string | null;
  /** The Gmail account that asked, masked ("as•••@example.com"), or null. */
  account: string | null;
}

export const GMAIL_FORWARDING_SENDER = "forwarding-noreply@google.com";
const LINK_RE = /https:\/\/(?:mail|mail-settings)\.google\.com\/mail\/[^\s"'<>]{10,600}/g;
/** What the database accepts (forwarding_confirmations.link). */
export const GMAIL_LINK_PREFIX = /^https:\/\/(mail|mail-settings)\.google\.com\/mail\//;

/** The bare address of a From header, lower-cased ("Gmail Team <a@b.c>" → "a@b.c"). */
export function fromAddress(from: string): string {
  const inner = /<([^<>]+)>/.exec(from)?.[1] ?? from;
  return inner.trim().toLowerCase();
}

/** "asha.example@example.com" → "as•••@example.com". Null when it is not an address. */
export function maskAccount(address: string): string | null {
  const m = /^([^\s@<>]+)@([A-Za-z0-9.-]+\.[A-Za-z]{2,})$/.exec(address.trim().replace(/[.,;:)>\]]+$/, ""));
  if (!m) return null;
  return `${m[1].slice(0, 2)}•••@${m[2].toLowerCase()}`;
}

/**
 * The confirmation in a Gmail forwarding email, or null when the email is not one: the sender must be
 * exactly forwarding-noreply@google.com AND the body must carry a mail.google.com / mail-settings.google.com
 * link. A link on any other host is never returned.
 */
export function detectGmailConfirmation(
  email: { from: string; subject: string; text: string; html?: string },
): GmailConfirmation | null {
  if (fromAddress(email.from ?? "") !== GMAIL_FORWARDING_SENDER) return null;
  const body = `${email.text ?? ""}\n${decodeEntities(email.html ?? "")}`;
  const links = [...body.matchAll(LINK_RE)].map((m) => m[0].replace(/[.,;:!?)\]]+$/, ""))
    .filter((l) => GMAIL_LINK_PREFIX.test(l) && l.length <= 700);
  if (!links.length) return null;
  // the "confirm" link (vf-) or the "cancel" link (uf-) carry the request; prefer the first of those
  const link = links.find((l) => /^https:\/\/[^/]+\/mail\/[vu]f-/.test(l)) ?? links[0];

  const plain = body.replace(/<[^>]*>/g, " ");
  const subject = email.subject ?? "";
  const code = /confirmation code\D{0,20}?(\d{6,12})(?!\d)/i.exec(plain)?.[1] ?? /\(#(\d{6,12})\)/.exec(subject)?.[1] ?? null;

  const ADDR = "([^\\s@<>()\"']+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,})";
  const address = new RegExp(`Receive Mail from\\s+<?${ADDR}`, "i").exec(subject)?.[1] ??
    new RegExp(`^\\s*<?${ADDR}>? has requested`, "im").exec(plain)?.[1] ??
    new RegExp(`\\bfrom\\s+<?${ADDR}`, "i").exec(subject)?.[1] ??
    new RegExp(`\\ballow\\s+<?${ADDR}`, "i").exec(plain)?.[1] ?? null;
  return { link, code, account: address ? maskAccount(address) : null };
}
