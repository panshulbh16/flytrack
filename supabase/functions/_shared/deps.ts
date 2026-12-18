import { supabaseBudgetGate } from "./infrastructure/supabase-budget-gate.ts";
import { type BudgetClass, type BudgetGate, openGate, ProviderBudgetError } from "./budget-policy.ts";
import { DEFAULT_CONFIG, type Deps } from "./engine.ts";
import { pusherFromEnv } from "./notification-deps.ts";
import { log } from "./http.ts";
import { sendPendingOpsAlerts } from "./ops-alerts.ts";
import { providerFromEnv } from "./providers/index.ts";
import { serviceClient, SupabaseRepo } from "./supabase-repo.ts";

/** Which gate a provider gets: the real one, except the mock (unless BUDGET_ENFORCE_MOCK=true) and "unconfigured". */
export function chooseGate(
  providerName: string,
  env: (k: string) => string | undefined,
  real: () => BudgetGate,
): BudgetGate {
  if (providerName === "unconfigured") return openGate; // it refuses every call itself; nothing to spend
  if (providerName === "mock" && env("BUDGET_ENFORCE_MOCK") !== "true") return openGate;
  return real();
}

/**
 * Production wiring. A fresh provider per call so onCall can carry request context (userId).
 * Every provider HTTP request first reserves budget units (docs/LAUNCH_CORE_SPEC.md A.3): `beforeCall`
 * throws ProviderBudgetError when the reservation is refused, and fails closed when the gate cannot be asked.
 */
export function buildDeps(opts: { userId?: string; budgetClass?: BudgetClass } = {}): Deps {
  const db = serviceClient();
  const repo = new SupabaseRepo(db);
  const provider = providerFromEnv();
  const budget = chooseGate(provider.name, (k) => Deno.env.get(k), () => supabaseBudgetGate(db, log));

  // Reports and cost-log rows still in flight. The next reservation waits for them, so a 429 has opened the
  // breaker before a retry asks again.
  let pending: Promise<unknown> = Promise.resolve();
  provider.beforeCall = async ({ endpoint, ctx }) => {
    await pending;
    const decision = await budget.reserve(
      ctx ?? { budgetClass: opts.budgetClass ?? "lookup", userId: opts.userId ?? null },
      endpoint,
    );
    if (!decision.granted) throw new ProviderBudgetError(decision);
    return decision;
  };
  provider.onCall = (info) => {
    pending = Promise.allSettled([
      pending,
      budget.report(info.endpoint, info.status, info.remaining ?? null, info.limit ?? null),
      repo.logProviderCall({
        provider: provider.name,
        endpoint: info.endpoint,
        status: info.status,
        units: info.units,
        durationMs: info.durationMs,
        userId: info.ctx?.userId ?? opts.userId ?? null,
        flightId: info.ctx?.flightId ?? null,
        budgetClass: info.ctx?.budgetClass ?? opts.budgetClass ?? null,
        reservedUnits: info.reservedUnits ?? null,
      }),
    ]);
  };
  const base = Deno.env.get("SUPABASE_URL");
  const hookSecret = Deno.env.get("WEBHOOK_SECRET");
  return {
    repo,
    provider,
    pusher: pusherFromEnv(),
    now: () => new Date(),
    config: {
      ...DEFAULT_CONFIG,
      webhookCallbackUrl: base && hookSecret
        ? `${base}/functions/v1/provider-webhook?token=${encodeURIComponent(hookSecret)}`
        : null,
    },
    log,
    budget,
    sendOpsAlerts: () => sendPendingOpsAlerts(db, (k) => Deno.env.get(k), fetch, log),
    settle: async () => {
      await pending;
    },
  };
}
