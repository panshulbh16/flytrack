// Billing composition root. Changing an adapter never requires changing entitlement use cases.
import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import type { BillingDeps } from "./application/billing.ts";
import { SupabaseBillingStore } from "./infrastructure/supabase-billing-store.ts";
import { log } from "./http.ts";

export function buildBillingDeps(
  db: SupabaseClient,
): BillingDeps {
  return {
    store: new SupabaseBillingStore(db),
    subscriptions: null,
    rc: null,
    now: () => new Date(),
    log,
  };
}
