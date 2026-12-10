// Sign in with Apple server side (docs/ACCOUNTS_RELEASE_SPEC.md A.7): store the user's Apple refresh token
// after an Apple link / sign-in (Edge Function apple-token), and revoke it when the account is deleted
// (delete-account), as App Store guideline 5.1.1(v) asks. A token that could not be revoked then is queued
// by the database (migration 49, apple_revocations) and retried hourly (Edge Function apple-revoke-retry).
//
// Secrets (Supabase function secrets; every part is skipped with a logged notice while they are missing):
//   APPLE_TEAM_ID, APPLE_KEY_ID, APPLE_SIGNIN_PRIVATE_KEY (the .p8 contents, real newlines or "\n"),
//   APPLE_BUNDLE_ID (default com.flightnudge.ios), APPLE_SERVICES_ID (optional, web sign-in only),
//   (LEGACY_BUNDLE_ID app.heygate.flytrack is always tried last, for the pre-rename build),
//   APPLE_TOKEN_KEY (32 bytes hex/base64: AES-256-GCM for the stored token; without it apple-token refuses
//   to store anything: a token is never stored in plain text. Rows stored in plain text before that rule
//   are still read and revoked as they are).
// Never logs a token, a code, an Apple response body or an account id (only the sha256 user_ref).
import { cors, json } from "./http.ts";
import { userRef } from "./delete-account.ts";
import type { TokenCipher } from "./tripit.ts";

export const APPLE_AUDIENCE = "https://appleid.apple.com";
export const APPLE_TOKEN_URL = "https://appleid.apple.com/auth/token";
export const APPLE_REVOKE_URL = "https://appleid.apple.com/auth/revoke";
export const DEFAULT_BUNDLE_ID = "com.flightnudge.ios";
/** The pre-rename iOS build's bundle id; its codes and tokens belong to this client. Drop once that build is gone. */
export const LEGACY_BUNDLE_ID = "app.heygate.flytrack";

export type FetchFn = typeof fetch;

export interface AppleConfig {
  teamId: string;
  keyId: string;
  privateKeyPem: string;
  /** The bundle id first (native sign-in), then the Services ID when set, then LEGACY_BUNDLE_ID. */
  clientIds: string[];
}

export class AppleError extends Error {
  constructor(readonly step: "exchange" | "revoke" | "key", readonly status: number | null) {
    super(`apple ${step} failed${status === null ? "" : ` (${status})`}`);
    this.name = "AppleError";
  }
}

/** Reads the configuration; null when any of the team id, key id or private key is missing. */
export function appleConfig(env: (name: string) => string | undefined): AppleConfig | null {
  const get = (n: string) => env(n)?.trim() ?? "";
  const teamId = get("APPLE_TEAM_ID");
  const keyId = get("APPLE_KEY_ID");
  const privateKeyPem = get("APPLE_SIGNIN_PRIVATE_KEY");
  if (!teamId || !keyId || !privateKeyPem) return null;
  const clientIds = [get("APPLE_BUNDLE_ID") || DEFAULT_BUNDLE_ID];
  const services = get("APPLE_SERVICES_ID");
  if (services && !clientIds.includes(services)) clientIds.push(services);
  if (!clientIds.includes(LEGACY_BUNDLE_ID)) clientIds.push(LEGACY_BUNDLE_ID);
  return { teamId, keyId, privateKeyPem, clientIds };
}

function b64url(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

const b64urlJson = (v: unknown) => b64url(new TextEncoder().encode(JSON.stringify(v)));

/** The DER bytes of a PKCS#8 PEM (Apple's .p8), with real or escaped ("\n") newlines. */
export function pemToDer(pem: string): Uint8Array<ArrayBuffer> {
  const body = pem
    .replace(/\\n/g, "\n")
    .replace(/-----BEGIN [A-Z ]+-----/g, "")
    .replace(/-----END [A-Z ]+-----/g, "")
    .replace(/\s+/g, "");
  const bin = atob(body);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/**
 * The client_secret Apple wants: an ES256 JWT signed with the Sign in with Apple key, valid 5 minutes.
 * WebCrypto's ECDSA signature is already the raw r‖s form JWS uses.
 */
export async function clientSecret(cfg: AppleConfig, clientId: string, nowSec: number): Promise<string> {
  let key: CryptoKey;
  try {
    key = await crypto.subtle.importKey(
      "pkcs8",
      pemToDer(cfg.privateKeyPem),
      { name: "ECDSA", namedCurve: "P-256" },
      false,
      [
        "sign",
      ],
    );
  } catch {
    throw new AppleError("key", null);
  }
  const header = b64urlJson({ alg: "ES256", kid: cfg.keyId });
  const claims = b64urlJson({ iss: cfg.teamId, iat: nowSec, exp: nowSec + 300, aud: APPLE_AUDIENCE, sub: clientId });
  const input = `${header}.${claims}`;
  const sig = new Uint8Array(
    await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(input)),
  );
  return `${input}.${b64url(sig)}`;
}

const nowSec = () => Math.floor(Date.now() / 1000);

async function postForm(url: string, form: Record<string, string>, fetchFn: FetchFn): Promise<Response> {
  return await fetchFn(url, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded", accept: "application/json" },
    body: new URLSearchParams(form).toString(),
    signal: AbortSignal.timeout(10_000),
  });
}

