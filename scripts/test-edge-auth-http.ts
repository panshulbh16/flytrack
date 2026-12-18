// Runs against an owned serve-emulator-staging.py gateway, using its disposable service credential.
// The runner must limit Deno network permissions to loopback and start with an empty provider environment.
const gateway = "http://127.0.0.1:54391";
const listen = Deno.serve.bind(Deno);
const methodFor = (name: string) =>
  ["radar", "terminal-map"].includes(name) ? "GET" : "POST";

const signup = await fetch(gateway + "/auth/v1/signup", {
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: "{}",
});
if (!signup.ok) throw Error("Local signup failed: " + signup.status);
const userId = (await signup.json()).user.id;
const token = crypto.randomUUID();
const issuerAuth = "Basic " + btoa("local:" + crypto.randomUUID());
let introspections = 0;
const issuer = listen(
  { hostname: "127.0.0.1", port: 0, onListen() {} },
  async (req) => {
    if (
      req.method !== "POST" || req.headers.get("authorization") !== issuerAuth
    ) return new Response(null, { status: 403 });
    introspections++;
    const active = new URLSearchParams(await req.text()).get("token") === token;
    return Response.json({
      active,
      aud: "edge",
      iss: "local-fixture",
      sub: "external",
      exp: Date.now() / 1000 + 60,
    });
  },
);
for (
  const [name, value] of Object.entries({
    SUPABASE_URL: gateway,
    SUPABASE_ANON_KEY: "local-staging-anon",
    FLYTRACK_LOCAL_INTROSPECTION_URL: "http://127.0.0.1:" + issuer.addr.port +
      "/introspect",
    FLYTRACK_LOCAL_INTROSPECTION_AUTH: issuerAuth,
    FLYTRACK_LOCAL_AUTH_ISSUER: "local-fixture",
    FLYTRACK_LOCAL_AUTH_AUDIENCE: "edge",
    FLYTRACK_LOCAL_IDENTITY_LINKS: JSON.stringify([{
      issuer: "local-fixture",
      subject: "external",
      userId,
    }]),
  })
) Deno.env.set(name, value);
// Invalid business payloads and an anonymous, free account exercise the normal post-auth gates.
const expected: Record<string, number> = {
  "search-route": 400,
  "search-flight": 400,
  "sync-entitlement": 200,
  "parse-ticket": 400,
  "send-test-push": 400,
  radar: 402,
  "ack-push": 400,
  "terminal-map": 402,
  "delete-account": 400,
  "apple-token": 400,
  "merge-guest": 403,
  "tripit-connect": 503,
  "tripit-complete": 503,
  "tripit-disconnect": 200,
  "tripit-sync": 503,
};
const handlers = new Map<
  string,
  (req: Request) => Promise<Response> | Response
>();
const dispatch = listen({
  hostname: "127.0.0.1",
  port: Number(Deno.env.get("FLYTRACK_LOCAL_EDGE_PORT")),
  onListen() {},
}, (req) => {
  const handler = handlers.get(new URL(req.url).pathname);
  return handler ? handler(req) : new Response(null, { status: 404 });
});
try {
  for (const name of Object.keys(expected)) {
    const path = "/functions/v1/" + name;
    // Supabase normally creates one isolate per function. Capture only the handler registration.
    Object.defineProperty(Deno, "serve", {
      configurable: true,
      value: (handler: (req: Request) => Promise<Response>) => {
        handlers.set(path, handler);
      },
    });
    await import(
      new URL("../supabase/functions/" + name + "/index.ts", import.meta.url)
        .href
    );
    if (!handlers.has(path)) throw Error("No handler registered: " + name);
    const statuses = [];
    const method = methodFor(name);
    for (const credential of ["revoked", token]) {
      const before = introspections;
      const response = await fetch(gateway + path + "?iata=DEL&mode=ground", {
        method,
        headers: {
          Authorization: "Bearer " + credential,
          "Content-Type": "application/json",
        },
        body: method === "POST" ? "{}" : undefined,
      });
      const body = await response.text();
      if (
        introspections !== before + 1 ||
        (response.status === 503 && JSON.parse(body).error !== "not_configured") ||
        (credential === "revoked"
          ? response.status !== 401
          : response.status !== expected[name])
      ) {
        throw Error(
          name + " authentication path failed: " + response.status + " " + body,
        );
      }
      statuses.push(response.status);
    }
    console.log(name + " revoked=" + statuses[0] + " live=" + statuses[1]);
  }
  const rest = await fetch(gateway + "/rest/v1/profiles?select=id", {
    headers: { Authorization: "Bearer " + token },
  });
  await rest.arrayBuffer();
  if (rest.status !== 401) {
    throw Error("PostgREST accepted an unexchanged credential: " + rest.status);
  }
  console.log("direct PostgREST unexchanged token=401");
} finally {
  Object.defineProperty(Deno, "serve", { configurable: true, value: listen });
  await dispatch.shutdown();
  await issuer.shutdown();
}
