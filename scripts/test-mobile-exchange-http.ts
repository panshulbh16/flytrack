// Local integration driver. Supply only the disposable gateway's service JWT and signing secret.
import { assert, assertEquals } from "@std/assert";
const gateway = "http://127.0.0.1:54391";
const accounts: { label: string; userId: string; opaque: string }[] = [];
for (const label of ["Mobile A", "Mobile B"]) {
  const response = await fetch(gateway + "/auth/v1/signup", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: "{}",
    redirect: "error",
  });
  assertEquals(response.status, 200);
  accounts.push({
    label,
    userId: (await response.json()).user.id,
    opaque: crypto.randomUUID(),
  });
}
assert(accounts[0].userId !== accounts[1].userId);
const issuerAuth = "Basic " + btoa("local:" + crypto.randomUUID());
const issuer = Deno.serve(
  { hostname: "127.0.0.1", port: 0, onListen() {} },
  async (req) => {
    if (req.headers.get("authorization") !== issuerAuth) {
      return new Response(
        null,
        { status: 403 },
      );
    }
    const opaque = new URLSearchParams(await req.text()).get("token");
    const account = accounts.find((a) => a.opaque === opaque);
    return Response.json({
      active: !!account,
      sub: account?.label,
      iss: "local-fixture",
      aud: "mobile",
      exp: Math.floor(Date.now() / 1000) + 120,
    });
  },
);
const listen = Deno.serve.bind(Deno);
let listener: Deno.HttpServer | undefined;
const sdkPath = Deno.env.get("FLYTRACK_LOCAL_SDK_ACCOUNTS");
let created = false;
try {
  for (
    const [k, v] of Object.entries({
      SUPABASE_URL: gateway,
      SUPABASE_ANON_KEY: "local-staging-anon",
      FLYTRACK_LOCAL_INTROSPECTION_URL:
        `http://127.0.0.1:${issuer.addr.port}/introspect`,
      FLYTRACK_LOCAL_INTROSPECTION_AUTH: issuerAuth,
      FLYTRACK_LOCAL_AUTH_ISSUER: "local-fixture",
      FLYTRACK_LOCAL_AUTH_AUDIENCE: "mobile",
      FLYTRACK_LOCAL_IDENTITY_LINKS: JSON.stringify(
        accounts.map((a) => ({
          issuer: "local-fixture",
          subject: a.label,
          userId: a.userId,
        })),
      ),
    })
  ) Deno.env.set(k, v);
  Object.defineProperty(Deno, "serve", {
    configurable: true,
    value: (handler: Deno.ServeHandler) => {
      listener = listen({
        hostname: "127.0.0.1",
        port: Number(Deno.env.get("FLYTRACK_LOCAL_EDGE_PORT")),
        onListen() {},
      }, handler);
      return listener;
    },
  });
  await import("./local-token-exchange/index.ts");
  const request = (
    path: string,
    credential: string,
    method = "GET",
    payload?: unknown,
  ) =>
    fetch(gateway + path, {
      method,
      headers: {
        authorization: "Bearer " + credential,
        "content-type": "application/json",
        prefer: "return=representation",
      },
      redirect: "error",
      body: payload === undefined ? undefined : JSON.stringify(payload),
      signal: AbortSignal.timeout(6000),
    });
  const exchange = async (credential: string, status: number) => {
    const r = await request(
      "/functions/v1/local-token-exchange",
      credential,
      "POST",
      {},
    );
    assertEquals(r.status, status);
    assertEquals(r.headers.get("cache-control"), "no-store");
    return r.json();
  };
  await exchange("unknown", 401);
  for (const [index, a] of accounts.entries()) {
    const foreign = accounts[1 - index];
    const denied = await request("/rest/v1/profiles?select=id", a.opaque);
    await denied.body?.cancel();
    assertEquals(denied.status, 401);
    const result = await exchange(a.opaque, 200);
    assertEquals(result.token_type, "bearer");
    assert(result.expires_in > 0 && result.expires_in <= 60);
    const profile = async (id: string, patch?: string) => {
      const r = await request(
        "/rest/v1/profiles?select=id,display_name&id=eq." + id,
        result.access_token,
        patch ? "PATCH" : "GET",
        patch ? { display_name: patch } : undefined,
      );
      assertEquals(r.status, 200);
      return r.json();
    };
    assertEquals(await profile(a.userId, a.label), [{
      id: a.userId,
      display_name: a.label,
    }]);
    assertEquals(await profile(a.userId), [{
      id: a.userId,
      display_name: a.label,
    }]);
    assertEquals(await profile(foreign.userId), []);
    assertEquals(await profile(foreign.userId, "foreign"), []);
  }
  console.log(
    "Two linked users passed opaque-token exchange and direct PostgREST ownership checks",
  );
  if (sdkPath) {
    await Deno.writeTextFile(sdkPath, JSON.stringify({ accounts }), {
      createNew: true,
      mode: 0o600,
    });
    created = true;
    console.log("SDK fixture ready");
    await new Promise<void>((resolve) =>
      Deno.addSignalListener("SIGTERM", resolve)
    );
  }
} finally {
  if (created && sdkPath) await Deno.remove(sdkPath);
  Object.defineProperty(Deno, "serve", { configurable: true, value: listen });
  await listener?.shutdown();
  await issuer.shutdown();
}
