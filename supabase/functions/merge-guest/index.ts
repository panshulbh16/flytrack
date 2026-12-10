// POST { "ticket": "<43 chars>", "platform"?: "ios" | "android" }  (Authorization: Bearer <saved account's JWT>)
// Brings a guest's flights, plan and links into the caller's account and deletes the guest
// (docs/ACCOUNTS_RELEASE_SPEC.md A.6). The ticket comes from begin_guest_merge(), called by the app with the
// guest's own session before it signed in. The function verifies the JWT itself as well.
// Logic and tests: ../_shared/merge-guest.ts.
import { createClient } from "npm:@supabase/supabase-js@2";
import {
  handleMergeGuest,
  MERGE_ERROR_STATUS,
  type MergeGuestDeps,
  type MergeRpcAnswer,
  MergeRpcError,
} from "../_shared/merge-guest.ts";
import { providersOf } from "../_shared/apple-signin.ts";
import { log } from "../_shared/http.ts";
import { publishableKey, secretKey } from "../_shared/supabase-keys.ts";
import { serviceClient } from "../_shared/supabase-repo.ts";

function depsFromEnv(): MergeGuestDeps {
  const url = Deno.env.get("SUPABASE_URL");
  const anon = publishableKey();
  const configured = !!url && !!anon && !!secretKey();
  const db = () => serviceClient();

  return {
    configured,

    async getUser(jwt) {
      const client = createClient(url!, anon!, { auth: { persistSession: false, autoRefreshToken: false } });
      const { data: { user }, error } = await client.auth.getUser(jwt);
      if (error || !user) return null;
      return {
        id: user.id,
        isAnonymous: typeof user.is_anonymous === "boolean" ? user.is_anonymous : null,
        providers: providersOf(user),
      };
    },

    async mergeData(ticket, targetId) {
      const { data, error } = await db().rpc("merge_guest_into_account", { p_guest_token: ticket, p_target: targetId });
      if (error) {
        const code = (error as { code?: string }).code;
        const message = (error.message ?? "").trim();
        if (code === "P0001" && message in MERGE_ERROR_STATUS) throw new MergeRpcError(message);
        throw new Error("merge_guest_into_account failed");
      }
      return data as MergeRpcAnswer;
    },

    async deleteUserData(guestId, platform) {
      const { data, error } = await db().rpc("delete_user_data", {
        p_user: guestId,
        p_platform: platform,
        p_was_anonymous: true,
      });
      if (error) throw new Error("delete_user_data failed");
      return (data ?? {}) as Record<string, number>;
    },

    async deleteAuthUser(guestId) {
      const { error } = await db().auth.admin.deleteUser(guestId); // hard delete
      if (!error) return "deleted";
      const status = (error as { status?: number }).status;
      if (status === 404 || /not found/i.test(error.message ?? "")) return "not_found";
      throw new Error("auth delete failed");
    },

    async finish(ticket, targetId) {
      const { error } = await db().rpc("finish_guest_merge", { p_guest_token: ticket, p_target: targetId });
      if (error) throw new Error("finish_guest_merge failed");
    },

    async rowsRemaining(guestId) {
      const { data, error } = await db().rpc("user_rows_remaining", { p_user: guestId });
      if (error) throw new Error("user_rows_remaining failed");
      return (data ?? {}) as Record<string, number>;
    },

    log,
  };
}

Deno.serve((req) => handleMergeGuest(req, depsFromEnv()));
