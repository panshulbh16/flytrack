// POST { "confirm": "DELETE", "platform"?: "ios" | "android" }  (Authorization: Bearer <user JWT>, anonymous OK)
// Deletes the caller's account and everything in it (docs/LAUNCH_CORE_SPEC.md B.4). The function verifies
// the JWT itself, like search-flight. Logic and tests: ../_shared/delete-account.ts.
import { createClient } from "npm:@supabase/supabase-js@2";
import { type DeleteAccountDeps, handleDeleteAccount } from "../_shared/delete-account.ts";
import { log } from "../_shared/http.ts";
import { publishableKey, secretKey } from "../_shared/supabase-keys.ts";
import { serviceClient } from "../_shared/supabase-repo.ts";

function depsFromEnv(): DeleteAccountDeps {
  const url = Deno.env.get("SUPABASE_URL");
  const anon = publishableKey();
  const configured = !!url && !!anon && !!secretKey();
  const db = () => serviceClient();
  const rcKey = Deno.env.get("REVENUECAT_SECRET_API_KEY")?.trim();

  const deps: DeleteAccountDeps = {
    configured,

    async getUser(jwt) {
      const client = createClient(url!, anon!, { auth: { persistSession: false, autoRefreshToken: false } });
      const { data: { user }, error } = await client.auth.getUser(jwt);
      if (error || !user) return null;
      return { id: user.id, isAnonymous: typeof user.is_anonymous === "boolean" ? user.is_anonymous : null };
    },

    async deleteUserData(userId, platform, wasAnonymous) {
      const { data, error } = await db().rpc("delete_user_data", {
        p_user: userId,
        p_platform: platform,
        p_was_anonymous: wasAnonymous,
      });
      if (error) throw new Error("delete_user_data failed");
      return (data ?? {}) as Record<string, number>;
    },

    async removeStorage(prefix, userId) {
      // "bucket/path/{user}" → every object under that folder
      const [bucket, ...rest] = prefix.replace("{user}", userId).split("/");
      const folder = rest.join("/");
      const storage = db().storage.from(bucket);
      for (let page = 0; page < 50; page++) {
        const { data, error } = await storage.list(folder, { limit: 100 });
        if (error) throw new Error("storage list failed");
        if (!data?.length) return;
        const { error: rmError } = await storage.remove(data.map((o) => (folder ? `${folder}/${o.name}` : o.name)));
        if (rmError) throw new Error("storage remove failed");
      }
    },

    async deleteAuthUser(userId) {
      const { error } = await db().auth.admin.deleteUser(userId); // hard delete
      if (!error) return "deleted";
      const status = (error as { status?: number }).status;
      if (status === 404 || /not found/i.test(error.message ?? "")) return "not_found";
      throw new Error("auth delete failed");
    },

    async rowsRemaining(userId) {
      const { data, error } = await db().rpc("user_rows_remaining", { p_user: userId });
      if (error) throw new Error("user_rows_remaining failed");
      return (data ?? {}) as Record<string, number>;
    },

    async markDeleted(userId) {
      const { error } = await db().rpc("mark_account_deleted", { p_user: userId });
      if (error) throw new Error("mark_account_deleted failed");
    },

    // Sign in with Apple: token revocation goes here once that sign-in exists.
    revokeIdentityTokens: () => Promise.resolve(),

    log,
  };

  if (rcKey) {
    deps.deleteStoreSubscriber = async (userId) => {
      const res = await fetch(`https://api.revenuecat.com/v1/subscribers/${encodeURIComponent(userId)}`, {
        method: "DELETE",
        headers: { authorization: `Bearer ${rcKey}` },
        signal: AbortSignal.timeout(8_000),
      });
      await res.body?.cancel().catch(() => {});
      if (!res.ok && res.status !== 404) throw new Error(`revenuecat ${res.status}`);
    };
  }
  return deps;
}

Deno.serve((req) => handleDeleteAccount(req, depsFromEnv()));
