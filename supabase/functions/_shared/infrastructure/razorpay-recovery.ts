import { environment, type Plan, prices } from "./web-payments.ts";
import type { SupabaseClient } from "@supabase/supabase-js";

type Checkout = { session_id: string; plan: Plan; expected_amount_minor?: number };

// Never derive a receipt, buyer or amount from a mobile request.
export async function verifiedLink(
  row: Checkout,
  env = (key: string) => Deno.env.get(key),
  request: typeof fetch = fetch,
  signal = AbortSignal.timeout(4000),
) {
  const key = env("RAZORPAY_KEY_ID"), secret = env("RAZORPAY_KEY_SECRET");
  if (!key?.startsWith("rzp_" + environment(env) + "_") || !secret) {
    throw Error("key mode");
  }
  if (
    !/^plink_[a-zA-Z0-9]+$/.test(row.session_id) ||
    !Object.hasOwn(prices, row.plan)
  ) return null;
  const read = async (path: string) => {
    const response = await request("https://api.razorpay.com/v1/" + path, {
      headers: { Authorization: "Basic " + btoa(key + ":" + secret) },
      redirect: "error",
      signal,
    });
    if (!response.ok) throw Error("Razorpay unavailable");
    return await response.json();
  };
  const link = await read("payment_links/" + row.session_id);
  const amount = row.expected_amount_minor ?? prices[row.plan];
  if (
    link.id !== row.session_id || link.status !== "paid" ||
    link.amount !== amount ||
    link.amount_paid !== amount || link.currency !== "INR" || !link.order_id ||
    !Array.isArray(link.payments) || link.payments.length !== 1
  ) return null;
  const receipt = link.payments[0]?.payment_id;
  if (typeof receipt !== "string" || !/^pay_[a-zA-Z0-9]+$/.test(receipt)) {
    return null;
  }
  const payment = await read("payments/" + receipt);
  const partial = payment.refund_status === "partial" &&
    Number.isSafeInteger(payment.amount_refunded) && payment.amount_refunded > 0 &&
    payment.amount_refunded < amount;
  if (
    payment.id !== receipt || payment.order_id !== link.order_id ||
    payment.amount !== amount ||
    payment.status !== "captured" || payment.captured !== true ||
    payment.currency !== "INR" ||
    (!partial && (payment.amount_refunded !== 0 || payment.refund_status != null))
  ) return null;
  return {
    p_provider: "razorpay",
    p_session: row.session_id,
    p_receipt: receipt,
    p_amount: amount,
    p_revoked: false,
    ...(partial ? { p_partial_snapshot: true } : {}),
  };
}

// Bound upstream work even on repeated syncs. The SQL receipt constraint handles cross-instance races.
const recent = new Map<string, number>();
export async function recoverRazorpay(db: SupabaseClient, buyer: string) {
  if (
    !Deno.env.get("RAZORPAY_KEY_ID") || !Deno.env.get("RAZORPAY_KEY_SECRET")
  ) return;
  const { data, error } = await db.from("payment_checkouts")
    .select("session_id,plan,expected_amount_minor,payment_grants()").eq("buyer", buyer).eq(
      "provider",
      "razorpay",
    )
    .is("payment_grants", null).gte(
      "created_at",
      new Date(Date.now() - 86400000).toISOString(),
    )
    .order("created_at", { ascending: false }).limit(5);
  if (error) throw Error("pending links unavailable");
  const signal = AbortSignal.timeout(4500);
  for (const row of data ?? []) {
    if (signal.aborted) break;
    if ((recent.get(row.session_id) ?? 0) > Date.now()) continue;
    if (recent.size >= 1024) recent.clear();
    recent.set(row.session_id, Date.now() + 15000);
    const event = await verifiedLink(row, undefined, undefined, signal);
    if (!event) continue;
    const result = await db.rpc("apply_web_payment", event);
    if (result.error) throw Error("grant failed");
  }
}
