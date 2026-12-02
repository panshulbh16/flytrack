// Provider quota protection (docs/LAUNCH_CORE_SPEC.md, workstream A). One gate in front of every provider
// HTTP request: the adapter calls `beforeCall`, which reserves units with the reserve_provider_units RPC.
// A refused reservation throws ProviderBudgetError before anything is sent. There is no refund.
import { ProviderError } from "./providers/provider.ts";

export type BudgetClass = "poll_pro" | "poll_free" | "search" | "route_search" | "lookup";
export type BudgetReason =
  | "kill_switch"
  | "breaker_open"
  | "month_budget"
  | "day_budget"
  | "class_reserve"
  | "bad_input"
  | "budget_unavailable";

export interface BudgetDecision {
  granted: boolean;
  reason: BudgetReason | null;
  class: BudgetClass;
  units: number;
  monthRemaining: number | null;
  dayRemaining: number | null;
  pressure: 0 | 1 | 2;
  retryAfterS: number | null;
}

export interface ProviderCallContext {
  budgetClass: BudgetClass;
  userId?: string | null;
  flightId?: string | null;
}

export interface BudgetGate {
  reserve(ctx: ProviderCallContext, endpoint: string, calls?: number): Promise<BudgetDecision>;
  check(cls: BudgetClass): Promise<BudgetDecision>;
  report(endpoint: string, status: number | null, remaining?: number | null, limit?: number | null): Promise<void>;
}

/** What every app shows when a search is refused by the budget. Never says "limit". */
export const BUDGET_MESSAGE = "Flight lookups are paused for a little while. Please try again later.";
/** Retry-After when the decision carries none (it always should). */
export const DEFAULT_RETRY_AFTER_S = 1800;

/** Thrown by the adapter when a reservation is refused. `status` is null, `retryable` false. */
export class ProviderBudgetError extends ProviderError {
  readonly code = "provider_budget";
  constructor(public readonly decision: BudgetDecision) {
    super(`provider_budget:${decision.reason ?? "refused"}`, null, false);
    this.name = "ProviderBudgetError";
  }
}

const REASONS: ReadonlySet<string> = new Set([
  "kill_switch", "breaker_open", "month_budget", "day_budget", "class_reserve", "bad_input", "budget_unavailable",
]);
const int = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? Math.trunc(v) : null);

/** Fail closed: the answer when the gate itself cannot be asked (database error, timeout, bad answer). */
export function unavailableDecision(cls: BudgetClass): BudgetDecision {
  return {
    granted: false, reason: "budget_unavailable", class: cls, units: 0,
    monthRemaining: null, dayRemaining: null, pressure: 0, retryAfterS: 300,
  };
}

/** The RPC's jsonb → BudgetDecision. Anything that is not a clear grant is a refusal. */
export function decisionFromRow(raw: unknown, cls: BudgetClass): BudgetDecision {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return unavailableDecision(cls);
  const o = raw as Record<string, unknown>;
  if (typeof o.granted !== "boolean") return unavailableDecision(cls);
  const reason = typeof o.reason === "string" && REASONS.has(o.reason) ? o.reason as BudgetReason : null;
  if (!o.granted && !reason) return unavailableDecision(cls);
  const p = int(o.pressure);
  return {
    granted: o.granted,
    reason: o.granted ? null : reason,
    class: cls,
    units: int(o.units) ?? 0,
    monthRemaining: int(o.month_remaining),
    dayRemaining: int(o.day_remaining),
    pressure: p === 1 || p === 2 ? p : 0,
    retryAfterS: int(o.retry_after_s),
  };
}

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

const granted = (cls: BudgetClass, units: number): BudgetDecision => ({
  granted: true, reason: null, class: cls, units, monthRemaining: null, dayRemaining: null, pressure: 0, retryAfterS: null,
});

/** Grants everything (mock provider, unit tests). */
export const openGate: BudgetGate = {
  reserve: (ctx, _endpoint, calls = 1) => Promise.resolve(granted(ctx.budgetClass, calls)),
  check: (cls) => Promise.resolve(granted(cls, 1)),
  report: () => Promise.resolve(),
};

/** 0 to 4, stable per flight, so deferred flights do not all wake in the same tick. */
export function deferJitterMinutes(flightId: string): number {
  let h = 0;
  for (let i = 0; i < flightId.length; i++) h = (h * 31 + flightId.charCodeAt(i)) >>> 0;
  return h % 5;
}

/**
 * Minutes to wait before a refused poll is tried again (without the per-flight jitter the caller adds):
 * breaker_open → the breaker's own time, 5 to 360; kill_switch → 60; budget_unavailable → 5;
 * day_budget / class_reserve / month_budget → the time the budget says, at most 120.
 */
export function budgetDeferMinutes(d: BudgetDecision, _now: Date): number {
  const viaRetry = Math.ceil((d.retryAfterS ?? DEFAULT_RETRY_AFTER_S) / 60);
  switch (d.reason) {
    case "breaker_open":
      return Math.min(Math.max(viaRetry, 5), 360);
    case "kill_switch":
      return 60;
    case "budget_unavailable":
      return 5;
    default:
      return Math.min(Math.max(viaRetry, 1), 120);
  }
}

/** How much longer the poll cadence gets under budget pressure. Lookups and searches are not scheduled. */
export function stretchFor(cls: BudgetClass, pressure: 0 | 1 | 2): number {
  if (cls === "poll_free") return pressure === 2 ? 3 : pressure === 1 ? 2 : 1;
  if (cls === "poll_pro") return pressure === 2 ? 1.5 : 1;
  return 1;
}

/** Reasons that stop a whole poll cycle before it claims anything. */
export function stopsPollCycle(d: BudgetDecision): boolean {
  return !d.granted &&
    (d.reason === "kill_switch" || d.reason === "breaker_open" || d.reason === "month_budget" ||
      d.reason === "budget_unavailable");
}
