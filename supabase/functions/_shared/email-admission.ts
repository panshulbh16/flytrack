/** Domain boundary for durable, atomic forwarding admission. No vendor SDK or HTTP dependency. */
export type EmailAdmissionResult =
  | { outcome: "accepted"; leaseId: string }
  | { outcome: "duplicate" }
  | { outcome: "sender_rate" }
  | { outcome: "in_progress" }
  | { outcome: "recovery_exhausted" };

export interface EmailAdmission {
  /** Reserves a unique-message slot or recovers the same hash, bounded to three lease generations. */
  claim(userId: string, messageHash: string | null): Promise<EmailAdmissionResult>;
  /** Failed imports may retry; successful imports remain deduplicated for seven days. */
  finish(leaseId: string, retryable: boolean): Promise<void>;
}
