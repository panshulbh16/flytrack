import type { Pusher } from "./domain/notifications.ts";
import { FcmPusher } from "./infrastructure/fcm.ts";
import { LogPusher, UnconfiguredPusher } from "./infrastructure/log-pusher.ts";

let cached: Pusher | null = null;
/** One pusher per isolate → the OAuth token is reused across invocations (warm starts). */
export function pusherFromEnv(): Pusher {
  if (cached) return cached;
  if (Deno.env.get("PUSH_DRY_RUN") === "true") {
    console.warn("[push] PUSH_DRY_RUN=true — pushes are only logged, NOT sent");
    cached = new LogPusher(true);
  } else {
    const sa = Deno.env.get("FCM_SERVICE_ACCOUNT_JSON");
    cached = sa ? new FcmPusher(sa) : new UnconfiguredPusher();
  }
  return cached;
}
