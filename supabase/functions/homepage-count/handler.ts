const origin = "https://flightnudge.com";
const headers = {
  "Access-Control-Allow-Origin": origin,
  "Access-Control-Allow-Methods": "POST",
  "Access-Control-Allow-Headers": "content-type",
  "Cache-Control": "no-store",
};
const reply = (status: number) => new Response(null, { status, headers });

export function counter(increment: (kind: string) => Promise<void>) {
  // Per-isolate burst guard, without client fingerprints or IP buckets.
  let minute = 0, requests = 0;
  return async (request: Request) => {
    const h = request.headers;
    if (h.get("origin") !== origin || h.get("sec-gpc") === "1" || h.get("dnt") === "1") return reply(403);
    const url = new URL(request.url);
    if (url.search || !["/homepage-count", "/functions/v1/homepage-count"].includes(url.pathname)) return reply(400);
    if (request.method === "OPTIONS") return reply(204);
    if (request.method !== "POST") return reply(405);
    if (!/^text\/plain(;\s*charset=utf-8)?$/i.test(h.get("content-type") ?? "")) return reply(415);
    if (!request.body || h.has("content-encoding")) return reply(400);
    const now = Math.floor(Date.now() / 60000);
    if (minute !== now) {
      minute = now;
      requests = 0;
    }
    if (++requests > 120) return reply(429);
    try {
      let kind = "";
      for await (const chunk of request.body) {
        if (kind.length + chunk.length > 5) return reply(400);
        kind += String.fromCharCode(...chunk);
      }
      if (kind !== "view" && kind !== "store") return reply(400);
      await increment(kind);
      return reply(204);
    } catch {
      return reply(503);
    }
  };
}
