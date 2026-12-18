import { parseTokenKey, tokenCipher } from "../_shared/tripit.ts";
import { recoverRazorpay } from "../_shared/infrastructure/razorpay-recovery.ts";
import { verifyNative } from "../_shared/infrastructure/native-stores.ts";
import { environment } from "../_shared/infrastructure/web-payments.ts";
// POST (Authorization: Bearer <user JWT>). The apps call it after a purchase or restore.
// Verifies optional native purchases before returning
// { plan: "pro"|"free", pro_until: iso|null, trial_flight_id: uuid|null, via_family: {owner_name}|null }.
// via_family (P3 B13): the user is Pro through their family owner's plan, not their own.
import { authenticateAccount } from "../_shared/authenticate-account.ts";
import { applyFamilyPro, type FamilyProSource, syncEntitlement } from "../_shared/application/billing.ts";
import { buildBillingDeps } from "../_shared/billing-deps.ts";
import { cors, json, log } from "../_shared/http.ts";
import { publishableKey } from "../_shared/supabase-keys.ts";
import { serviceClient } from "../_shared/supabase-repo.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method" }, 405);

  const auth = req.headers.get("authorization") ?? "";
  const url = Deno.env.get("SUPABASE_URL");
  const key = publishableKey();
  if (!url || !key) return json({ error: "not_configured" }, 503);
  const token = auth.replace(/^Bearer\s+/i, "");
  const user = await authenticateAccount(token, url, key);
  if (!user) return json({ error: "unauthorized" }, 401);

  try {
    const db = serviceClient();
    const raw = await req.text();
    if (raw.length > 16384) return json({ error: "oversize" }, 413);
    const body = raw ? JSON.parse(raw) : {};
    let configured = false;
    try {
      environment();
      configured = true;
    } catch { /* profile reads remain available */ }
    const appleBillingReady = configured &&
      ["APPLE_IAP_KEY_ID", "APPLE_IAP_PRIVATE_KEY", "APPLE_IAP_ISSUER_ID"].every((k) => Deno.env.get(k)?.trim());
    const playKey = parseTokenKey(Deno.env.get("PLAY_TOKEN_KEY"));
    const googleBillingReady = configured && !!playKey && !!Deno.env.get("GOOGLE_PLAY_SERVICE_ACCOUNT_JSON")?.trim();
    let verified = false;
    if (body?.platform) {
      if (!(body.platform === "apple" ? appleBillingReady : body.platform === "google" && googleBillingReady)) {
        return json({ error: "store_unavailable" }, 503);
      }
      const purchase = await verifyNative(user.id, body);
      let sealed: string | null = null;
      if (purchase.provider === "google") {
        if (!playKey) throw Error();
        sealed = await (await tokenCipher(playKey)).seal(body.purchaseToken);
      }
      const grant = await db.rpc("apply_native_check", {
        p_sealed: sealed,
        p_provider: purchase.provider,
        p_receipt: purchase.ref,
        p_revoked: purchase.revoked,
        p_plan: purchase.plan,
        p_buyer: user.id,
        p_expiry: purchase.expiresAt,
      });
      if (grant.error) throw Error();
      verified = grant.data === true;
    }
    if (configured && !body?.platform && !user.is_anonymous && user.email_confirmed_at) {
      try {
        await recoverRazorpay(db, user.id);
      } catch {
        log("Razorpay recovery unavailable");
      }
    }
    const result = await syncEntitlement(buildBillingDeps(db), user.id);
    if (!result) return json({ error: "no_profile" }, 404);
    const fam = await db.rpc("family_pro_source", { p_user: user.id });
    if (fam.error) throw new Error(`family_pro_source: ${fam.error.message}`);
    return json({
      ...applyFamilyPro(result, (fam.data as FamilyProSource | null) ?? null, new Date()),
      verified,
      // Hide new offers without rejecting delivery of already purchased receipts.
      appleVerificationReady: appleBillingReady,
      appleBillingReady: appleBillingReady &&
        (Deno.env.get("BILLING_ENV") !== "live" || Deno.env.get("APPLE_SALES_ENABLED") === "true"),
      googleBillingReady: googleBillingReady &&
        (Deno.env.get("BILLING_ENV") !== "live" || Deno.env.get("GOOGLE_SALES_ENABLED") === "true"),
    });
  } catch {
    log("sync-entitlement failed");
    return json({ error: "upstream" }, 502);
  }
});