/** Exchanges the app's one-time authorization code for a refresh token. Throws on anything but 200. */
export async function exchangeCode(
  cfg: AppleConfig,
  clientId: string,
  code: string,
  fetchFn: FetchFn,
): Promise<string> {
  return (await exchangeCodeForTokens(cfg, clientId, code, fetchFn)).refreshToken;
}

/** The `sub` claim of an id_token Apple returned over TLS from /auth/token (no signature check needed). */
export function idTokenSubject(idToken: unknown): string | null {
  if (typeof idToken !== "string") return null;
  const part = idToken.split(".")[1];
  if (!part) return null;
  try {
    const bin = atob(part.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (part.length % 4)) % 4));
    const claims = JSON.parse(new TextDecoder().decode(Uint8Array.from(bin, (c) => c.charCodeAt(0))));
    return typeof claims?.sub === "string" && claims.sub ? claims.sub : null;
  } catch {
    return null;
  }
}

/** exchangeCode plus the Apple user id (`sub` of the returned id_token, null when Apple sent none). */
export async function exchangeCodeForTokens(
  cfg: AppleConfig,
  clientId: string,
  code: string,
  fetchFn: FetchFn,
): Promise<{ refreshToken: string; subject: string | null }> {
  const res = await postForm(APPLE_TOKEN_URL, {
    client_id: clientId,
    client_secret: await clientSecret(cfg, clientId, nowSec()),
    code,
    grant_type: "authorization_code",
  }, fetchFn);
  if (res.status !== 200) {
    await res.body?.cancel().catch(() => {});
    throw new AppleError("exchange", res.status);
  }
  let body: unknown;
  try {
    body = await res.json();
  } catch {
    throw new AppleError("exchange", res.status);
  }
  const token = (body as { refresh_token?: unknown } | null)?.refresh_token;
  if (typeof token !== "string" || !token) throw new AppleError("exchange", res.status);
  return { refreshToken: token, subject: idTokenSubject((body as { id_token?: unknown }).id_token) };
}

/** Revokes a refresh token at Apple. 200 = done; anything else throws. */
export async function revokeToken(
  cfg: AppleConfig,
  clientId: string,
  refreshToken: string,
  fetchFn: FetchFn,
): Promise<void> {
  const res = await postForm(APPLE_REVOKE_URL, {
    client_id: clientId,
    client_secret: await clientSecret(cfg, clientId, nowSec()),
    token: refreshToken,
    token_type_hint: "refresh_token",
  }, fetchFn);
  await res.body?.cancel().catch(() => {});
  if (res.status !== 200) throw new AppleError("revoke", res.status);
}

/** True when the user has a Sign in with Apple identity. */
export function hasApple(providers: readonly string[] | undefined | null): boolean {
  return (providers ?? []).includes("apple");
}

/**
 * The Apple user ids ("sub") of a supabase-js user's apple identities: identity_data.sub, and the identity's
 * provider id (`id` / `provider_id`). Empty when none is known.
 */
export function appleSubjectsOf(user: {
  identities?: { provider?: string | null; id?: unknown; provider_id?: unknown; identity_data?: unknown }[] | null;
}): string[] {
  const out = new Set<string>();
  for (const i of user.identities ?? []) {
    if (i?.provider !== "apple") continue;
    const data = (i.identity_data ?? {}) as Record<string, unknown>;
    for (const v of [data.sub, data.provider_id, i.provider_id, i.id]) if (typeof v === "string" && v) out.add(v);
  }
  return [...out].sort();
}

/** Providers of a supabase-js user: identities[].provider plus app_metadata.providers / provider. */
export function providersOf(user: {
  identities?: { provider?: string | null }[] | null;
  app_metadata?: Record<string, unknown> | null;
}): string[] {
  const out = new Set<string>();
  for (const i of user.identities ?? []) if (typeof i?.provider === "string") out.add(i.provider);
  const meta = user.app_metadata ?? {};
  if (Array.isArray(meta.providers)) { for (const p of meta.providers) if (typeof p === "string") out.add(p); }
  if (typeof meta.provider === "string") out.add(meta.provider);
  return [...out].sort();
}

