// POST { "authorization_code": string }  (Authorization: Bearer <user JWT>; the user must have an Apple identity)
// Called by the iOS app once, right after a successful Sign in with Apple link or sign-in. Exchanges the
// one-time code for Apple's refresh token and stores it (encrypted with APPLE_TOKEN_KEY) so delete-account
// can revoke it (docs/ACCOUNTS_RELEASE_SPEC.md A.7.3). Without the Sign in with Apple key it answers
// 200 { stored: false, reason: "not_configured" } and logs a notice; without APPLE_TOKEN_KEY it stores nothing
// (503 token_key_missing); a code whose Apple ID is not one of the caller's Apple identities is refused
// (400 apple_mismatch / 409 apple_unverified). Logic and tests: ../_shared/apple-signin.ts.
import { createClient } from "npm:@supabase/supabase-js@2";
import {
  appleConfig,
  appleSubjectsOf,
  type AppleTokenDeps,
  handleAppleToken,
  providersOf,
} from "../_shared/apple-signin.ts";
import { log } from "../_shared/http.ts";
import { publishableKey, secretKey } from "../_shared/supabase-keys.ts";
import { serviceClient } from "../_shared/supabase-repo.ts";
import { parseTokenKey, tokenCipher } from "../_shared/tripit.ts";

const cipher = await tokenCipher(parseTokenKey(Deno.env.get("APPLE_TOKEN_KEY")));

function depsFromEnv(): AppleTokenDeps {
  const url = Deno.env.get("SUPABASE_URL");
  const anon = publishableKey();
  return {
    configured: !!url && !!anon && !!secretKey(),
    apple: appleConfig((n) => Deno.env.get(n)),
    cipher,
    fetch,

    async getUser(jwt) {
      const client = createClient(url!, anon!, { auth: { persistSession: false, autoRefreshToken: false } });
      const { data: { user }, error } = await client.auth.getUser(jwt);
      if (error || !user) return null;
      return { id: user.id, providers: providersOf(user), appleSubjects: appleSubjectsOf(user) };
    },

    async store(userId, clientId, sealedToken) {
      const { error } = await serviceClient().from("apple_credentials").upsert(
        { user_id: userId, client_id: clientId, refresh_token: sealedToken, updated_at: new Date().toISOString() },
        { onConflict: "user_id" },
      );
      if (error) throw new Error("apple_credentials upsert failed");
    },

    log,
  };
}

Deno.serve((req) => handleAppleToken(req, depsFromEnv()));
