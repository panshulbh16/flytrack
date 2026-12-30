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
// Only a fixed category leaves this function. Paths can contain share tokens.
export function recordWebsiteEvent(request, status) {
  let path = new URL(request.url).pathname;
  try {
    path = decodeURIComponent(path);
  } catch {
    // Malformed escapes must not affect the response.
  }
  const sensitive = /(?:^|\/)(?:\.git|\.env|admin|backup|debug|export|internal|config|dump)(?:[./_-]|$)|\.(?:map|sql|dump|bak|sqlite3?|db)(?:\.gz)?$/i.test(path);
  if (sensitive || [401, 403, 404, 429].includes(status)) {
    console.log(JSON.stringify({
      event: sensitive ? "sensitive_path" : "request_rejected",
      endpoint: "website",
      status,
      at: new Date().toISOString(),
    }));
  }
}

export default {
  async fetch(request, env) {
    const ip = request.headers.get("CF-Connecting-IP");
    if (ip && env.PUBLIC_LIMIT && !(await env.PUBLIC_LIMIT.limit({ key: ip })).success) {
      recordWebsiteEvent(request, 429);
      return secure(new Response("Too many requests", { status: 429, headers: { "Retry-After": "60" } }));
    }
    const response = secure(await fetch(request));
    recordWebsiteEvent(request, response.status);
    // Pages may serve the extensionless Apple association file as a binary download.
    if (response.status === 200 && new URL(request.url).pathname === "/.well-known/apple-app-site-association") {
      response.headers.set("Content-Type", "application/json");
    }
    return response;
  },
};
