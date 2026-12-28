/** Notification delivery port. Platform options are opaque to application orchestration. */
export interface PushMessage {
  token: string;
  data?: Record<string, string>;
  android?: Record<string, unknown>;
  apns?: Record<string, unknown>;
}

export interface PushResult {
  ok: boolean;
  messageId?: string;
  invalidToken?: boolean; // device uninstalled / token rotated → delete it
  error?: string;
  dryRun?: boolean;
  retryable?: boolean;
}

export interface Pusher {
  /** When present, authorize after any transport setup and immediately before every delivery attempt. */
  send(message: PushMessage, canDeliver?: () => Promise<boolean>): Promise<PushResult>;
}

