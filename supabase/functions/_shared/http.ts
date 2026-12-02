export const cors = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "authorization, x-client-info, apikey, content-type",
  "access-control-allow-methods": "POST, OPTIONS",
};

export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { ...cors, "content-type": "application/json" } });
}

/** Constant-time string compare for shared secrets. */
export function safeEqual(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a), y = new TextEncoder().encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diff === 0;
}

export function log(msg: string, extra?: Record<string, unknown>) {
  console.log(JSON.stringify({ msg, ...extra, at: new Date().toISOString() }));
}

/**
 * The answer of search-flight / search-route when the provider budget refused the lookup
 * (docs/LAUNCH_CORE_SPEC.md A.4): 503 with Retry-After. Old app builds show their generic "couldn't reach
 * flight data" state for an unknown 503.
 */
export function budgetResponse(message: string, retryAfterS: number | null): Response {
  const retry = Math.max(1, Math.round(retryAfterS ?? 1800));
  const res = json({ error: "provider_budget", message, retry_after_s: retry }, 503);
  res.headers.set("retry-after", String(retry));
  return res;
}
