import { decisionFromRow, unavailableDecision } from "../budget-policy.ts";
import type { BudgetClass, BudgetGate } from "../budget-policy.ts";

/** The part of a Supabase client the gate needs (so tests can pass a fake). */
export interface BudgetRpcClient {
  rpc(fn: string, args?: Record<string, unknown>): PromiseLike<{ data: unknown; error: { message: string } | null }>;
}

const RPC_TIMEOUT_MS = 4_000;

async function callRpc(db: BudgetRpcClient, fn: string, args: Record<string, unknown>): Promise<unknown> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new Error(`${fn}: timeout`)), RPC_TIMEOUT_MS);
  });
  try {
    const { data, error } = await Promise.race([Promise.resolve(db.rpc(fn, args)), timeout]);
    if (error) throw new Error(`${fn}: ${error.message}`);
    return data;
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }
}

/** The three RPCs of migration 43. Reserve and check fail closed; report never throws. */
export function supabaseBudgetGate(
  db: BudgetRpcClient,
  log: (msg: string, extra?: Record<string, unknown>) => void = () => {},
): BudgetGate {
  return {
    async reserve(ctx, endpoint, calls = 1) {
      try {
        const data = await callRpc(db, "reserve_provider_units", {
          p_class: ctx.budgetClass,
          p_endpoint: endpoint,
          p_calls: calls,
          p_user: ctx.userId ?? null,
          p_flight: ctx.flightId ?? null,
        });
        return decisionFromRow(data, ctx.budgetClass);
      } catch (e) {
        log("budget reserve failed", { error: e instanceof Error ? e.message : "error" });
        return unavailableDecision(ctx.budgetClass);
      }
    },
    async check(cls) {
      try {
        return decisionFromRow(await callRpc(db, "provider_budget_check", { p_class: cls }), cls);
      } catch (e) {
        log("budget check failed", { error: e instanceof Error ? e.message : "error" });
        return unavailableDecision(cls);
      }
    },
    async report(endpoint, status, remaining = null, limit = null) {
      try {
        await callRpc(db, "report_provider_result", {
          p_endpoint: endpoint,
          p_status: status,
          p_remaining: remaining,
          p_limit: limit,
        });
      } catch (e) {
        log("budget report failed", { error: e instanceof Error ? e.message : "error" });
      }
    },
  };
}

