// Account deletion (docs/LAUNCH_CORE_SPEC.md B.4; App Store 5.1.1(v), Google Play).
// POST /functions/v1/delete-account, Authorization: Bearer <user JWT> (anonymous accounts included),
// body { "confirm": "DELETE", "platform"?: "ios" | "android" }.
//
// Steps: delete_user_data → storage prefixes (none today) → auth.admin.deleteUser → user_rows_remaining must
// be empty → mark_account_deleted. Every failure can be retried with the same JWT until the auth user is
// gone; after that the JWT answers 401, which the apps treat as "deleted".
// Logs carry the user_ref hash (sha256 of the account id), never the id, an email or a token.
import { cors, json } from "./http.ts";

/**
 * Storage prefixes that hold files of one user, as "bucket/path-prefix" with "{user}" for the account id.
 * Empty today: no feature stores user files (checked against migrations 01 to 45). A feature that starts
 * storing user objects MUST add its prefix here.
 */
export const USER_STORAGE_PREFIXES: readonly string[] = [];

export type DeletePlatform = "ios" | "android";

export interface DeleteAccountUser {
  id: string;
  isAnonymous: boolean | null;
  /** Identity providers of the account ("apple", "google", ...); absent = none known. */
  providers?: string[];
}

export interface DeleteAccountDeps {
  /** False when the service key is missing (→ 503 not_configured). */
  configured: boolean;
  /** The user behind the JWT, or null when it is missing, invalid, or the user no longer exists. */
  getUser(jwt: string): Promise<DeleteAccountUser | null>;
  /** RPC delete_user_data: returns table name → rows affected. */
  deleteUserData(userId: string, platform: DeletePlatform | null, wasAnonymous: boolean | null): Promise<Record<string, number>>;
  /** Removes every object under one storage prefix of the user. */
  removeStorage(prefix: string, userId: string): Promise<void>;
  /** Hard-deletes the auth user. "not_found" (already gone) counts as success. */
  deleteAuthUser(userId: string): Promise<"deleted" | "not_found">;
  /** RPC user_rows_remaining: { "table.column": count } for whatever still names the user. */
  rowsRemaining(userId: string): Promise<Record<string, number>>;
  /** RPC mark_account_deleted. */
  markDeleted(userId: string): Promise<void>;
  /** After the auth delete; failures are logged, never fatal. Absent when REVENUECAT_SECRET_API_KEY is not set. */
  deleteStoreSubscriber?(userId: string): Promise<void>;
  /**
   * Revokes Sign in with Apple tokens (./apple-signin.ts appleRevoker) before the auth user is deleted.
   * Failures are logged, never fatal: a token not revoked here is queued by the auth delete's cascade
   * (migration 49) and retried by apple-revoke-retry.
   */
  revokeIdentityTokens?(user: DeleteAccountUser): Promise<void>;
  storagePrefixes?: readonly string[];
  log(msg: string, extra?: Record<string, unknown>): void;
}

/** sha256 hex of the account id: the same value as account_deletions.user_ref. */
export async function userRef(userId: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(userId));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function bearer(header: string | null): string {
  return (header ?? "").replace(/^Bearer\s+/i, "").trim();
}

/** An error's kind for the log: never its message (it could quote an id). */
const errName = (e: unknown) => (e instanceof Error ? e.name : "error");

export async function handleDeleteAccount(req: Request, deps: DeleteAccountDeps): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method" }, 405);
  if (!deps.configured) return json({ error: "not_configured" }, 503);

  const jwt = bearer(req.headers.get("authorization"));
  let user: DeleteAccountUser | null = null;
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
  if (!body || typeof body !== "object" || Array.isArray(body)) return json({ error: "bad_input" }, 400);
  const o = body as Record<string, unknown>;
  if (o.confirm !== "DELETE") return json({ error: "confirm_required" }, 400);
  const platform: DeletePlatform | null = o.platform === "ios" || o.platform === "android" ? o.platform : null;

  const ref = await userRef(user.id);
  const fail = (stage: "data" | "auth" | "verify", extra: Record<string, unknown>) => {
    deps.log("delete-account failed", { user_ref: ref, stage, ...extra });
    return json({ error: "delete_failed", stage }, 500);
  };

  // 1. the user's data: what must go first, and what no foreign key would take
  let counts: Record<string, number>;
  try {
    counts = await deps.deleteUserData(user.id, platform, user.isAnonymous);
  } catch (e) {
    return fail("data", { error: errName(e) });
  }

  // 2. storage (no prefixes today)
  try {
    for (const prefix of deps.storagePrefixes ?? USER_STORAGE_PREFIXES) await deps.removeStorage(prefix, user.id);
  } catch (e) {
    return fail("data", { error: errName(e), step: "storage" });
  }

  // 3. the auth user; the foreign keys cascade the rest. Already gone = a retry that got this far before.
  let authResult: "deleted" | "not_found";
  try {
    await deps.revokeIdentityTokens?.(user).catch((e) => deps.log("delete-account: revoke failed", { user_ref: ref, error: errName(e) }));
    authResult = await deps.deleteAuthUser(user.id);
  } catch (e) {
    return fail("auth", { error: errName(e) });
  }
  if (deps.deleteStoreSubscriber) {
    try {
      await deps.deleteStoreSubscriber(user.id);
    } catch (e) {
      deps.log("delete-account: store subscriber not deleted", { user_ref: ref, error: errName(e) });
    }
  }

  // 4. nothing of the user may be left, in any table
  // A row written while steps 1 to 3 ran (a search still in flight logs a provider call; a forwarded email)
  // has no foreign key to take it, and after step 3 the JWT no longer works, so the app cannot retry:
  // one more pass of step 1 cleans it up before anything is reported as failed.
  let remaining: Record<string, number>;
  try {
    remaining = await deps.rowsRemaining(user.id);
    if (Object.keys(remaining).length) {
      await deps.deleteUserData(user.id, platform, user.isAnonymous);
      remaining = await deps.rowsRemaining(user.id);
    }
  } catch (e) {
    return fail("verify", { error: errName(e) });
  }
  const left = Object.keys(remaining);
  if (left.length) return fail("verify", { tables: left.sort() }); // table.column names only

  // 5. the audit row gets its second timestamp
  try {
    await deps.markDeleted(user.id);
  } catch (e) {
    deps.log("delete-account: mark failed", { user_ref: ref, error: errName(e) }); // the account is gone all the same
  }
  deps.log("delete-account", { user_ref: ref, platform, auth: authResult, counts });
  return json({ ok: true, deleted: true });
}
