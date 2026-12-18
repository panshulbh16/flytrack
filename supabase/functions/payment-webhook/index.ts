import { authentic, paymentEvent } from "../_shared/infrastructure/web-payments.ts";
import { serviceClient } from "../_shared/supabase-repo.ts";
import { json } from "../_shared/http.ts";

Deno.serve(async (req) => {
  // Installing the endpoint alone must not enable production traffic.
  if (!Deno.env.get("BILLING_ENV")) return json({ error: "billing_disabled" }, 503);
  if (req.method !== "POST") return json({ error: "method" }, 405);
  const provider = new URL(req.url).searchParams.get("provider");
  if (provider !== "razorpay" && provider !== "dodo") return json({ error: "provider" }, 400);
  if (Number(req.headers.get("content-length")) > 262144) return json({}, 413);
  const raw = await req.text();
  if (raw.length > 262144) return json({}, 413);
  try {
    if (!await authentic(provider, req.headers, raw)) return json({}, 401);
    const event = paymentEvent(provider, raw);
    if (!event) return json({ ignored: true });
    const { error } = await serviceClient().rpc("apply_web_payment", event);
    if (error) throw Error();
    return json({ received: true });
  } catch {
    return json({ error: "payment_not_processed" }, 503);
  }
});
