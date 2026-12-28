// Use the deployed function name supplied by the entry point, never a URL.
const endpoints = [
  "ack-push",
  "airport-status",
  "global-report",
  "inbound-email",
  "parse-ticket",
  "poll-flights",
  "provider-webhook",
  "radar",
  "refresh-airport-weather",
  "search-flight",
  "search-route",
  "send-test-push",
  "shared-flight",
  "terminal-map",
  "travel-monitor",
  "waitlist",
  "tripit-sync",
  "tripit-connect",
  "tripit-disconnect",
  "tripit-complete",
  "tripit-callback",
] as const;

type Endpoint = typeof endpoints[number];
type Handler = (request: Request) => Response | Promise<Response>;

export function observe(endpoint: Endpoint, handle: Handler) {
  return async (request: Request) => {
    const response = await handle(request);
    const status = response.status;
    if ([401, 403, 404, 429].includes(status)) {
      console.log(JSON.stringify({
        event: "request_rejected",
        endpoint: endpoints.includes(endpoint) ? endpoint : "other",
        status,
        at: new Date().toISOString(),
      }));
    }
    return response;
  };
}

export function serveObserved(endpoint: Endpoint, handle: Handler) {
  return Deno.serve(observe(endpoint, handle));
}
