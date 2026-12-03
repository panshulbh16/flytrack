// Sign in with Apple token storage and revocation (docs/ACCOUNTS_RELEASE_SPEC.md A.7, A.10), fake fetch only.
import { assert, assertEquals, assertRejects } from "@std/assert";
import {
  APPLE_REVOKE_URL,
  APPLE_TOKEN_URL,
  type AppleConfig,
  appleConfig,
  AppleError,
  appleRevoker,
  appleSubjectsOf,
  type AppleTokenDeps,
  clientSecret,
  exchangeCode,
  handleAppleToken,
  idTokenSubject,
  pemToDer,
  providersOf,
  revokeToken,
} from "../_shared/apple-signin.ts";
import { parseTokenKey, tokenCipher } from "../_shared/tripit.ts";

const USER_ID = "5a1e0c52-9d1e-4b7a-8c11-5a2e9d4b7c30";
const JWT = "header.payload.signature";
const CODE = "c0de.apple.one.time";
const REFRESH = "r.apple-refresh-token-xyz";
const KEY_HEX = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";

function b64(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s);
}

function unb64url(s: string): Uint8Array<ArrayBuffer> {
  const bin = atob(s.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (s.length % 4)) % 4));
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/** A throwaway P-256 key pair in Apple's .p8 shape (PKCS#8 PEM). */
async function testKey() {
  const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  const lines = b64(der).match(/.{1,64}/g)!.join("\n");
  const pem = `-----BEGIN PRIVATE KEY-----\n${lines}\n-----END PRIVATE KEY-----\n`;
  return { pem, publicKey: pair.publicKey };
}

async function config(): Promise<{ cfg: AppleConfig; publicKey: CryptoKey }> {
  const { pem, publicKey } = await testKey();
  return {
    cfg: { teamId: "TEAM123456", keyId: "KEY1234567", privateKeyPem: pem, clientIds: ["com.voylark.airbourne"] },
    publicKey,
  };
}

interface Sent {
  url: string;
  form: URLSearchParams;
}

function fakeFetch(status: number, body: unknown = {}) {
  const sent: Sent[] = [];
  const fn = ((input: string | URL | Request, init?: RequestInit) => {
    sent.push({ url: String(input), form: new URLSearchParams(String(init?.body ?? "")) });
    return Promise.resolve(
      new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } }),
    );
  }) as typeof fetch;
  return { fn, sent };
}

Deno.test("apple: config from env; null when any required secret is missing", () => {
  const env = (o: Record<string, string>) => (n: string) => o[n];
  const full = { APPLE_TEAM_ID: "T", APPLE_KEY_ID: "K", APPLE_SIGNIN_PRIVATE_KEY: "P" };
  assertEquals(appleConfig(env(full)), {
    teamId: "T",
    keyId: "K",
    privateKeyPem: "P",
    clientIds: ["com.voylark.airbourne"],
  });
  assertEquals(
    appleConfig(env({ ...full, APPLE_BUNDLE_ID: "com.example.app", APPLE_SERVICES_ID: "com.example.web" }))?.clientIds,
    [
      "com.example.app",
      "com.example.web",
    ],
  );
  for (const k of Object.keys(full)) {
    const o: Record<string, string> = { ...full };
    delete o[k];
    assertEquals(appleConfig(env(o)), null, `without ${k}`);
    assertEquals(appleConfig(env({ ...o, [k]: "   " })), null, `blank ${k}`);
  }
  assertEquals(appleConfig(() => undefined), null);
});

Deno.test("apple: the client secret is an ES256 JWT with Apple's header and claims, verifiable with the public key", async () => {
  const { cfg, publicKey } = await config();
  const jwt = await clientSecret(cfg, "com.voylark.airbourne", 1_800_000_000);
  const [h, p, s] = jwt.split(".");
  assertEquals(JSON.parse(new TextDecoder().decode(unb64url(h))), { alg: "ES256", kid: "KEY1234567" });
  assertEquals(JSON.parse(new TextDecoder().decode(unb64url(p))), {
    iss: "TEAM123456",
    iat: 1_800_000_000,
    exp: 1_800_000_300,
    aud: "https://appleid.apple.com",
    sub: "com.voylark.airbourne",
  });
  const sig = unb64url(s);
  assertEquals(sig.length, 64, "raw r‖s, not DER");
  assert(
    await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      publicKey,
      sig,
      new TextEncoder().encode(`${h}.${p}`),
    ),
    "signature verifies",
  );
});

