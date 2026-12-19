import { assertEquals, assertRejects } from "@std/assert";
import { verifiedLink } from "../_shared/infrastructure/razorpay-recovery.ts";

const env = (k: string) =>
  ({
    FLYTRACK_ENV: "local",
    BILLING_ENV: "sandbox",
    RAZORPAY_KEY_ID: "rzp_test_fake",
    RAZORPAY_KEY_SECRET: "fake",
  } as Record<string, string>)[k];
const row = { session_id: "plink_A", plan: "monthly" } as const;
const link = {
  id: "plink_A",
  order_id: "order_A",
  currency: "INR",
  amount: 39900,
  amount_paid: 39900,
  status: "paid",
  payments: [{ payment_id: "pay_A" }],
};
const payment = {
  id: "pay_A",
  order_id: "order_A",
  currency: "INR",
  amount: 39900,
  amount_refunded: 0,
  status: "captured",
  captured: true,
};
function mock(l = {}, p = {}): typeof fetch {
  return (url, options) => {
    assertEquals(options?.redirect, "error");
    if (url === "https://api.razorpay.com/v1/payment_links/plink_A") {
      return Promise.resolve(Response.json({ ...link, ...l }));
    }
    assertEquals(url, "https://api.razorpay.com/v1/payments/pay_A");
    return Promise.resolve(Response.json({ ...payment, ...p }));
  };
}
Deno.test("recovery binds a paid link to the exact captured order", async () => {
  assertEquals(await verifiedLink(row, env, mock()), {
    p_provider: "razorpay",
    p_session: "plink_A",
    p_receipt: "pay_A",
    p_amount: 39900,
    p_revoked: false,
  });
});
Deno.test("recovery rejects a different link, wrong price, partial or pending payment", async () => {
  for (
    const patch of [
      { id: "plink_B" },
      { amount: 9900 },
      { amount_paid: 100 },
      { currency: "USD" },
      { status: "created" },
      { payments: [] },
      { payments: [{ payment_id: "../../" }] },
    ]
  ) {
    assertEquals(await verifiedLink(row, env, mock(patch)), null);
  }
});
Deno.test("recovery rejects refund, mismatched order or receipt and non-captured funds", async () => {
  for (
    const patch of [
      { id: "pay_B" },
      { order_id: "order_B" },
      { amount: 99 },
      { amount_refunded: 1 },
      { refund_status: "full" },
      { captured: false },
      { currency: "USD" },
      { status: "authorized" },
    ]
  ) {
    assertEquals(await verifiedLink(row, env, mock({}, patch)), null);
  }
});
Deno.test("recovery never sends a live key from staging", async () => {
  await assertRejects(() =>
    verifiedLink(
      row,
      (k) => k === "RAZORPAY_KEY_ID" ? "rzp_live_fake" : env(k),
      mock(),
    )
  );
});

Deno.test("recovery preserves a partially refunded pass and flags it for review", async () => {
  const partial = { refund_status: "partial", amount_refunded: 10000 };
  const event = await verifiedLink(row, env, mock({}, partial));
  assertEquals(event?.p_partial_snapshot, true);
  assertEquals(event?.p_revoked, false);
  assertEquals(event?.p_amount, 39900);
  for (const amount_refunded of [0, -1, 0.5, 39900, 40000]) {
    assertEquals(
      await verifiedLink(row, env, mock({}, { ...partial, amount_refunded })),
      null,
    );
  }
});

Deno.test("yearly recovery uses the checkout quote before and after repricing", async () => {
  for (const amount of [199900, 299900]) {
    const checkout = { ...row, plan: "yearly" as const, expected_amount_minor: amount };
    const paid = mock({ amount, amount_paid: amount }, { amount });
    assertEquals((await verifiedLink(checkout, env, paid))?.p_amount, amount);
    assertEquals(await verifiedLink({ ...checkout, expected_amount_minor: 49900 }, env, paid), null);
  }
});
