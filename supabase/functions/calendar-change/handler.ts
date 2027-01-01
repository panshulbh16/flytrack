import type { Pusher } from "../_shared/domain/notifications.ts";

type Claim = (
  args: { p_channel: string; p_resource: string; p_hash: string; p_message: string },
) => Promise<string | null>;

export async function calendarChange(req: Request, claim: Claim, push: Pusher): Promise<Response> {
  const ack = () => new Response(null, { status: 204 });
  if (req.method !== "POST") return new Response(null, { status: 405 });
  const header = (key: string) => req.headers.get("x-goog-" + key) ?? "";
  const channel = header("channel-id"), secret = header("channel-token"), resource = header("resource-id");
  const message = header("message-number");
  // Google sends an initial sync callback before registration can complete. The client scans on setup.
  if (
    header("resource-state") !== "exists" || !/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(channel) ||
    !/^[a-f0-9]{64}$/.test(secret) || !resource || resource.length > 512 || !/^[1-9]\d{0,17}$/.test(message)
  ) return ack();
  try {
    const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(secret));
    const hash = Array.from(new Uint8Array(digest), (x) => x.toString(16).padStart(2, "0")).join("");
    const token = await claim({ p_channel: channel, p_hash: hash, p_resource: resource, p_message: message });
    if (!token) return ack();
    const payload = {
      token,
      apns: {
        headers: { "apns-push-type": "background", "apns-priority": "5", "apns-collapse-id": "calendar-change" },
        payload: { aps: { "content-available": 1 }, calendar_channel: channel },
      },
    };
    const result = await push.send(payload);
    if (!result.ok && result.retryable) await push.send(payload);
    return ack();
  } catch {
    return new Response(null, { status: 503 });
  }
}
