// Guest → saved account merge (docs/ACCOUNTS_RELEASE_SPEC.md A.6).
// POST /functions/v1/merge-guest, Authorization: Bearer <JWT of the signed-in (saved) account>,
// body { "ticket": string (43 chars, base64url), "action"?: "merge", "platform"?: "ios" | "android" }.
//
// The ticket was minted by begin_guest_merge() with the GUEST's own session (the ownership proof); this
// function only redeems it for the caller. Steps: merge_guest_into_account (data moves) → delete_user_data
// of the guest → auth admin delete of the guest → finish_guest_merge → user_rows_remaining of the guest.
// Every failure before finish can be retried with the same ticket: the RPC then replays 'data_moved' and
// hands back the same guest id, without moving anything again.
// Logs carry sha256 refs of the two accounts, never ids, tickets or tokens.
import { userRef } from "./delete-account.ts";
import { cors, json } from "./http.ts";

export type MergePlatform = "ios" | "android";

export interface MergeUser {
  id: string;
  isAnonymous: boolean | null;
  /** Identity providers ("apple", "google", ...). An anonymous user with one is a saved account (spec A.2). */
  providers?: string[];
}

/** A guest: anonymous and without any linked identity (whether GoTrue flips is_anonymous on a link must not matter). */
export function isGuest(user: MergeUser): boolean {
  return user.isAnonymous === true && !(user.providers ?? []).some((p) => p !== "anonymous" && p !== "");
}

/** P0001 error codes of merge_guest_into_account that are answers, not failures. */
export const MERGE_ERROR_STATUS: Readonly<Record<string, number>> = {
  ticket_not_found: 404,
  same_account: 409,
  guest_not_anonymous: 409,
  target_is_guest: 403,
};

/** Thrown by mergeData for a P0001 error whose message is one of MERGE_ERROR_STATUS. */
export class MergeRpcError extends Error {
  constructor(readonly code: string) {
    super(code);
    this.name = "MergeRpcError";
  }
}

/** The jsonb answer of merge_guest_into_account (A.5.3 / A.5.4). */
export interface MergeRpcAnswer {
  status: "data_moved" | "done";
  replay: boolean;
  guest_id: string | null;
  flights_moved?: number;
  plan_upgraded?: boolean;
  restore_purchases?: boolean;
  forwarding_address_changed?: boolean;
  calendar_link_changed?: boolean;
  [key: string]: unknown;
}

export interface MergeResultBody {
  flights_moved: number;
  plan_upgraded: boolean;
  restore_purchases: boolean;
  forwarding_address_changed: boolean;
  calendar_link_changed: boolean;
}

export interface MergeGuestDeps {
  /** False when the service key is missing (→ 503 not_configured). */
  configured: boolean;
  /** The user behind the JWT, or null when it is missing, invalid, or the user no longer exists. */
  getUser(jwt: string): Promise<MergeUser | null>;
  /** RPC merge_guest_into_account(ticket, target). Throws MergeRpcError for the known refusals. */
  mergeData(ticket: string, targetId: string): Promise<MergeRpcAnswer>;
  /** RPC delete_user_data(guest, platform, true). */
  deleteUserData(guestId: string, platform: MergePlatform | null): Promise<Record<string, number>>;
  /** Hard-deletes the guest's auth user. "not_found" (already gone) counts as success. */
  deleteAuthUser(guestId: string): Promise<"deleted" | "not_found">;
  /** RPC finish_guest_merge(ticket, target). */
  finish(ticket: string, targetId: string): Promise<void>;
  /** RPC user_rows_remaining(guest). */
  rowsRemaining(guestId: string): Promise<Record<string, number>>;
  log(msg: string, extra?: Record<string, unknown>): void;
}

export const TICKET_RE = /^[A-Za-z0-9_-]{43}$/;

function bearer(header: string | null): string {
  return (header ?? "").replace(/^Bearer\s+/i, "").trim();
}

/** An error's kind for the log: never its message (it could quote an id). */
const errName = (e: unknown) => (e instanceof Error ? e.name : "error");

export function resultBody(a: Record<string, unknown>): MergeResultBody {
  const num = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : 0);
  return {
    flights_moved: num(a.flights_moved),
    plan_upgraded: a.plan_upgraded === true,
    restore_purchases: a.restore_purchases === true,
    forwarding_address_changed: a.forwarding_address_changed === true,
    calendar_link_changed: a.calendar_link_changed === true,
  };
}