Deno.test("apple: the private key may come with escaped newlines (secret pasted on one line)", async () => {
  const { cfg, publicKey } = await config();
  const oneLine = { ...cfg, privateKeyPem: cfg.privateKeyPem.replace(/\n/g, "\\n") };
  assertEquals(pemToDer(oneLine.privateKeyPem), pemToDer(cfg.privateKeyPem));
  const [h, p, s] = (await clientSecret(oneLine, "x", 1)).split(".");
  assert(
    await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      publicKey,
      unb64url(s),
      new TextEncoder().encode(`${h}.${p}`),
    ),
  );
  await assertRejects(() => clientSecret({ ...cfg, privateKeyPem: "not a key" }, "x", 1), AppleError);
});

Deno.test("apple: exchangeCode posts the right form to /auth/token and returns the refresh token", async () => {
  const { cfg } = await config();
  const f = fakeFetch(200, { access_token: "a", refresh_token: REFRESH, id_token: "i" });
  assertEquals(await exchangeCode(cfg, "com.voylark.airbourne", CODE, f.fn), REFRESH);
  assertEquals(f.sent.length, 1);
  assertEquals(f.sent[0].url, APPLE_TOKEN_URL);
  assertEquals(f.sent[0].form.get("client_id"), "com.voylark.airbourne");
  assertEquals(f.sent[0].form.get("code"), CODE);
  assertEquals(f.sent[0].form.get("grant_type"), "authorization_code");
  assertEquals(f.sent[0].form.get("client_secret")?.split(".").length, 3);
  await assertRejects(() => exchangeCode(cfg, "x", CODE, fakeFetch(400, { error: "invalid_grant" }).fn), AppleError);
  await assertRejects(() => exchangeCode(cfg, "x", CODE, fakeFetch(200, { access_token: "a" }).fn), AppleError);
});

Deno.test("apple: revokeToken posts the right form to /auth/revoke; non-200 throws", async () => {
  const { cfg } = await config();
  const f = fakeFetch(200);
  await revokeToken(cfg, "com.voylark.airbourne", REFRESH, f.fn);
  assertEquals(f.sent[0].url, APPLE_REVOKE_URL);
  assertEquals(f.sent[0].form.get("client_id"), "com.voylark.airbourne");
  assertEquals(f.sent[0].form.get("token"), REFRESH);
  assertEquals(f.sent[0].form.get("token_type_hint"), "refresh_token");
  assert(f.sent[0].form.get("client_secret"));
  await assertRejects(() => revokeToken(cfg, "x", REFRESH, fakeFetch(400).fn), AppleError);
});

Deno.test("apple: providers of a supabase user come from identities and app_metadata", () => {
  assertEquals(
    providersOf({ identities: [{ provider: "apple" }], app_metadata: { providers: ["google"], provider: "apple" } }),
    [
      "apple",
      "google",
    ],
  );
  assertEquals(providersOf({ identities: null, app_metadata: null }), []);
  assertEquals(providersOf({}), []);
});

// ---------- apple-token handler ----------

async function tokenDeps(over: Partial<AppleTokenDeps> = {}, providers = ["apple"]) {
  const { cfg } = await config();
  const f = fakeFetch(200, { refresh_token: REFRESH });
  const stored: [string, string, string][] = [];
  const logs: string[] = [];
  const deps: AppleTokenDeps = {
    configured: true,
    apple: cfg,
    getUser: (jwt) => Promise.resolve(jwt === JWT ? { id: USER_ID, providers } : null),
    cipher: await tokenCipher(null),
    fetch: f.fn,
    store: (...a) => {
      stored.push(a);
      return Promise.resolve();
    },
    log: (msg, extra) => logs.push(msg + " " + JSON.stringify(extra ?? {})),
    ...over,
  };
  return { deps, stored, logs, sent: f.sent };
}

