import { json, log, safeEqual } from "../_shared/http.ts";
import { serviceClient } from "../_shared/supabase-repo.ts";
import { parseTokenKey, tokenCipher } from "../_shared/tripit.ts";
import { environment, type Plan } from "../_shared/infrastructure/web-payments.ts";
import { verifyNative } from "../_shared/infrastructure/native-stores.ts";
import { verifiedLink } from "../_shared/infrastructure/razorpay-recovery.ts";

type Job = {
  provider: "apple" | "google" | "razorpay";
  plan: Plan;
  buyer: string;
  ref: string;
  lease: string;
  sealed_token: string | null;
};
const products = {
  single: "flightnudge_single_flight",
  monthly: "flightnudge_pro_monthly",
  yearly: "flightnudge_pro_yearly",
};

async function processJob(db: ReturnType<typeof serviceClient>, job: Job) {
  if (job.provider === "razorpay") {
    const { data: checkout, error } = await db.from("payment_checkouts")
      .select("session_id,plan,expected_amount_minor").eq("provider", "razorpay")
      .eq("session_id", job.ref).eq("buyer", job.buyer).single();
    if (error || !checkout || checkout.plan !== job.plan) throw Error("missing checkout");
    const event = await verifiedLink(checkout);
    if (event && (await db.rpc("apply_web_payment", event)).error) throw Error();
    return;
  }
  const lookup: Record<string, string> = { platform: job.provider };
  if (job.provider === "google") {
    const key = parseTokenKey(Deno.env.get("PLAY_TOKEN_KEY"));
    if (!key || !job.sealed_token?.startsWith("v1:")) throw Error();
    lookup.purchaseToken = await (await tokenCipher(key)).open(job.sealed_token);
    lookup.productId = products[job.plan];
  } else if (job.provider === "apple") {
    lookup.transactionId = job.ref;
  } else throw Error();
  const purchase = await verifyNative(job.buyer, lookup);
  if (purchase.provider !== job.provider || purchase.ref !== job.ref) throw Error();
  const grant = await db.rpc("apply_native_check", {
    p_provider: purchase.provider,
    p_receipt: purchase.ref,
    p_buyer: job.buyer,
    p_plan: purchase.plan,
    p_revoked: purchase.revoked,
    p_expiry: purchase.expiresAt,
    p_lease: job.lease,
    p_sealed: job.sealed_token,
  });
  if (grant.error) throw Error();
}

Deno.serve(async (req) => {
  // Installing the endpoint alone must not enable production traffic.
  if (!Deno.env.get("BILLING_ENV")) return json({ error: "billing_disabled" }, 503);
  if (req.method !== "POST") return json({}, 405);
  const secret = Deno.env.get("CRON_SECRET");
  if (!secret || !safeEqual(secret, req.headers.get("x-cron-secret") ?? "")) return json({}, 401);
  try {
    environment();
    const db = serviceClient();
    const { data, error } = await db.rpc("claim_payment_checks");
    if (error) throw Error();
    const jobs: Job[] = data ?? [];
    let failed = 0;
    const deadline = Date.now() + 36000;
    for (const job of jobs) {
      if (Date.now() >= deadline) { failed++; continue; }
      try {
        await processJob(db, job);
      } catch {
        failed++;
        log("payment check deferred", { provider: job.provider });
      }
    }
    return json({ claimed: jobs.length, failed }, failed ? 503 : 200);
  } catch {
    return json({ error: "reconciliation unavailable" }, 503);
  }
});
