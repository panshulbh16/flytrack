import type { EmailAdmission, EmailAdmissionResult } from "./email-admission.ts";

/** Only the RPC surface this adapter needs; tests can substitute it without the Supabase SDK. */
export interface EmailAdmissionRpc {
  rpc(name: string, args: Record<string, unknown>): PromiseLike<{ data: unknown; error: { message: string } | null }>;
}

export function supabaseEmailAdmission(client: EmailAdmissionRpc): EmailAdmission {
  return {
    async claim(userId, messageHash): Promise<EmailAdmissionResult> {
      const { data, error } = await client.rpc("claim_forwarded_email", { p_user: userId, p_hash: messageHash });
      if (error) throw new Error(`claim_forwarded_email: ${error.message}`);
      if (!data || typeof data !== "object") throw new Error("invalid email admission response");
      const row = data as Record<string, unknown>;
      if (row.outcome === "accepted" && typeof row.lease_id === "string" && row.lease_id) {
        return { outcome: "accepted", leaseId: row.lease_id };
      }
      if (row.outcome === "duplicate" || row.outcome === "sender_rate" || row.outcome === "in_progress" || row.outcome === "recovery_exhausted") return { outcome: row.outcome };
      throw new Error("invalid email admission response");
    },
    async finish(leaseId, retryable) {
      const { error } = await client.rpc("finish_forwarded_email", { p_lease: leaseId, p_retryable: retryable });
      if (error) throw new Error(`finish_forwarded_email: ${error.message}`);
    },
  };
}
