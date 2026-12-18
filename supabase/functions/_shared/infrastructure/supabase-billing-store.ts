import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import { PRO_PRODUCTS, SETS_EXPIRY, TRIP_PASS_PRODUCTS } from "../application/billing.ts";
import type { BillingStore, BillingEventRow, ProfileBilling, Entitlement, GiftCodeResult, VoidGiftResult, RedeemedGift } from "../application/billing.ts";

function parseMs(iso: string | null | undefined): number | null {
  if (!iso) return null;
  const value = Date.parse(iso);
  return Number.isNaN(value) ? null : value;
}

// ---------- Supabase storage ----------------------------------------------------------------------

export class SupabaseBillingStore implements BillingStore {
  constructor(private readonly db: SupabaseClient) {}

  async beginEvent(row: BillingEventRow): Promise<"new" | "duplicate"> {
    const ins = await this.db.from("billing_events").upsert(row, { onConflict: "id", ignoreDuplicates: true }).select(
      "id",
    );
    if (ins.error) throw new Error(`billing_events insert: ${ins.error.message}`);
    if (ins.data?.length) return "new";
    const prev = await this.db.from("billing_events").select("processed_at").eq("id", row.id).maybeSingle();
    if (prev.error) throw new Error(`billing_events read: ${prev.error.message}`);
    // Recorded but never applied (an earlier attempt failed): apply it now.
    return prev.data?.processed_at ? "duplicate" : "new";
  }

  async finishEvent(id: string, outcome: string) {
    const { error } = await this.db.from("billing_events")
      .update({ processed_at: new Date().toISOString(), outcome }).eq("id", id);
    if (error) throw new Error(`billing_events finish: ${error.message}`);
  }

  async getProfile(userId: string): Promise<ProfileBilling | null> {
    const { data, error } = await this.db.from("profiles").select("plan, pro_until, trial_flight_id")
      .eq("id", userId).maybeSingle();
    if (error) throw new Error(`profiles read: ${error.message}`);
    if (!data) return null;
    const r = data as { plan: string; pro_until: string | null; trial_flight_id: string | null };
    return {
      plan: r.plan === "pro" ? "pro" : "free",
      proUntil: r.pro_until ? new Date(r.pro_until) : null,
      trialFlightId: r.trial_flight_id,
    };
  }

  async writeEntitlement(userId: string, e: Entitlement) {
    const { error } = await this.db.from("profiles")
      .update({ plan: e.plan, pro_until: e.proUntil?.toISOString() ?? null }).eq("id", userId);
    if (error) throw new Error(`profiles write: ${error.message}`);
  }

  async latestTripPassPurchase(userId: string): Promise<number | null> {
    const { data, error } = await this.db.from("billing_events").select("purchased_at")
      .eq("type", "NON_RENEWING_PURCHASE").in("product_id", [...TRIP_PASS_PRODUCTS]).eq("app_user_id", userId)
      .not("processed_at", "is", null).not("purchased_at", "is", null)
      .order("purchased_at", { ascending: false }).limit(1);
    if (error) throw new Error(`billing_events trip: ${error.message}`);
    const at = (data as { purchased_at: string }[] | null)?.[0]?.purchased_at;
    return at ? Date.parse(at) : null;
  }

  async recordSingleFlight(txn: string, buyer: string | null, refund: boolean) {
    const { error } = await this.db.rpc("record_single_flight", {
      p_txn: txn, p_buyer: buyer, p_refund: refund,
    });
    if (error) throw new Error("Could not record single-flight transaction: " + error.message);
  }

  async createGiftCode(purchaserId: string, productId: string, days: number, txn: string) {
    const { data, error } = await this.db.rpc("create_gift_code", {
      p_purchaser: purchaserId,
      p_product: productId,
      p_days: days,
      p_txn: txn,
    });
    if (error) throw new Error(`create_gift_code: ${error.message}`);
    return (data as GiftCodeResult | null) ?? null;
  }

  async voidGiftCode(txn: string): Promise<VoidGiftResult> {
    const { data, error } = await this.db.rpc("void_gift_code", { p_txn: txn });
    if (error) throw new Error(`void_gift_code: ${error.message}`);
    return data as VoidGiftResult;
  }

  async redeemedGifts(userId: string): Promise<RedeemedGift[]> {
    const { data, error } = await this.db.rpc("redeemed_gifts", { p_user: userId });
    if (error) throw new Error(`redeemed_gifts: ${error.message}`);
    const out: RedeemedGift[] = [];
    for (const r of (data ?? []) as { redeemed_at?: string; starts_at?: string; days?: number }[]) {
      const redeemedAt = parseMs(r.redeemed_at), startsAt = parseMs(r.starts_at);
      if (redeemedAt === null || typeof r.days !== "number") continue;
      out.push({ redeemedAt, startsAt: startsAt ?? redeemedAt, days: r.days });
    }
    return out;
  }

  async latestSubscriptionExpiry(userId: string): Promise<number | null> {
    const { data, error } = await this.db.from("billing_events").select("expires_at")
      .in("type", [...SETS_EXPIRY]).in("product_id", [...PRO_PRODUCTS]).eq("app_user_id", userId)
      .not("processed_at", "is", null).not("expires_at", "is", null)
      .order("expires_at", { ascending: false }).limit(1);
    if (error) throw new Error(`billing_events sub: ${error.message}`);
    const at = (data as { expires_at: string }[] | null)?.[0]?.expires_at;
    return at ? Date.parse(at) : null;
  }
}
