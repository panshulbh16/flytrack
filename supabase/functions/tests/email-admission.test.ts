import { assertEquals, assertRejects } from "@std/assert";
import { supabaseEmailAdmission } from "../_shared/supabase-email-admission.ts";

Deno.test("email admission adapter normalizes results and never silently accepts storage failures", async () => {
  for (const outcome of ["duplicate", "sender_rate", "in_progress", "recovery_exhausted"] as const) {
    const admission = supabaseEmailAdmission({ rpc: () => Promise.resolve({ data: { outcome }, error: null }) });
    assertEquals(await admission.claim("user-a", "hash"), { outcome });
  }
  const calls: [string, Record<string, unknown>][] = [];
  const admission = supabaseEmailAdmission({ rpc: (name, args) => {
    calls.push([name, args]);
    return Promise.resolve({ data: { outcome: "accepted", lease_id: "lease" }, error: null });
  } });
  assertEquals(await admission.claim("user-a", null), { outcome: "accepted", leaseId: "lease" });
  await admission.finish("lease", false);
  assertEquals(calls, [
    ["claim_forwarded_email", { p_user: "user-a", p_hash: null }],
    ["finish_forwarded_email", { p_lease: "lease", p_retryable: false }],
  ]);
  for (const data of [null, {}, { outcome: "accepted" }, { outcome: "accepted", lease_id: "" }, { outcome: "unexpected" }]) {
    const bad = supabaseEmailAdmission({ rpc: () => Promise.resolve({ data, error: null }) });
    await assertRejects(() => bad.claim("user-a", null), Error, "invalid email admission response");
  }
  const failed = supabaseEmailAdmission({ rpc: () => Promise.resolve({ data: null, error: { message: "unavailable" } }) });
  await assertRejects(() => failed.claim("user-a", null), Error, "claim_forwarded_email");
  await assertRejects(() => failed.finish("lease", true), Error, "finish_forwarded_email");
});
