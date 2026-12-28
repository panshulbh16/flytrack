import { serveObserved } from "../_shared/security.ts";
import { verifyChallenge } from "../_shared/turnstile.ts";
import { secretKey } from "../_shared/supabase-keys.ts";

const headers = {
  "Access-Control-Allow-Origin": "https://flightnudge.com",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "content-type",
};

serveObserved("waitlist", async (request) => {
  const reply = (status: number) => new Response(null, { status, headers });
  if (request.method === "OPTIONS") return reply(204);
  if (request.method !== "POST") return reply(405);
  if (request.headers.get("origin") !== headers["Access-Control-Allow-Origin"]) return reply(403);
  if (Number(request.headers.get("content-length") ?? Infinity) > 1024) return reply(413);
  const body = await request.json().catch(() => null);
  if (typeof body?.email !== "string") return reply(400);
  const email = body.email.trim().toLowerCase();
  if (email.length > 254 || !/^[^\s@]+@[^\s@.]+(\.[^\s@.]+)+$/.test(email)) return reply(400);

  if (Deno.env.get("TURNSTILE_ENFORCE") === "true" &&
    !await verifyChallenge(Deno.env.get("TURNSTILE_SECRET") ?? "", body.captchaToken, "flightnudge.com", "waitlist")) {
    return reply(403);
  }
  const key = secretKey();
  if (!key) return reply(503);
  try {
    const response = await fetch(Deno.env.get("SUPABASE_URL") + "/rest/v1/waitlist", {
      method: "POST",
      signal: AbortSignal.timeout(8_000),
      headers: {
        apikey: key,
        ...(key.startsWith("eyJ") ? { Authorization: "Bearer " + key } : {}),
        "Content-Type": "application/json",
        Prefer: "resolution=ignore-duplicates,return=minimal",
      },
      body: JSON.stringify({ email }),
    });
    await response.body?.cancel();
    return reply(response.ok ? 204 : 503);
  } catch {
    return reply(503);
  }
});
