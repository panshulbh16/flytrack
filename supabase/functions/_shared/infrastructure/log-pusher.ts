import type { PushMessage as FcmMessage, Pusher, PushResult } from "../domain/notifications.ts";

/** Logs instead of sending. Used locally, in tests and in the simulator. */
export class LogPusher implements Pusher {
  sent: FcmMessage[] = [];
  constructor(private readonly verbose = false) {}
  async send(message: FcmMessage, canDeliver?: () => Promise<boolean>): Promise<PushResult> {
    if (canDeliver && !await canDeliver()) return { ok: false, retryable: false, error: "access_ended" };
    this.sent.push(message);
    if (this.verbose) console.log("[push:dry-run] notification suppressed");
    return { ok: true, dryRun: true, messageId: `dry-${this.sent.length}` };
  }
}

/** Push not configured: every send FAILS loudly (logged in push_log) instead of pretending to succeed. */
export class UnconfiguredPusher implements Pusher {
  send(): Promise<PushResult> {
    console.error("[push] FCM_SERVICE_ACCOUNT_JSON is not set — alert NOT delivered");
    return Promise.resolve({ ok: false, error: "push_not_configured" });
  }
}

