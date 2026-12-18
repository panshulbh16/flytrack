// Compatibility facade. Application code should import application/billing.ts;
// production wiring and adapters live separately so domain tests never load a vendor SDK.
export * from "../../_shared/application/billing.ts";
export { revenueCatApi, RevenueCatError, RevenueCatSubscriptionProvider } from "./revenuecat.ts";
export { SupabaseBillingStore } from "../../_shared/infrastructure/supabase-billing-store.ts";

export * from "./revenuecat-webhook.ts";
import * as billing from "../../_shared/application/billing.ts";
import { normalizeBillingEvent, type RcEvent } from "./revenuecat-webhook.ts";
export function giftTransactionId(event: RcEvent) {
  return billing.giftTransactionId(normalizeBillingEvent(event));
}
export function decideFromEvent(event: RcEvent, current: billing.Entitlement, history: billing.EventHistory, now: Date) {
  return billing.decideFromEvent(normalizeBillingEvent(event), current, history, now);
}
export function applyEvent(deps: billing.BillingDeps, event: RcEvent) {
  return billing.applyEvent(deps, normalizeBillingEvent(event));
}
export function applyGiftEvent(deps: billing.BillingDeps, event: RcEvent) {
  return billing.applyGiftEvent(deps, normalizeBillingEvent(event));
}
