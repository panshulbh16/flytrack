import type { PushMessage as FcmMessage, Pusher, PushResult } from "../domain/notifications.ts";
import { IntegrationError } from "../domain/integration-error.ts";

interface ServiceAccount {
  project_id: string;
  client_email: string;
  private_key: string;
}

function b64url(data: Uint8Array | string): string {
  const bytes = typeof data === "string" ? new TextEncoder().encode(data) : data;
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function pemToDer(pem: string): Uint8Array<ArrayBuffer> {
  const body = pem.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  return Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
}

/**
 * Firebase Cloud Messaging HTTP v1 sender.
 * Secret: FCM_SERVICE_ACCOUNT_JSON (the Firebase service-account JSON, stored via `supabase secrets set`).
 */
export class FcmPusher implements Pusher {
  private sa: ServiceAccount;
  private token: { value: string; exp: number } | null = null;
  private inflightToken: Promise<string> | null = null; // concurrent sends share ONE OAuth exchange

  constructor(
    serviceAccountJson: string,
    private readonly fetchImpl: typeof fetch = fetch,
    private readonly wait: (ms: number) => Promise<void> = (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
  ) {
    this.sa = JSON.parse(serviceAccountJson);
    if (!this.sa.project_id || !this.sa.client_email || !this.sa.private_key) {
      throw new Error("FCM_SERVICE_ACCOUNT_JSON is missing project_id/client_email/private_key");
    }
  }

  private accessToken(): Promise<string> {
    const now = Math.floor(Date.now() / 1000);
    if (this.token && this.token.exp - 60 > now) return Promise.resolve(this.token.value);
    return this.inflightToken ??= this.mintAccessToken().finally(() => {
      this.inflightToken = null;
    });
  }

  private async mintAccessToken(): Promise<string> {
    const now = Math.floor(Date.now() / 1000);
    const header = b64url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
    const claims = b64url(JSON.stringify({
      iss: this.sa.client_email,
      scope: "https://www.googleapis.com/auth/firebase.messaging",
      aud: "https://oauth2.googleapis.com/token",
      iat: now,
      exp: now + 3600,
    }));
    const key = await crypto.subtle.importKey(
      "pkcs8", pemToDer(this.sa.private_key), { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"],
    );
    const sig = new Uint8Array(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${header}.${claims}`)));
    const jwt = `${header}.${claims}.${b64url(sig)}`;
    const res = await this.fetchImpl("https://oauth2.googleapis.com/token", {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: jwt }),
      signal: AbortSignal.timeout(8_000),
    });
    if (!res.ok) {
      await res.body?.cancel();
      throw new IntegrationError("notifications", res.status === 429 ? "rate_limited" : res.status >= 500 ? "unavailable" : "unauthorized", res.status === 429 || res.status >= 500, res.status);
    }
    const j = await res.json();
    if (typeof j.access_token !== "string" || !j.access_token) throw new IntegrationError("notifications", "invalid_response", true);
    this.token = { value: j.access_token, exp: now + (j.expires_in ?? 3600) };
    return this.token.value;
  }

  /** Up to 3 attempts for transient errors (network, 429, 5xx); 401 → refresh token once. */
  async send(message: FcmMessage, canDeliver?: () => Promise<boolean>): Promise<PushResult> {
    let last: PushResult = { ok: false, error: "not sent" };
    for (let attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) await this.wait(400 * 2 ** (attempt - 1));
      last = await this.sendOnce(message, canDeliver);
      if (last.ok || !last.retryable) return last;
    }
    return last;
  }

  private async sendOnce(message: FcmMessage, canDeliver?: () => Promise<boolean>): Promise<PushResult> {
    try {
      const accessToken = await this.accessToken();
      if (canDeliver && !await canDeliver()) return { ok: false, retryable: false, error: "access_ended" };
      const res = await this.fetchImpl(`https://fcm.googleapis.com/v1/projects/${this.sa.project_id}/messages:send`, {
        method: "POST",
        headers: { authorization: `Bearer ${accessToken}`, "content-type": "application/json" },
        body: JSON.stringify({ message }),
        signal: AbortSignal.timeout(8_000),
      });
      if (res.ok) {
        // The provider accepted the POST. A missing/unreadable message name must not replay it:
        // HTTP acknowledgement is transport acceptance, never proof of on-device display.
        let messageId: string | undefined;
        try {
          const body = await res.json();
          if (typeof body?.name === "string" && body.name) messageId = body.name;
        } catch { /* Keep the successful HTTP acknowledgement. */ }
        return { ok: true, ...(messageId ? { messageId } : {}) };
      }
      const text = await res.text();
      if (res.status === 401) this.token = null; // expired/revoked access token → re-mint on retry
      // A project/endpoint 404 does not invalidate a registration. Only structured FCM evidence does.
      let details: unknown;
      try { details = JSON.parse(text)?.error?.details; } catch { /* An unstructured error retains the token. */ }
      const invalid = Array.isArray(details) && details.some((detail) =>
        detail !== null && typeof detail === "object" && detail.errorCode === "UNREGISTERED" &&
        (detail["@type"] === undefined || detail["@type"] === "type.googleapis.com/google.firebase.fcm.v1.FcmError")
      );
      const retryable = !invalid && (res.status === 401 || res.status === 429 || res.status >= 500);
      return { ok: false, invalidToken: invalid, retryable, error: `notifications: ${invalid ? "invalid_token" : res.status === 429 ? "rate_limited" : res.status >= 500 ? "unavailable" : "rejected"} (${res.status})` };
    } catch (e) {
      return { ok: false, retryable: e instanceof IntegrationError ? e.retryable : true, error: e instanceof IntegrationError ? e.message : "notifications: transport_failure" };
    }
  }
}

