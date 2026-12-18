import { authenticateAccount } from "../_shared/authenticate-account.ts";
import { cors, json } from "../_shared/http.ts";
import { serviceClient } from "../_shared/supabase-repo.ts";
import { publishableKey } from "../_shared/supabase-keys.ts";
import { checkout, type Plan, prices } from "../_shared/infrastructure/web-payments.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  // Installing the endpoint alone must not enable production traffic.
  if (!Deno.env.get("BILLING_ENV")) return json({ error: "billing_disabled" }, 503);
  if (req.method !== "POST") return json({ error: "method" }, 405);
  const url = Deno.env.get("SUPABASE_URL"), key = publishableKey();
  if (!url || !key) return json({ error: "unavailable" }, 503);
  const token = req.headers.get("authorization")?.match(/^Bearer (\S+)$/i)?.[1];
  const user = token && await authenticateAccount(token, url, key);
  if (!user || user.is_anonymous || !user.email_confirmed_at) return json({ error: "saved_account_required" }, 401);
  const body = await req.json().catch(() => null);
  if (
    !body || !["razorpay", "dodo"].includes(body.provider) || typeof body.plan !== "string" ||
    !Object.hasOwn(prices, body.plan)
  ) return json({ error: "invalid_plan" }, 400);
  // A sales pause must leave paid checkouts, refunds and account recovery operational.
  if (Deno.env.get("BILLING_ENV") === "live") {
    const flag = body.provider === "razorpay" ? "RAZORPAY_SALES_ENABLED" : "DODO_SALES_ENABLED";
    if (Deno.env.get(flag) !== "true") return json({ error: "sales_paused" }, 503);
  }
  const db = serviceClient();
  const { count, error } = await db.from("payment_checkouts").select("session_id", { head: true, count: "exact" }).eq(
    "buyer",
    user.id,
  ).gte("created_at", new Date(Date.now() - 600000).toISOString());
  if (error || count === null) return json({ error: "unavailable" }, 503);
  if (count >= 5) return json({ error: "try_later" }, 429);
  try {
    const result = await checkout(body.provider, body.plan as Plan);
    const inserted = await db.from("payment_checkouts").insert({
      buyer: user.id,
      provider: body.provider,
      session_id: result.session,
      plan: body.plan,
    });
    if (inserted.error) throw Error();
    return json({ url: result.url });
  } catch {
    return json({ error: "checkout_unavailable" }, 503);
  }
});
