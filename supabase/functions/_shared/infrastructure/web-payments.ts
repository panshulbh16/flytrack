import { safeEqual } from "../http.ts";

export const prices = { single: 9900, monthly: 39900, yearly: 299900 } as const;
export type Plan = keyof typeof prices;
export type Provider = "razorpay" | "dodo";
type Env = (name: string) => string | undefined;
const read: Env = (name) => Deno.env.get(name);
function required(value: string | undefined) {
  if (!value?.trim()) throw Error("payment configuration missing");
  return value.trim();
}
function secret(provider: Provider, env: Env) {
  return required(
    env(
      provider === "dodo" ? "DODO_WEBHOOK_SECRET" : "RAZORPAY_WEBHOOK_SECRET",
    ),
  );
}
function identifier(value: unknown) {
  if (typeof value !== "string" || !/^[-_a-zA-Z0-9]{1,180}$/.test(value)) {
    throw Error("invalid provider reference");
  }
  return value;
}
export function environment(env: Env = read) {
  const mode = env("BILLING_ENV");
  if (
    mode === "sandbox" &&
    ["staging", "local"].includes(env("FLYTRACK_ENV") ?? "")
  ) return "test";
  if (mode === "live" && env("FLYTRACK_ENV") === "production") return "live";
  throw Error("billing environment disabled");
}
export async function checkout(
  provider: Provider,
  plan: Plan,
  env: Env = read,
  request = fetch,
) {
  const mode = environment(env);
  secret(provider, env);
  const id = crypto.randomUUID();
  const razor = provider === "razorpay";
  const key = razor
    ? required(env("RAZORPAY_KEY_ID"))
    : required(env("DODO_API_KEY"));
  if (razor && !key.startsWith("rzp_" + mode + "_")) {
    throw Error("wrong key mode");
  }
  const auth = razor
    ? "Basic " + btoa(key + ":" + required(env("RAZORPAY_KEY_SECRET")))
    : "Bearer " + key;
  const endpoint = razor
    ? "https://api.razorpay.com/v1/payment_links"
    : "https://" + mode + ".dodopayments.com/checkouts";
  const product = razor
    ? null
    : identifier(env("DODO_" + plan.toUpperCase() + "_PRODUCT_ID"));
  if (product) {
    const productRes = await request(
      "https://" + mode + ".dodopayments.com/products/" + product,
      {
        headers: { Authorization: auth },
        redirect: "error",
        signal: AbortSignal.timeout(8000),
      },
    );
    if (!productRes.ok) throw Error("product unavailable");
    const item = await productRes.json();
    const price = item.price;
    if (
      item.product_id !== product || item.is_recurring ||
      price?.type !== "one_time_price" ||
      price.price !== prices[plan] || price.currency !== "INR" ||
      price.pay_what_you_want ||
      price.tax_inclusive !== true
    ) throw Error("product configuration mismatch");
  }
  const body = razor
    ? {
      amount: prices[plan],
      currency: "INR",
      accept_partial: false,
      reference_id: id,
      description: "FlightNudge " + plan + " pass",
      expire_by: Math.floor(Date.now() / 1000) + 1800,
    }
    : {
      product_cart: [{ product_id: product, quantity: 1 }],
      billing_currency: "INR",
      feature_flags: {
        allow_currency_selection: false,
        allow_discount_code: false,
      },
      metadata: { checkout: id },
      return_url: mode === "test"
        ? env("DODO_RETURN_URL")
        : "https://flightnudge.com/pro/?return=1",
    };
  const res = await request(endpoint, {
    method: "POST",
    redirect: "error",
    headers: { Authorization: auth, "Content-Type": "application/json" },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(10000),
  });
  if (!res.ok) throw Error("checkout unavailable");
  const data = await res.json();
  const url = new URL(razor ? data.short_url : data.checkout_url);
  const hosts = razor
    ? ["rzp.io", "rzp.lt", "razorpay.com"]
    : ["checkout.dodopayments.com", "test.checkout.dodopayments.com"];
  if (
    url.protocol !== "https:" || !hosts.includes(url.hostname) ||
    url.username || url.password || url.port
  ) {
    throw Error("invalid checkout origin");
  }
  return {
    session: identifier(razor ? data.id : data.session_id),
    url: url.href,
  };
}

const utf8 = new TextEncoder();
async function sign(key: Uint8Array<ArrayBuffer>, message: string) {
  const h = await crypto.subtle.importKey(
    "raw",
    key,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  return new Uint8Array(
    await crypto.subtle.sign("HMAC", h, utf8.encode(message)),
  );
}
export async function authentic(
  provider: Provider,
  headers: Headers,
  raw: string,
  env: Env = read,
  now = Date.now(),
) {
  environment(env);
  const key = secret(provider, env);
  if (provider === "razorpay") {
    const digest = await sign(utf8.encode(key), raw);
    return safeEqual(digest.toHex(), headers.get("x-razorpay-signature") ?? "");
  }
  const ts = headers.get("webhook-timestamp"), id = headers.get("webhook-id");
  if (
    !ts || !id || !/^\d+$/.test(ts) || Math.abs(Number(ts) - now / 1000) > 300
  ) return false;
  const bytes = Uint8Array.fromBase64(key.replace(/^whsec_/, ""));
  const mac = (await sign(bytes, id + "." + ts + "." + raw)).toBase64();
  return (headers.get("webhook-signature") ?? "").split(" ").some((v) =>
    safeEqual("v1," + mac, v)
  );
}

// Only consume authenticated, final payment events. Never trust a redirect, email or client user ID.
export function paymentEvent(provider: Provider, raw: string) {
  const e = JSON.parse(raw);
  const razor = provider === "razorpay";
  const event = razor ? e.event : e.type;
  if (
    event === (razor ? "refund.processed" : "refund.succeeded") ||
    event === (razor ? "payment.dispute.lost" : "dispute.lost")
  ) {
    const refund = razor
      ? (e.payload.refund ?? e.payload.dispute).entity
      : e.data;
    if (event === "refund.processed" || event === "refund.succeeded") {
      const amount = refund.amount;
      const inr = refund.currency === "INR" && Number.isSafeInteger(amount) && amount > 0;
      // Do not turn an incomplete or foreign-currency amount into a full refund.
      return {
        p_provider: provider,
        p_receipt: identifier(refund.payment_id),
        p_revoked: true,
        p_refund_id: identifier(razor ? refund.id : refund.refund_id),
        p_refund_amount: inr ? amount : null,
        p_reported_full: !razor && refund.is_partial === false,
      };
    }
    return {
      p_provider: provider,
      p_receipt: identifier(refund.payment_id),
      p_revoked: true,
    };
  }
  if (event !== (razor ? "payment_link.paid" : "payment.succeeded")) {
    return null;
  }
  const payment = razor ? e.payload.payment.entity : e.data;
  const link = razor ? e.payload.payment_link.entity : null;
  if (
    payment.currency !== "INR" ||
    payment.status !== (razor ? "captured" : "succeeded") ||
    (razor &&
      (link.status !== "paid" || link.amount_paid !== payment.amount ||
        link.currency !== "INR")) ||
    (!razor && payment.subscription_id)
  ) throw Error("unsettled or invalid payment");
  const amount = razor ? payment.amount : payment.total_amount;
  if (!Number.isSafeInteger(amount) || amount <= 0) {
    throw Error("invalid amount");
  }
  return {
    p_provider: provider,
    p_receipt: identifier(razor ? payment.id : payment.payment_id),
    p_revoked: false,
    p_session: identifier(razor ? link.id : payment.checkout_session_id),
    p_amount: amount,
  };
}
