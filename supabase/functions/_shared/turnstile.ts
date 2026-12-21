export async function verifyChallenge(secret: string, token: unknown, hostname: string, action: string, send = fetch) {
  if (!secret || typeof token !== "string" || !token || token.length > 2048) return false;
  try {
    const result = await send("https://challenges.cloudflare.com/turnstile/v0/siteverify", {
      method: "POST", body: new URLSearchParams({ secret, response: token }),
      signal: AbortSignal.timeout(8000),
    });
    if (!result.ok) return false;
    const data = await result.json() as { success?: boolean; hostname?: string; action?: string };
    return data.success === true && data.hostname === hostname && data.action === action;
  } catch {
    return false;
  }
}
