import { assertEquals } from "@std/assert";
import { decideFromEvent, type BillingEvent } from "../_shared/application/billing.ts";
import { normalizeBillingEvent } from "./legacy/revenuecat-webhook.ts";

const now = new Date("2026-01-01");
const expiry = now.getTime() + 86_400_000;
const renewal: BillingEvent = { id: "renewal", type: "RENEWAL", entitlementId: "pro", expiresAt: expiry };
const adapters = {
  memory: renewal,
  revenueCat: normalizeBillingEvent({
    id: renewal.id, type: "RENEWAL", entitlement_id: "pro", expiration_at_ms: expiry,
    subscriber_attributes: { email: "fixture@example.invalid" },
  }),
};
for (const [adapter, event] of Object.entries(adapters)) {
  Deno.test(`${adapter} renewal grants the same term and excludes subscriber attributes`, () => {
    assertEquals("subscriber_attributes" in event, false);
    assertEquals(decideFromEvent(event, { plan: "free", proUntil: null }, { tripEnd: null, subExpiry: null }, now),
      { kind: "set", grant: expiry, reason: "pro_expiration" });
  });
}
