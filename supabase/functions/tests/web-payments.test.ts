import { assert, assertEquals, assertRejects, assertThrows } from "@std/assert";
import { authentic, checkout, environment, paymentEvent } from "../_shared/infrastructure/web-payments.ts";
const config: Record<string, string> = {
  FLYTRACK_ENV: "local",
  BILLING_ENV: "sandbox",
  RAZORPAY_KEY_ID: "rzp_test_example",
  RAZORPAY_KEY_SECRET: "test",
  RAZORPAY_WEBHOOK_SECRET: "test",
  DODO_API_KEY: "test",
  DODO_WEBHOOK_SECRET: "whsec_dGVzdA==",
  DODO_MONTHLY_PRODUCT_ID: "pdt_test",
};
const env = (k: string) => config[k];
const razorPayload = JSON.stringify({
  event: "payment_link.paid",
  payload: {
    payment_link: { entity: { id: "plink_1", status: "paid", amount_paid: 9900, currency: "INR" } },
    payment: { entity: { id: "pay_1", amount: 9900, status: "captured", currency: "INR" } },
  },
});
const dodoPayload = JSON.stringify({
  type: "payment.succeeded",
  data: {
    payment_id: "pay_2",
    checkout_session_id: "cks_1",
    total_amount: 39900,
    status: "succeeded",
    currency: "INR",
  },
});
Deno.test("Razorpay creates precise fixed INR links and rejects unexpected hosts", async () => {
  const result = await checkout("razorpay", "yearly", env, (_url, options) => {
    const body = JSON.parse(String(options?.body));
    assertEquals(body.amount, 299900);
    assertEquals(body.currency, "INR");
    assertEquals(body.accept_partial, false);
    return Promise.resolve(Response.json({ id: "plink_test", short_url: "https://rzp.io/a" }));
  });
  assertEquals(result.session, "plink_test");
  await assertRejects(() =>
    checkout(
      "razorpay",
      "single",
      env,
      () => Promise.resolve(Response.json({ id: "x", short_url: "https://rzp.io.example.org" })),
    )
  );
});
Deno.test("Dodo validates fixed, tax-inclusive one-time catalog prices before checkout", async () => {
  const item = {
    product_id: "pdt_test",
    price: { type: "one_time_price", price: 39900, currency: "INR", tax_inclusive: true },
  };
  const result = await checkout("dodo", "monthly", env, (url, options) => {
    if (String(url).endsWith("/products/pdt_test")) return Promise.resolve(Response.json(item));
    assertEquals(String(url), "https://test.dodopayments.com/checkouts");
    assertEquals(JSON.parse(String(options?.body)).product_cart, [{ product_id: "pdt_test", quantity: 1 }]);
    return Promise.resolve(
      Response.json({ session_id: "cks_test", checkout_url: "https://test.checkout.dodopayments.com/a" }),
    );
  });
  assertEquals(result.session, "cks_test");
  item.price.price = 999;
  await assertRejects(() => checkout("dodo", "monthly", env, () => Promise.resolve(Response.json(item))));
});
Deno.test("Webhooks require original bytes and Dodo signed timestamp", async () => {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode("test"),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sign = async (raw: string) =>
    new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(raw)));
  const razor = new Headers({ "x-razorpay-signature": (await sign(razorPayload)).toHex() });
  assert(await authentic("razorpay", razor, razorPayload, env));
  assert(!await authentic("razorpay", razor, razorPayload + " ", env));
  const dodo = new Headers({
    "webhook-timestamp": "1234",
    "webhook-id": "evt",
    "webhook-signature": "v1," + (await sign("evt.1234." + dodoPayload)).toBase64(),
  });
  assert(await authentic("dodo", dodo, dodoPayload, env, 1234000));
  assert(!await authentic("dodo", dodo, dodoPayload, env, 1600000));
  assert(!await authentic("dodo", dodo, dodoPayload + " ", env, 1234000));
  assertThrows(() => environment((k) => k === "FLYTRACK_ENV" ? "production" : env(k)));
});
Deno.test("Only final INR payment or refund events enter the ledger", () => {
  assertEquals(paymentEvent("razorpay", razorPayload)?.p_session, "plink_1");
  assertEquals(paymentEvent("dodo", dodoPayload)?.p_session, "cks_1");
  assertEquals(paymentEvent("dodo", '{"type":"payment.failed"}'), null);
  assertThrows(() => paymentEvent("razorpay", razorPayload.replace("captured", "authorized")));
  assertThrows(() => paymentEvent("dodo", dodoPayload.replace("INR", "USD")));
  assertEquals(paymentEvent("dodo", '{"type":"refund.succeeded","data":{"payment_id":"pay_2","refund_id":"ref_2","is_partial":false}}')?.p_revoked, true);
  assertEquals(
    paymentEvent("razorpay", '{"event":"refund.processed","payload":{"refund":{"entity":{"payment_id":"pay_1","id":"rfnd_1","amount":4900,"currency":"INR"}}}}')
      ?.p_receipt,
    "pay_1",
  );
});