const errName = (e: unknown) => (e instanceof Error ? e.name : "error");

// ---------- Edge Function apple-token ---------------------------------------------------------------------

export interface AppleTokenUser {
  id: string;
  providers: string[];
  /**
   * The Apple user ids of the account's apple identities (appleSubjectsOf). The code must belong to one of
   * them, checked against the `sub` of the id_token Apple returns with the refresh token. Fails closed: no
   * known subject, no `sub` from Apple, or another Apple ID → refused (a token already issued is revoked at
   * once), so an account can never hold, and on deletion revoke, someone else's Apple authorization.
   */
  appleSubjects?: string[];
}

export interface AppleTokenDeps {
  /** False when the service key is missing (→ 503 not_configured). */
  configured: boolean;
  /** The Sign in with Apple key; null while the secrets are not set (→ 200 stored: false). */
  apple: AppleConfig | null;
  getUser(jwt: string): Promise<AppleTokenUser | null>;
  /** APPLE_TOKEN_KEY; not `encrypted` (key missing or malformed) → 503 token_key_missing, nothing stored. */
  cipher: TokenCipher;
  fetch: FetchFn;
  /** Upsert apple_credentials (user_id, client_id, refresh_token as sealed). */
  store(userId: string, clientId: string, sealedToken: string): Promise<void>;
  log(msg: string, extra?: Record<string, unknown>): void;
}

function bearer(header: string | null): string {
  return (header ?? "").replace(/^Bearer\s+/i, "").trim();
}

export async function handleAppleToken(req: Request, deps: AppleTokenDeps): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method" }, 405);
  if (!deps.configured) return json({ error: "not_configured" }, 503);

  const jwt = bearer(req.headers.get("authorization"));
  let user: AppleTokenUser | null = null;
  if (jwt) {
    try {
      user = await deps.getUser(jwt);
    } catch {
      user = null;
    }
  }
  if (!user) return json({ error: "unauthorized" }, 401);

  let body: unknown;
  try {
    body = await req.json();
  } catch {
    return json({ error: "bad_input" }, 400);
  }
  const code = (body && typeof body === "object" && !Array.isArray(body))
    ? (body as Record<string, unknown>).authorization_code
    : undefined;
  if (typeof code !== "string" || !code.trim() || code.length > 2000) return json({ error: "bad_input" }, 400);
  if (!hasApple(user.providers)) return json({ error: "not_apple" }, 400);

  const ref = await userRef(user.id);
  if (!deps.apple) {
    deps.log("apple-token: skipped, Sign in with Apple key not configured", { user_ref: ref });
    return json({ ok: true, stored: false, reason: "not_configured" });
  }
  // Checked before the exchange, so no token is issued that could not be kept. The apps ignore the answer
  // (iOS AccountMergeService.storeAppleCode swallows every error; Android never calls apple-token).
  if (!deps.cipher.encrypted) {
    deps.log("apple-token: refused, APPLE_TOKEN_KEY not set (a token is never stored unencrypted)", { user_ref: ref });
    return json({ error: "token_key_missing" }, 503);
  }
  const known = user.appleSubjects ?? [];
  if (!known.length) {
    deps.log("apple-token: refused, the account's Apple ID is not known", { user_ref: ref });
    return json({ error: "apple_unverified" }, 409);
  }

  // A code is bound to the client that asked for it (new build: the bundle id; pre-rename build:
  // LEGACY_BUNDLE_ID), and the app does not say which, so try each client id until Apple accepts one. The
  // token is then stored, and later revoked, with that client id.
  let clientId = "";
  let refreshToken = "";
  let subject: string | null = null;
  let lastError: unknown = null;
  for (const id of deps.apple.clientIds) {
    try {
      ({ refreshToken, subject } = await exchangeCodeForTokens(deps.apple, id, code.trim(), deps.fetch));
      clientId = id;
      break;
    } catch (e) {
      lastError = e;
    }
  }
  if (!clientId) {
    deps.log("apple-token: exchange failed", {
      user_ref: ref,
      error: errName(lastError),
      status: lastError instanceof AppleError ? lastError.status : null,
    });
    return json({ error: "apple_exchange_failed" }, 502);
  }

  if (subject === null || !known.includes(subject)) {
    // Apple sent no Apple ID, or a code of another Apple ID: do not keep its token, and give it back to Apple
    await revokeToken(deps.apple, clientId, refreshToken, deps.fetch).catch(() => {});
    if (subject === null) {
      deps.log("apple-token: refused, Apple returned no Apple ID to compare", { user_ref: ref });
      return json({ error: "apple_unverified" }, 409);
    }
    deps.log("apple-token: refused, the code belongs to another Apple ID", { user_ref: ref });
    return json({ error: "apple_mismatch" }, 400);
  }

  try {
    await deps.store(user.id, clientId, await deps.cipher.seal(refreshToken));
  } catch (e) {
    deps.log("apple-token: store failed", { user_ref: ref, error: errName(e) });
    return json({ error: "store_failed" }, 500);
  }
  deps.log("apple-token: stored", { user_ref: ref });
  return json({ ok: true, stored: true });
}

