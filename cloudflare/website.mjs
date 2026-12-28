// Route only on flightnudge.com/* with GitHub Pages as the proxied origin.
export function secure(origin) {
  const response = new Response(origin.body, origin);
  const h = response.headers;
  h.set("Strict-Transport-Security", "max-age=31536000");
  h.set("X-Content-Type-Options", "nosniff");
  h.set("X-Frame-Options", "DENY");
  h.set("Referrer-Policy", "no-referrer");
  h.append("Content-Security-Policy", [
    "default-src 'none'", "base-uri 'none'", "frame-ancestors 'none'",
    "script-src 'self' https://challenges.cloudflare.com",
    "frame-src https://challenges.cloudflare.com",
    "connect-src 'self' https://ovilmvrxgqdaapafqqix.supabase.co",
    "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com",
    "font-src 'self' https://fonts.gstatic.com", "img-src 'self' data: blob:",
    "form-action 'self'",
  ].join("; "));
  return response;
}
export default {
  async fetch(request, env) {
    const ip = request.headers.get("CF-Connecting-IP");
    if (ip && env.PUBLIC_LIMIT && !(await env.PUBLIC_LIMIT.limit({ key: ip })).success) {
      return secure(new Response("Too many requests", { status: 429, headers: { "Retry-After": "60" } }));
    }
    const response = secure(await fetch(request));
    // Pages may serve the extensionless Apple association file as a binary download.
    if (response.status === 200 && new URL(request.url).pathname === "/.well-known/apple-app-site-association") {
      response.headers.set("Content-Type", "application/json");
    }
    return response;
  },
};
