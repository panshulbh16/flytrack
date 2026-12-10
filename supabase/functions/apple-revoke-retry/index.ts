// Called by pg_cron hourly (migration 20261210000049_apple_revocation_retry.sql) with x-cron-secret = CRON_SECRET.
// NOT callable by app users. Retries the Sign in with Apple revocations delete-account could not finish
// (queued in apple_revocations by the auth delete's cascade): revoked → row deleted; failed → backoff; given up
// (logged) after REVOKE_MAX_ATTEMPTS or REVOKE_MAX_AGE_MS. Logic and tests: ../_shared/apple-signin.ts.
import { appleConfig, type AppleRetryDeps, retryAppleRevocations } from "../_shared/apple-signin.ts";
import { json, log, safeEqual } from "../_shared/http.ts";
import { serviceClient } from "../_shared/supabase-repo.ts";
import { parseTokenKey, tokenCipher } from "../_shared/tripit.ts";

const cipher = await tokenCipher(parseTokenKey(Deno.env.get("APPLE_TOKEN_KEY")));

function depsFromEnv(): AppleRetryDeps {
  const db = serviceClient();
  return {
    apple: appleConfig((n) => Deno.env.get(n)),
    cipher,
    fetch,
    now: () => new Date(),
    log,

    async claim(limit) {
      const { data, error } = await db.rpc("claim_apple_revocations", { p_limit: limit });
      if (error) throw new Error("claim_apple_revocations failed");
      return ((data ?? []) as Record<string, unknown>[]).map((r) => ({
        id: Number(r.id),
        userRef: String(r.user_ref),
        clientId: String(r.client_id),
        refreshToken: String(r.refresh_token),
        attempts: Number(r.attempts),
        createdAt: new Date(String(r.created_at)),
      }));
    },

    async remove(id) {
      const { error } = await db.from("apple_revocations").delete().eq("id", id);
      if (error) throw new Error("apple_revocations delete failed");
    },

    async reschedule(id, attempts, lastError, nextAt) {
      const { error } = await db.from("apple_revocations")
        .update({ attempts, last_error: lastError, next_attempt_at: nextAt.toISOString() })
        .eq("id", id);
      if (error) throw new Error("apple_revocations update failed");
    },
  };
}

Deno.serve(async (req) => {
  const secret = Deno.env.get("CRON_SECRET");
  if (!secret || !safeEqual(req.headers.get("x-cron-secret") ?? "", secret)) {
    return json({ error: "unauthorized" }, 401);
  }
  try {
    const stats = await retryAppleRevocations(depsFromEnv());
    log("apple-revoke-retry", { ...stats });
    return json({ ok: true, ...stats });
  } catch (e) {
    log("apple-revoke-retry failed", { error: e instanceof Error ? e.name : "error" });
    return json({ error: "internal" }, 500);
  }
});