// ---------- revocation in delete-account ------------------------------------------------------------------

export interface StoredAppleCredential {
  clientId: string;
  /** As stored: "v1:" sealed, or plain text for a row written before APPLE_TOKEN_KEY was required. */
  refreshToken: string;
}

export interface AppleRevokeDeps {
  apple: AppleConfig | null;
  /** The apple_credentials row of the user, or null. */
  load(userId: string): Promise<StoredAppleCredential | null>;
  /**
   * After Apple revoked it: deletes the row without queueing it (RPC apple_credential_revoked), only while it
   * still holds `storedToken`. Any other way the row goes, the auth delete's cascade included, queues it.
   */
  markRevoked(userId: string, storedToken: string): Promise<void>;
  cipher: TokenCipher;
  fetch: FetchFn;
  log(msg: string, extra?: Record<string, unknown>): void;
}

/** A short, id-free reason for logs and apple_revocations.last_error. */
function revokeError(e: unknown): string {
  if (e instanceof AppleError) return e.status === null ? `${e.step}` : `${e.step}_${e.status}`;
  return errName(e).slice(0, 40);
}

/**
 * delete-account's revokeIdentityTokens: whenever the user has a stored token (whatever the current
 * providers: a user who unlinked Apple keeps one), revoke it at Apple and delete the row as revoked.
 * When it cannot be revoked now (key not configured, token unreadable without APPLE_TOKEN_KEY, Apple
 * refused) it logs and leaves the row: the auth delete that follows cascades it into apple_revocations
 * (migration 49), and apple-revoke-retry tries again later. Only database errors propagate (delete-account
 * logs them and carries on; the cascade queues the token all the same).
 */
export function appleRevoker(deps: AppleRevokeDeps): (user: { id: string; providers?: string[] }) => Promise<void> {
  return async (user) => {
    const ref = await userRef(user.id);
    const row = await deps.load(user.id);
    if (!row) {
      if (hasApple(user.providers)) {
        deps.log("delete-account: Apple identity without a stored token", { user_ref: ref });
      }
      return;
    }
    if (!deps.apple) {
      deps.log("delete-account: Apple token queued for retry, Sign in with Apple key not configured", {
        user_ref: ref,
      });
      return;
    }
    let token: string;
    try {
      token = await deps.cipher.open(row.refreshToken);
    } catch (e) {
      deps.log("delete-account: Apple token queued for retry, stored token unreadable (APPLE_TOKEN_KEY?)", {
        user_ref: ref,
        error: errName(e),
      });
      return;
    }
    try {
      await revokeToken(deps.apple, row.clientId, token, deps.fetch);
    } catch (e) {
      deps.log("delete-account: revoke failed, Apple token queued for retry", { user_ref: ref, error: revokeError(e) });
      return;
    }
    await deps.markRevoked(user.id, row.refreshToken);
    deps.log("delete-account: Apple token revoked", { user_ref: ref });
  };
}

// ---------- retry of queued revocations (Edge Function apple-revoke-retry, hourly pg_cron) -----------------

/** Attempts per queued token before it is given up (with the backoff below: about 3 days). */
export const REVOKE_MAX_ATTEMPTS = 8;
/** A queued token older than this is given up whatever its attempts (a key may be missing for weeks). */
export const REVOKE_MAX_AGE_MS = 30 * 24 * 3600_000;
const HOUR_MS = 3600_000;

/** The delay before attempt n+1 after n failed attempts: 1 h, 2 h, 4 h ... capped at 24 h. */
export function revokeBackoffMs(attempts: number): number {
  return Math.min(24 * HOUR_MS, HOUR_MS * 2 ** Math.max(0, attempts - 1));
}

export interface QueuedRevocation {
  id: number;
  /** sha256 of the deleted account's id (the logs' user_ref), never the id. */
  userRef: string;
  clientId: string;
  refreshToken: string;
  attempts: number;
  createdAt: Date;
}

