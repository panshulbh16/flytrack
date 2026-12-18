import { safeEqual } from "../../_shared/http.ts";
import { applyEvent, baseProductId, type BillingEvent, type BillingDeps, type BillingEventRow, type HttpResult } from "../../_shared/application/billing.ts";

/** RevenueCat webhook event (`body.event`). */
export interface RcEvent {
  id: string;
  type: string;
  app_user_id?: string | null;
  original_app_user_id?: string | null;
  product_id?: string | null;
  entitlement_ids?: string[] | null;
  entitlement_id?: string | null;
  purchased_at_ms?: number | null;
  expiration_at_ms?: number | null;
  event_timestamp_ms?: number | null;
  environment?: string | null;
  cancel_reason?: string | null;
  /** Store transaction of a purchase (and of the purchase a CANCELLATION / refund is about). */
  transaction_id?: string | null;
  original_transaction_id?: string | null;
  transferred_from?: string[] | null;
  transferred_to?: string[] | null;
  [key: string]: unknown;
}

export function normalizeBillingEvent(event: RcEvent): BillingEvent {
  return {
    id: event.id,
    type: event.type,
    accountId: event.app_user_id,
    productId: event.product_id,
    entitlementIds: event.entitlement_ids,
    entitlementId: event.entitlement_id,
    purchasedAt: event.purchased_at_ms,
    expiresAt: event.expiration_at_ms,
    occurredAt: event.event_timestamp_ms,
    cancelReason: event.cancel_reason,
    ...(typeof event.store === "string" && event.environment
      ? { transactionSource: event.store + ":" + event.environment } : {}),
    transactionId: event.transaction_id,
    originalTransactionId: event.original_transaction_id,
    fromAccounts: event.transferred_from,
    toAccounts: event.transferred_to,
  };
}

/** Event as stored: without subscriber_attributes (they can hold e-mail / phone numbers). */
export function eventRow(ev: RcEvent): BillingEventRow {
  const { subscriber_attributes: _attrs, ...payload } = ev;
  const iso = (ms: unknown) => typeof ms === "number" && Number.isFinite(ms) ? new Date(ms).toISOString() : null;
  return {
    id: ev.id,
    type: ev.type,
    app_user_id: ev.app_user_id ?? null,
    product_id: ev.product_id ? baseProductId(ev.product_id) : null,
    purchased_at: iso(ev.purchased_at_ms),
    expires_at: iso(ev.expiration_at_ms),
    environment: ev.environment ?? null,
    payload,
  };
}

/**
 * POST /revenuecat-webhook. `authorization` must equal REVENUECAT_WEBHOOK_AUTH (constant-time).
 * 200 for everything RevenueCat should not retry (duplicates, unknown users, ignored types);
 * 5xx only when applying failed, so the retry applies it again.
 */
export async function handleRevenueCatWebhook(
  deps: BillingDeps,
  webhookAuth: string | null | undefined,
  authorization: string | null,
  rawBody: string,
): Promise<HttpResult> {
  if (!webhookAuth) {
    deps.log("billing: REVENUECAT_WEBHOOK_AUTH not set");
    return { status: 503, body: { error: "not_configured" } };
  }
  if (!safeEqual(authorization ?? "", webhookAuth)) return { status: 401, body: { error: "unauthorized" } };

  let ev: RcEvent | undefined;
  try {
    ev = (JSON.parse(rawBody) as { event?: RcEvent })?.event;
  } catch {
    return { status: 400, body: { error: "bad_json" } };
  }
  if (!ev || typeof ev.id !== "string" || !ev.id || ev.id.length > 200 || typeof ev.type !== "string") {
    return { status: 400, body: { error: "bad_event" } };
  }
  if (ev.type === "TEST") return { status: 200, body: { ok: true, outcome: "test" } };

  if (await deps.store.beginEvent(eventRow(ev)) === "duplicate") {
    return { status: 200, body: { ok: true, outcome: "duplicate" } };
  }
  try {
    const outcome = await applyEvent(deps, normalizeBillingEvent(ev));
    await deps.store.finishEvent(ev.id, outcome);
    deps.log("billing: event", { eventId: ev.id, type: ev.type, outcome });
    return { status: 200, body: { ok: true, outcome } };
  } catch (e) {
    deps.log("billing: event failed", { eventId: ev.id, type: ev.type, error: String(e) });
    return { status: 500, body: { error: "apply_failed" } };
  }
}

