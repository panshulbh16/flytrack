import { grantFromSubscriber, TRIP_PASS_PRODUCTS } from "../../_shared/application/billing.ts";
import type { Grant, RcSubscriber, RevenueCatApi, SubscriptionProvider } from "../../_shared/application/billing.ts";
import { IntegrationError } from "../../_shared/domain/integration-error.ts";

/** Preserved error type/status for callers predating normalized integration failures. */
export class RevenueCatError extends IntegrationError {
  constructor(status: number, _message?: string) {
    super("subscriptions", status === 401 || status === 403 ? "unauthorized" : status === 404 ? "not_found" : status === 429 ? "rate_limited" : status >= 500 ? "unavailable" : "invalid_response", status === 429 || status >= 500, status);
    this.name = "RevenueCatError";
  }
}


function record(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function timestamp(value: unknown): boolean {
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d+)?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)$/.test(value) || !Number.isFinite(Date.parse(value))) return false;
  const date = value.slice(0, 10);
  const calendar = new Date(`${date}T00:00:00Z`);
  return Number.isFinite(calendar.getTime()) && calendar.toISOString().slice(0, 10) === date;
}

/** Missing provider fields are outages, never evidence that a paid grant ended or became lifetime. */
function subscriberFromResponse(value: unknown): RcSubscriber {
  const invalid = () => { throw new IntegrationError("subscriptions", "invalid_response", true, 502); };
  if (!record(value) || !record(value.entitlements)) return invalid();
  if (Object.hasOwn(value.entitlements, "pro")) {
    const pro = value.entitlements.pro;
    if (!record(pro) || !Object.hasOwn(pro, "expires_date")) return invalid();
    if (pro.expires_date !== null && !timestamp(pro.expires_date)) return invalid();
    if (pro.grace_period_expires_date != null && !timestamp(pro.grace_period_expires_date)) return invalid();
  }
  // Both maps are authoritative inputs to grantFromSubscriber. A truncated map is not proof
  // that purchases disappeared; only an explicit empty object establishes no purchases.
  if (!record(value.non_subscriptions)) return invalid();
  for (const product of TRIP_PASS_PRODUCTS) {
    if (!Object.hasOwn(value.non_subscriptions, product)) continue;
    const purchases = value.non_subscriptions[product];
    if (!Array.isArray(purchases) || purchases.some((purchase) => !record(purchase) || !timestamp(purchase.purchase_date))) return invalid();
  }
  return value as RcSubscriber;
}

/** Read-only REST adapter. Webhook delivery owns retries so failed writes are never hidden. */
export function revenueCatApi(secretApiKey: string, fetchFn: typeof fetch = fetch, base = "https://api.revenuecat.com/v1"): RevenueCatApi {
  return {
    async getSubscriber(appUserId) {
      let res: Response;
      try {
        res = await fetchFn(`${base}/subscribers/${encodeURIComponent(appUserId)}`, {
          headers: { authorization: `Bearer ${secretApiKey}`, accept: "application/json" },
          signal: AbortSignal.timeout(10_000),
        });
      } catch (error) {
        throw new IntegrationError("subscriptions", error instanceof DOMException && ["TimeoutError", "AbortError"].includes(error.name) ? "timeout" : "unavailable", true);
      }
      if (!res.ok) {
        await res.body?.cancel();
        throw new RevenueCatError(res.status);
      }
      try {
        const body = await res.json();
        return subscriberFromResponse(body?.subscriber);
      } catch {
        throw new IntegrationError("subscriptions", "invalid_response", true, 502);
      }
    },
  };
}

/** Converts vendor wire data at the infrastructure edge, before the application sees it. */
export class RevenueCatSubscriptionProvider implements SubscriptionProvider {
  constructor(private readonly api: RevenueCatApi) {}
  async getGrant(userId: string): Promise<Grant> {
    return grantFromSubscriber(subscriberFromResponse(await this.api.getSubscriber(userId)));
  }
}
