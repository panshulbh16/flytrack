// Sign in with Apple server side (docs/ACCOUNTS_RELEASE_SPEC.md A.7): store the user's Apple refresh token
// after an Apple link / sign-in (Edge Function apple-token), and revoke it when the account is deleted
// (delete-account), as App Store guideline 5.1.1(v) asks.
//
// Secrets (Supabase function secrets; every part is skipped with a logged notice while they are missing):
//   APPLE_TEAM_ID, APPLE_KEY_ID, APPLE_SIGNIN_PRIVATE_KEY (the .p8 contents, real newlines or "\n"),
//   APPLE_BUNDLE_ID (default com.voylark.airbourne), APPLE_SERVICES_ID (optional, web sign-in only),
//   APPLE_TOKEN_KEY (32 bytes hex/base64: AES-256-GCM for the stored token; without it the token is stored
//   as given, in a service-role-only table).
// Never logs a token, a code, an Apple response body or an account id (only the sha256 user_ref).
import { cors, json } from "./http.ts";
import { userRef } from "./delete-account.ts";
import type { TokenCipher } from "./tripit.ts";

export const APPLE_AUDIENCE = "https://appleid.apple.com";
export const APPLE_TOKEN_URL = "https://appleid.apple.com/auth/token";
export const APPLE_REVOKE_URL = "https://appleid.apple.com/auth/revoke";
export const DEFAULT_BUNDLE_ID = "com.voylark.airbourne";

export type FetchFn = typeof fetch;

export interface AppleConfig {
  teamId: string;
  keyId: string;
  privateKeyPem: string;
  /** The bundle id first (native sign-in), then the Services ID when set. */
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
   * The Apple user ids of the account's apple identities (appleSubjectsOf). When known, the code must belong
   * to one of them: a code of another Apple ID is refused (its token is revoked at once), so an account can
   * never hold, and on deletion revoke, someone else's Apple authorization.
   */
  appleSubjects?: string[];
}

export interface AppleTokenDeps {
  /** False when the service key is missing (→ 503 not_configured). */
  configured: boolean;
  /** The Sign in with Apple key; null while the secrets are not set (→ 200 stored: false). */
  apple: AppleConfig | null;
  getUser(jwt: string): Promise<AppleTokenUser | null>;
  cipher: TokenCipher;
  fetch: FetchFn;
  /** Upsert apple_credentials (user_id, client_id, refresh_token as sealed). */
  store(userId: string, clientId: string, sealedToken: string): Promise<void>;
  log(msg: string, extra?: Record<string, unknown>): void;
}

let plainNoticeLogged = false;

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

  const clientId = deps.apple.clientIds[0];
  let refreshToken: string;
  let subject: string | null;
  try {
    ({ refreshToken, subject } = await exchangeCodeForTokens(deps.apple, clientId, code.trim(), deps.fetch));
  } catch (e) {
    deps.log("apple-token: exchange failed", {
      user_ref: ref,
      error: errName(e),
      status: e instanceof AppleError ? e.status : null,
    });
    return json({ error: "apple_exchange_failed" }, 502);
  }

  const known = user.appleSubjects ?? [];
  if (known.length && subject !== null && !known.includes(subject)) {
    // a code of another Apple ID: do not keep its token, and give it back to Apple
    await revokeToken(deps.apple, clientId, refreshToken, deps.fetch).catch(() => {});
    deps.log("apple-token: refused, the code belongs to another Apple ID", { user_ref: ref });
    return json({ error: "apple_mismatch" }, 400);
  }
  if (subject === null || !known.length) {
    deps.log("apple-token: Apple ID not compared", { user_ref: ref, id_token: subject !== null, known: known.length });
  }

  if (!deps.cipher.encrypted && !plainNoticeLogged) {
    plainNoticeLogged = true;
    deps.log("apple-token: APPLE_TOKEN_KEY not set, storing the token unencrypted (service-role-only table)");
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
  refreshToken: string;
}

export interface AppleRevokeDeps {
  apple: AppleConfig | null;
  /** The apple_credentials row of the user, or null. */
  load(userId: string): Promise<StoredAppleCredential | null>;
  /** Deletes the apple_credentials row of the user. */
  remove(userId: string): Promise<void>;
  cipher: TokenCipher;
  fetch: FetchFn;
  log(msg: string, extra?: Record<string, unknown>): void;
}

/**
 * delete-account's revokeIdentityTokens: for a user with an Apple identity, revoke the stored refresh token
 * at Apple and delete the row. Skips with a logged notice when the key is not configured or no token is
 * stored. Errors propagate (delete-account logs them and carries on: revocation never blocks a deletion).
 */
export function appleRevoker(deps: AppleRevokeDeps): (user: { id: string; providers?: string[] }) => Promise<void> {
  return async (user) => {
    if (!hasApple(user.providers)) return;
    const ref = await userRef(user.id);
    if (!deps.apple) {
      deps.log("delete-account: Apple token not revoked, Sign in with Apple key not configured", { user_ref: ref });
      return;
    }
    const row = await deps.load(user.id);
    if (!row) {
      deps.log("delete-account: Apple identity without a stored token", { user_ref: ref });
      return;
    }
    const token = await deps.cipher.open(row.refreshToken);
    await revokeToken(deps.apple, row.clientId, token, deps.fetch);
    await deps.remove(user.id);
    deps.log("delete-account: Apple token revoked", { user_ref: ref });
  };
}