function post(body: unknown, headers: Record<string, string> = { authorization: `Bearer ${JWT}` }) {
  return new Request("https://x.supabase.co/functions/v1/apple-token", {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

function assertClean(logs: string[]) {
  const all = logs.join("\n");
  for (const s of [USER_ID, CODE, REFRESH, JWT]) assert(!all.includes(s), `log leaks ${s}`);
}

Deno.test("apple-token: not configured → 200 stored:false with a logged notice, nothing sent to Apple", async () => {
  const t = await tokenDeps({ apple: null });
  const res = await handleAppleToken(post({ authorization_code: CODE }), t.deps);
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { ok: true, stored: false, reason: "not_configured" });
  assertEquals(t.sent.length, 0);
  assertEquals(t.stored.length, 0);
  assert(t.logs.some((l) => l.startsWith("apple-token: skipped, Sign in with Apple key not configured")));
  assertClean(t.logs);
});

Deno.test("apple-token: a user without an Apple identity → 400 not_apple", async () => {
  const t = await tokenDeps({}, ["google"]);
  const res = await handleAppleToken(post({ authorization_code: CODE }), t.deps);
  assertEquals(res.status, 400);
  assertEquals(await res.json(), { error: "not_apple" });
  assertEquals(t.sent.length + t.stored.length, 0);
});

Deno.test("apple-token: success stores an encrypted token when APPLE_TOKEN_KEY is set", async () => {
  const cipher = await tokenCipher(parseTokenKey(KEY_HEX));
  const t = await tokenDeps({ cipher });
  const res = await handleAppleToken(post({ authorization_code: CODE }), t.deps);
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { ok: true, stored: true });
  assertEquals(t.sent.length, 1);
  assertEquals(t.sent[0].form.get("code"), CODE);
  assertEquals(t.stored.length, 1);
  const [uid, clientId, sealed] = t.stored[0];
  assertEquals([uid, clientId], [USER_ID, "com.voylark.airbourne"]);
  assert(sealed.startsWith("v1:") && !sealed.includes(REFRESH), "encrypted");
  assertEquals(await cipher.open(sealed), REFRESH);
  assertClean(t.logs);
});

Deno.test("apple-token: without APPLE_TOKEN_KEY the token is stored as given, with a notice", async () => {
  const t = await tokenDeps();
  assertEquals((await handleAppleToken(post({ authorization_code: CODE }), t.deps)).status, 200);
  assertEquals(t.stored[0][2], REFRESH);
});

Deno.test("apple-token: Apple refuses → 502; store fails → 500; bad input / auth / method", async () => {
  const a = await tokenDeps({ fetch: fakeFetch(400, { error: "invalid_grant" }).fn });
  let res = await handleAppleToken(post({ authorization_code: CODE }), a.deps);
  assertEquals([res.status, await res.json()], [502, { error: "apple_exchange_failed" }]);
  assertEquals(a.stored.length, 0);
  assertClean(a.logs);

  const b = await tokenDeps({ store: () => Promise.reject(new Error("db")) });
  res = await handleAppleToken(post({ authorization_code: CODE }), b.deps);
  assertEquals(res.status, 500);

  const c = await tokenDeps();
  for (
    const body of ["nope", {}, { authorization_code: "" }, { authorization_code: 5 }, {
      authorization_code: "x".repeat(2001),
    }]
  ) {
    assertEquals((await handleAppleToken(post(body), c.deps)).status, 400, JSON.stringify(body));
  }
  assertEquals((await handleAppleToken(post({ authorization_code: CODE }, {}), c.deps)).status, 401);
  assertEquals((await handleAppleToken(new Request("https://x/", { method: "GET" }), c.deps)).status, 405);
  const d = await tokenDeps({ configured: false });
  assertEquals((await handleAppleToken(post({ authorization_code: CODE }), d.deps)).status, 503);
  assertEquals(c.sent.length, 0);
});

// ---------- revoker ----------

Deno.test("appleRevoker: non-Apple user → nothing; not configured → notice; no token → notice", async () => {
  const { cfg } = await config();
  const logs: string[] = [];
  const f = fakeFetch(200);
  let loads = 0;
  const base = {
    apple: cfg,
    load: () => {
      loads++;
      return Promise.resolve(null);
    },
    remove: () => Promise.resolve(),
    cipher: await tokenCipher(null),
    fetch: f.fn,
    log: (m: string, e?: Record<string, unknown>) => logs.push(m + " " + JSON.stringify(e ?? {})),
  };
  await appleRevoker(base)({ id: USER_ID, providers: ["google"] });
  await appleRevoker(base)({ id: USER_ID });
  assertEquals([loads, logs.length, f.sent.length], [0, 0, 0]);

  await appleRevoker({ ...base, apple: null })({ id: USER_ID, providers: ["apple"] });
  assert(
    logs.some((l) => l.startsWith("delete-account: Apple token not revoked, Sign in with Apple key not configured")),
  );
  assertEquals(loads, 0);

  await appleRevoker(base)({ id: USER_ID, providers: ["apple"] });
  assert(logs.some((l) => l.startsWith("delete-account: Apple identity without a stored token")));
  assertEquals(f.sent.length, 0);
  assertClean(logs);
});

// ---------- the code must belong to the account's Apple ID ----------

function idToken(sub: string): string {
  const enc = (v: unknown) => btoa(JSON.stringify(v)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  return `${enc({ alg: "RS256" })}.${enc({ sub, aud: "com.voylark.airbourne" })}.sig`;
}

Deno.test("apple: idTokenSubject and appleSubjectsOf", () => {
  assertEquals(idTokenSubject(idToken("001234.abc.0901")), "001234.abc.0901");
  for (const bad of [undefined, 5, "", "x", "a.!!!.c", `a.${btoa("{}")}.c`]) assertEquals(idTokenSubject(bad), null);
  assertEquals(
    appleSubjectsOf({
      identities: [
        { provider: "apple", id: "001234.abc.0901", identity_data: { sub: "001234.abc.0901" } },
        { provider: "google", id: "1099", identity_data: { sub: "1099" } },
      ],
    }),
    ["001234.abc.0901"],
  );
  assertEquals(appleSubjectsOf({ identities: null }), []);
});

Deno.test("apple-token: a code of another Apple ID → 400 apple_mismatch, its token revoked, nothing stored", async () => {
  const f = fakeFetch(200, { refresh_token: REFRESH, id_token: idToken("999999.other.0001") });
  const t = await tokenDeps({
    fetch: f.fn,
    getUser: (jwt) =>
      Promise.resolve(jwt === JWT ? { id: USER_ID, providers: ["apple"], appleSubjects: ["001234.abc.0901"] } : null),
  });
  const res = await handleAppleToken(post({ authorization_code: CODE }), t.deps);
  assertEquals([res.status, await res.json()], [400, { error: "apple_mismatch" }]);
  assertEquals(t.stored.length, 0);
  assertEquals(f.sent.map((s) => s.url), [APPLE_TOKEN_URL, APPLE_REVOKE_URL]);
  assertEquals(f.sent[1].form.get("token"), REFRESH);
  assertClean(t.logs);
});

Deno.test("apple-token: the account's own Apple ID, or an unknown one, is stored", async () => {
  for (const known of [["001234.abc.0901"], [], undefined]) {
    const f = fakeFetch(200, { refresh_token: REFRESH, id_token: idToken("001234.abc.0901") });
    const t = await tokenDeps({
      fetch: f.fn,
      getUser: () => Promise.resolve({ id: USER_ID, providers: ["apple"], appleSubjects: known }),
    });
    const res = await handleAppleToken(post({ authorization_code: CODE }), t.deps);
    assertEquals(res.status, 200, JSON.stringify(known));
    assertEquals(t.stored.length, 1);
    assertEquals(f.sent.length, 1);
    assertClean(t.logs);
  }
});
