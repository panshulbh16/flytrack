export const cors = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers":
    "authorization, x-client-info, apikey, content-type",
  "access-control-allow-methods": "POST, OPTIONS",
};

export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "content-type": "application/json" },
  });
}

/** Constant-time string compare for shared secrets. */
export function safeEqual(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a), y = new TextEncoder().encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) {
    diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  }
  return diff === 0;
}

// Only reviewed labels can reach the console. Never serialize an exception,
// request object or arbitrary metadata, even when supplied by an adapter.
const labels = new Set([
  "ack-push failed",
  "aircraft lookup failed",
  "airport weather refresh failed",
  "airport weather refreshed",
  "airport-status lookup failed",
  "apple-revoke-retry",
  "apple-revoke-retry failed",
  "apple-revoke-retry: APPLE_TOKEN_KEY not set, sealed queued tokens wait",
  "apple-revoke-retry: Apple token revoked",
  "apple-revoke-retry: Sign in with Apple key not configured, queued tokens wait",
  "apple-revoke-retry: gave up, Apple token not revoked",
  "apple-revoke-retry: queue update failed",
  "apple-revoke-retry: revoke failed, retrying later",
  "apple-token: exchange failed",
  "apple-token: refused, APPLE_TOKEN_KEY not set (a token is never stored unencrypted)",
  "apple-token: refused, Apple returned no Apple ID to compare",
  "apple-token: refused, the account's Apple ID is not known",
  "apple-token: refused, the code belongs to another Apple ID",
  "apple-token: skipped, Sign in with Apple key not configured",
  "apple-token: store failed",
  "apple-token: stored",
  "budget check failed",
  "budget report failed",
  "budget reserve failed",
  "calendar-feed failed",
  "check-in reminder failed",
  "check-in reminders",
  "check-in step failed",
  "connection alert failed",
  "connection alerts",
  "connection step failed",
  "delete-account",
  "delete-account failed",
  "delete-account: Apple identity without a stored token",
  "delete-account: Apple token queued for retry, Sign in with Apple key not configured",
  "delete-account: Apple token queued for retry, stored token unreadable (APPLE_TOKEN_KEY?)",
  "delete-account: Apple token revoked",
  "delete-account: mark failed",
  "delete-account: revoke failed",
  "delete-account: revoke failed, Apple token queued for retry",
  "delete-account: store subscriber not deleted",
  "fog alert failed",
  "fog alerts",
  "fog step failed",
  "global-report lookup failed",
  "inbound-email",
  "inbound-email admission unavailable",
  "inbound-email completion unavailable",
  "inbound-email confirmation failed",
  "inbound-email count failed",
  "inbound-email duplicate check failed",
  "inbound-email failed",
  "inbound-email push failed",
  "inbound-email record failed",
  "inbound/webhook step failed",
  "leg history failed",
  "merge-guest",
  "merge-guest failed",
  "merge-guest refused",
  "merge-guest replay",
  "merge-guest: guest rows remain",
  "merge-guest: verify failed",
  "metar batch failed",
  "ops alert not sent",
  "ops alerts failed",
  "ops alerts sent",
  "ops alerts: claim failed",
  "overpass failed",
  "overpass lite query used",
  "overpass lite result discarded",
  "parse-ticket error",
  "parse-ticket failed",
  "parse-ticket fallback",
  "parse-ticket not configured",
  "parse-ticket ok",
  "parse-ticket rejected",
  "past leg history failed",
  "poll cycle",
  "poll cycle failed",
  "poll error",
  "pollFlight crashed",
  "radar failed",
  "radar: feed failed",
  "radar: flight match failed",
  "route cache write failed",
  "route search failed",
  "route search provider failed, serving stale cache",
  "route search: leg missing after saveLegs",
  "search failed",
  "send-test-push failed",
  "shared-flight lookup failed",
  "sweep failed",
  "swept unpushed events",
  "sync-entitlement failed",
  "terminal map build failed",
  "terminal map built",
  "terminal map empty",
  "terminal map prefetch",
  "terminal map refresh failed",
  "terminal-map failed",
  "tripit cron sync",
  "tripit-callback failed",
  "tripit-complete failed",
  "tripit-complete: first sync failed",
  "tripit-connect failed",
  "tripit-disconnect failed",
  "tripit-sync failed",
  "tripit: TRIPIT_TOKEN_KEY not set (or not 32 bytes); tokens are stored unencrypted",
  "tripit: access token failed",
  "tripit: callback code redeemed by another account; pending link destroyed",
  "tripit: cron sync failed",
  "tripit: list trips failed",
  "tripit: request token failed",
  "tripit: second callback for a request token; pending link destroyed",
  "tripit: segment failed",
  "webhook",
  "webhook failed",
]);
const counters = [
  "ms",
  "polled",
  "errors",
  "events",
  "batches",
  "swept",
  "checkins",
  "fog",
  "connections",
  "deferred",
  "alerts",
  "targets",
  "failedBatches",
  "reports",
  "upserted",
  "sent",
  "attempts",
  "due",
  "count",
  "errorCount",
  "n",
  "bytes",
];

export function log(msg: string, extra?: Record<string, unknown>) {
  const fields: Record<string, number> = {};
  if (extra) {
    for (const key of counters) {
      const value = extra[key];
      if (
        typeof value === "number" && Number.isSafeInteger(value) && value >= 0
      ) fields[key] = value;
    }
  }
  console.log(
    JSON.stringify({
      msg: labels.has(msg) ? msg : "operation",
      ...fields,
      at: new Date().toISOString(),
    }),
  );
}

/**
 * The answer of search-flight / search-route when the provider budget refused the lookup
 * (docs/LAUNCH_CORE_SPEC.md A.4): 503 with Retry-After. Old app builds show their generic "couldn't reach
 * flight data" state for an unknown 503.
 */
export function budgetResponse(
  message: string,
  retryAfterS: number | null,
): Response {
  const retry = Math.max(1, Math.round(retryAfterS ?? 1800));
  const res = json(
    { error: "provider_budget", message, retry_after_s: retry },
    503,
  );
  res.headers.set("retry-after", String(retry));
  return res;
}
