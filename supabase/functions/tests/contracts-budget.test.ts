import { assertEquals } from "@std/assert";
import { openGate, type BudgetGate } from "../_shared/budget-policy.ts";
import { supabaseBudgetGate } from "../_shared/infrastructure/supabase-budget-gate.ts";

const adapters: Record<string, BudgetGate> = {
  open: openGate,
  supabase: supabaseBudgetGate({
    rpc: (_fn, args) => Promise.resolve({
      error: null,
      data: { granted: true, units: args?.p_calls ?? 1, pressure: 0 },
    }),
  }),
};

for (const [name, gate] of Object.entries(adapters)) {
  Deno.test(name + " returns the requested class and charged units on a grant", async () => {
    const check = await gate.check("poll_free");
    assertEquals([check.granted, check.class, check.reason], [true, "poll_free", null]);
    const reservation = await gate.reserve({ budgetClass: "lookup" }, "flight_by_number", 3);
    assertEquals([reservation.granted, reservation.class, reservation.units, reservation.reason],
      [true, "lookup", 3, null]);
    await gate.report("flight_by_number", 200);
  });
}