export interface AppleRetryDeps {
  apple: AppleConfig | null;
  cipher: TokenCipher;
  fetch: FetchFn;
  /** RPC claim_apple_revocations: the due rows, leased. */
  claim(limit: number): Promise<QueuedRevocation[]>;
  /** Deletes the queue row (revoked, or given up). */
  remove(id: number): Promise<void>;
  /** Sets attempts, last_error and next_attempt_at. */
  reschedule(id: number, attempts: number, error: string, nextAt: Date): Promise<void>;
  now(): Date;
  log(msg: string, extra?: Record<string, unknown>): void;
}

export interface AppleRetryStats {
  claimed: number;
  revoked: number;
  retry: number;
  gave_up: number;
}

/**
 * One pass over the due queued revocations. Each is revoked (row deleted), or rescheduled with a backoff,
 * or given up and deleted with a logged notice after REVOKE_MAX_ATTEMPTS failures or REVOKE_MAX_AGE_MS.
 * Without the Sign in with Apple key nothing is tried and no attempt is counted (only the age limit applies).
 * The same holds for a sealed ("v1:") token while APPLE_TOKEN_KEY is missing or malformed: that is a
 * configuration gap like the other, so it must not use up the attempts (which run out in about 3 days).
 * token_unreadable counts as an attempt only when a key is set and still cannot open the token.
 * A database error on one row is logged and the pass goes on (the lease expires and the row comes back).
 */
export async function retryAppleRevocations(deps: AppleRetryDeps, limit = 20): Promise<AppleRetryStats> {
  const stats: AppleRetryStats = { claimed: 0, revoked: 0, retry: 0, gave_up: 0 };
  const rows = await deps.claim(limit);
  stats.claimed = rows.length;
  if (!deps.apple && rows.length) {
    deps.log("apple-revoke-retry: Sign in with Apple key not configured, queued tokens wait", { due: rows.length });
  }
  const keyMissing = (row: QueuedRevocation) => !deps.cipher.encrypted && row.refreshToken.startsWith("v1:");
  const sealedWaiting = deps.apple ? rows.filter(keyMissing).length : 0;
  if (sealedWaiting) {
    deps.log("apple-revoke-retry: APPLE_TOKEN_KEY not set, sealed queued tokens wait", { due: sealedWaiting });
  }
  for (const row of rows) {
    const now = deps.now();
    const ageMs = now.getTime() - row.createdAt.getTime();
    const giveUp = async (attempts: number, error: string) => {
      await deps.remove(row.id);
      stats.gave_up++;
      deps.log("apple-revoke-retry: gave up, Apple token not revoked", {
        user_ref: row.userRef,
        attempts,
        age_days: Math.floor(ageMs / (24 * HOUR_MS)),
        error,
      });
    };
    try {
      if (ageMs > REVOKE_MAX_AGE_MS) {
        await giveUp(row.attempts, "too_old");
        continue;
      }
      if (!deps.apple) {
        // not an attempt: try again once the key is set
        await deps.reschedule(row.id, row.attempts, "not_configured", new Date(now.getTime() + 6 * HOUR_MS));
        stats.retry++;
        continue;
      }
      if (keyMissing(row)) {
        // not an attempt either: the token can be opened once the key is set again
        await deps.reschedule(row.id, row.attempts, "token_key_missing", new Date(now.getTime() + 6 * HOUR_MS));
        stats.retry++;
        continue;
      }
      let error: string | null = null;
      try {
        const token = await deps.cipher.open(row.refreshToken);
        try {
          await revokeToken(deps.apple, row.clientId, token, deps.fetch);
        } catch (e) {
          error = revokeError(e);
        }
      } catch {
        error = "token_unreadable";
      }
      if (error === null) {
        await deps.remove(row.id);
        stats.revoked++;
        deps.log("apple-revoke-retry: Apple token revoked", { user_ref: row.userRef, attempts: row.attempts + 1 });
        continue;
      }
      const attempts = row.attempts + 1;
      if (attempts >= REVOKE_MAX_ATTEMPTS) {
        await giveUp(attempts, error);
        continue;
      }
      await deps.reschedule(row.id, attempts, error, new Date(now.getTime() + revokeBackoffMs(attempts)));
      stats.retry++;
      deps.log("apple-revoke-retry: revoke failed, retrying later", { user_ref: row.userRef, attempts, error });
    } catch (e) {
      deps.log("apple-revoke-retry: queue update failed", { user_ref: row.userRef, error: errName(e) });
    }
  }
  return stats;
}