export async function handleMergeGuest(req: Request, deps: MergeGuestDeps): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method" }, 405);
  if (!deps.configured) return json({ error: "not_configured" }, 503);

  // 1. the caller: a saved (not anonymous) account
  const jwt = bearer(req.headers.get("authorization"));
  let user: MergeUser | null = null;
  if (jwt) {
    try {
      user = await deps.getUser(jwt);
    } catch {
      user = null;
    }
  }
  if (!user) return json({ error: "unauthorized" }, 401);
  if (isGuest(user)) return json({ error: "target_is_guest" }, 403);

  let body: unknown;
  try {
    body = await req.json();
  } catch {
    return json({ error: "bad_input" }, 400);
  }
  if (!body || typeof body !== "object" || Array.isArray(body)) return json({ error: "bad_input" }, 400);
  const o = body as Record<string, unknown>;
  const ticket = o.ticket;
  if (typeof ticket !== "string" || !TICKET_RE.test(ticket)) return json({ error: "bad_input" }, 400);
  // "discard" (leave the guest's flights behind) is after the MVP line: refused until it exists
  if (o.action !== undefined && o.action !== "merge") return json({ error: "bad_input" }, 400);
  const platform: MergePlatform | null = o.platform === "ios" || o.platform === "android" ? o.platform : null;

  const targetRef = await userRef(user.id);
  let guestRef: string | null = null;
  const fail = (stage: "data" | "cleanup" | "auth" | "verify", extra: Record<string, unknown>) => {
    deps.log("merge-guest failed", { target_ref: targetRef, guest_ref: guestRef, stage, ...extra });
    return json({ error: "merge_failed", stage }, 500);
  };

  // 2. move the data (or replay)
  let answer: MergeRpcAnswer;
  try {
    answer = await deps.mergeData(ticket, user.id);
  } catch (e) {
    if (e instanceof MergeRpcError && e.code in MERGE_ERROR_STATUS) {
      deps.log("merge-guest refused", { target_ref: targetRef, error: e.code });
      return json({ error: e.code }, MERGE_ERROR_STATUS[e.code]);
    }
    return fail("data", { error: errName(e) });
  }
  const result = resultBody(answer);
  if (answer.status === "done") {
    deps.log("merge-guest replay", { target_ref: targetRef });
    return json({ ok: true, status: "done", replay: true, result });
  }
  const guestId = answer.guest_id;
  if (typeof guestId !== "string" || !guestId) return fail("data", { error: "no_guest" });
  guestRef = await userRef(guestId);

  // 3. what of the guest has no foreign key, and the audit row
  try {
    await deps.deleteUserData(guestId, platform);
  } catch (e) {
    return fail("cleanup", { error: errName(e) });
  }

  // 4. the guest's auth user (no RevenueCat delete: its purchases may still need a transfer; no Apple
  // revocation: a guest has no Apple identity)
  let auth: "deleted" | "not_found";
  try {
    auth = await deps.deleteAuthUser(guestId);
  } catch (e) {
    return fail("auth", { error: errName(e) });
  }

  // 5. forget the guest's id
  try {
    await deps.finish(ticket, user.id);
  } catch (e) {
    return fail("verify", { error: errName(e) });
  }

  // 6. nothing of the guest may be left; a leftover is an ops task, not the user's problem
  try {
    let remaining = await deps.rowsRemaining(guestId);
    if (Object.keys(remaining).length) {
      await deps.deleteUserData(guestId, platform);
      remaining = await deps.rowsRemaining(guestId);
    }
    const left = Object.keys(remaining);
    if (left.length) deps.log("merge-guest: guest rows remain", { guest_ref: guestRef, tables: left.sort() });
  } catch (e) {
    deps.log("merge-guest: verify failed", { guest_ref: guestRef, error: errName(e) });
  }

  // 7. done
  deps.log("merge-guest", {
    target_ref: targetRef,
    guest_ref: guestRef,
    platform,
    replay: answer.replay === true,
    auth,
    flights_moved: result.flights_moved,
    plan_upgraded: result.plan_upgraded,
  });
  return json({ ok: true, status: "done", replay: answer.replay === true, result });
}
