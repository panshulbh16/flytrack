// Compatibility entry point. Application/domain code imports budget-policy.ts directly.
export * from "./budget-policy.ts";
export { supabaseBudgetGate } from "./infrastructure/supabase-budget-gate.ts";
export type { BudgetRpcClient } from "./infrastructure/supabase-budget-gate.ts";
