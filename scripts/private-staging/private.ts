const env = (key: string) => Deno.env.get(key);
const owner = env("FN_OWNER");
if (
  !owner || env("BILLING_ENV") !== "sandbox" ||
  env("FLYTRACK_ENV") !== "local" ||
  env("SUPABASE_URL") !== "http://127.0.0.1:54391"
) throw Error("bad staging config");
const listen = Deno.serve.bind(Deno);
let sync;
Deno.serve = (fn) => {
  sync = fn;
};
await import("./supabase/functions/sync-entitlement/index.ts");
if (typeof sync !== "function") throw Error("sync not loaded");
const allowed = new Set([
  "POST /auth/v1/signup",
  "POST /auth/v1/token?grant_type=refresh_token",
  "POST /auth/v1/logout",
  "GET /auth/v1/user",
  "POST /functions/v1/sync-entitlement",
]);
listen({ hostname: "127.0.0.1", port: 54412 }, async (req) => {
  const deny = (status = 403) => new Response(null, { status });
  if (req.headers.get("Tailscale-User-Login") !== owner) return deny();
  const u = new URL(req.url), path = u.pathname + u.search;
  if (
    (path === "/health" || path === "/health/ios-check") && req.method === "GET"
  ) {
    console.log(
      "Health",
      path,
      req.headers.get("user-agent")?.includes("iPhone") ? "iPhone" : "other",
    );
    return Response.json({
      service: "FlightNudge",
      environment: "private staging",
    }, { headers: { "Cache-Control": "no-store" } });
  }
  const profile = req.method === "GET" && u.pathname === "/rest/v1/profiles" &&
    [...u.searchParams].length === 2 && u.searchParams.get("select") === "*" &&
    /^eq\.[0-9a-f-]{36}$/.test(u.searchParams.get("id") ?? "");
  if (!profile && !allowed.has(req.method + " " + path)) return deny(404);
  if (req.headers.get("apikey") !== "local-staging-anon") return deny(401);
  if (
    req.body &&
    (!req.headers.has("content-length") ||
      Number(req.headers.get("content-length")) > 16384)
  ) return deny(413);
  const headers = new Headers({
    "content-type": "application/json",
    "apikey": "local-staging-anon",
  });
  const bearer = req.headers.get("authorization");
  if (bearer) headers.set("authorization", bearer);
  const body = req.method === "POST" ? await req.text() || "{}" : undefined;
  if (body) {
    let data;
    try {
      data = JSON.parse(body);
    } catch {
      return deny(400);
    }
    if (!data || Array.isArray(data) || typeof data !== "object") {
      return deny(400);
    }
    if (
      path === "/auth/v1/signup" &&
      Object.keys(data).some((k) =>
        !["data", "gotrue_meta_security"].includes(k)
      )
    ) return deny();
    if (
      path.includes("sync-entitlement") && data.platform &&
      data.platform !== "apple"
    ) return deny();
  }
  if (profile) {
    if (!bearer) return deny(401);
    const auth = await fetch(env("SUPABASE_URL") + "/auth/v1/user", {
      headers,
      redirect: "error",
    });
    if (!auth.ok) return deny(401);
    const user = await auth.json();
    if (!user.is_anonymous || "eq." + user.id !== u.searchParams.get("id")) {
      return deny(403);
    }
  }
  const internal = new Request(env("SUPABASE_URL") + path, {
    method: req.method,
    headers,
    body,
    redirect: "error",
  });
  const result = path.includes("sync-entitlement")
    ? await sync(internal)
    : await fetch(internal);
  console.log(req.method, u.pathname, result.status);
  return new Response(result.body, {
    status: result.status,
    headers: {
      "content-type": "application/json",
      "cache-control": "no-store",
    },
  });
});
