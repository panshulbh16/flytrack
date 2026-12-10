// Sign in with Apple token storage and revocation (docs/ACCOUNTS_RELEASE_SPEC.md A.7, A.10), fake fetch only.
import { assert, assertEquals, assertRejects } from "@std/assert";
import {
  APPLE_REVOKE_URL,
  APPLE_TOKEN_URL,
  type AppleConfig,
  appleConfig,
  AppleError,
  type AppleRetryDeps,
  appleRevoker,
  appleSubjectsOf,
  type AppleTokenDeps,
  clientSecret,
  exchangeCode,
  handleAppleToken,
  idTokenSubject,
  pemToDer,
  providersOf,
  type QueuedRevocation,
  retryAppleRevocations,
  REVOKE_MAX_AGE_MS,
  REVOKE_MAX_ATTEMPTS,
  revokeBackoffMs,
  revokeToken,
} from "../_shared/apple-signin.ts";
import { parseTokenKey, tokenCipher } from "../_shared/tripit.ts";

const USER_ID = "5a1e0c52-9d1e-4b7a-8c11-5a2e9d4b7c30";
const JWT = "header.payload.signature";
const CODE = "c0de.apple.one.time";
const REFRESH = "r.apple-refresh-token-xyz";
const KEY_HEX = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";
const SUB = "001234.abc.0901";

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
    cfg: { teamId: "TEAM123456", keyId: "KEY1234567", privateKeyPem: pem, clientIds: ["com.flightnudge.ios"] },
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
    clientIds: ["com.flightnudge.ios", "app.heygate.flytrack"],
  });
  assertEquals(
    appleConfig(env({ ...full, APPLE_BUNDLE_ID: "com.example.app", APPLE_SERVICES_ID: "com.example.web" }))?.clientIds,
    [
      "com.example.app",
      "com.example.web",
      "app.heygate.flytrack",
    ],
  );
  assertEquals(appleConfig(env({ ...full, APPLE_BUNDLE_ID: "app.heygate.flytrack" }))?.clientIds, [
    "app.heygate.flytrack",
  ]);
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
  const jwt = await clientSecret(cfg, "com.flightnudge.ios", 1_800_000_000);
  const [h, p, s] = jwt.split(".");
  assertEquals(JSON.parse(new TextDecoder().decode(unb64url(h))), { alg: "ES256", kid: "KEY1234567" });
  assertEquals(JSON.parse(new TextDecoder().decode(unb64url(p))), {
    iss: "TEAM123456",
    iat: 1_800_000_000,
    exp: 1_800_000_300,
    aud: "https://appleid.apple.com",
    sub: "com.flightnudge.ios",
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
  assertEquals(await exchangeCode(cfg, "com.flightnudge.ios", CODE, f.fn), REFRESH);
  assertEquals(f.sent.length, 1);
  assertEquals(f.sent[0].url, APPLE_TOKEN_URL);
  assertEquals(f.sent[0].form.get("client_id"), "com.flightnudge.ios");
  assertEquals(f.sent[0].form.get("code"), CODE);
  assertEquals(f.sent[0].form.get("grant_type"), "authorization_code");
  assertEquals(f.sent[0].form.get("client_secret")?.split(".").length, 3);
  await assertRejects(() => exchangeCode(cfg, "x", CODE, fakeFetch(400, { error: "invalid_grant" }).fn), AppleError);
  await assertRejects(() => exchangeCode(cfg, "x", CODE, fakeFetch(200, { access_token: "a" }).fn), AppleError);
});

Deno.test("apple: revokeToken posts the right form to /auth/revoke; non-200 throws", async () => {
  const { cfg } = await config();
  const f = fakeFetch(200);
  await revokeToken(cfg, "com.flightnudge.ios", REFRESH, f.fn);
  assertEquals(f.sent[0].url, APPLE_REVOKE_URL);
  assertEquals(f.sent[0].form.get("client_id"), "com.flightnudge.ios");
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
  const f = fakeFetch(200, { refresh_token: REFRESH, id_token: idToken(SUB) });
  const stored: [string, string, string][] = [];
  const logs: string[] = [];
  const deps: AppleTokenDeps = {
    configured: true,
    apple: cfg,
    getUser: (jwt) => Promise.resolve(jwt === JWT ? { id: USER_ID, providers, appleSubjects: [SUB] } : null),
    cipher: await tokenCipher(parseTokenKey(KEY_HEX)),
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
  assertEquals([uid, clientId], [USER_ID, "com.flightnudge.ios"]);
  assert(sealed.startsWith("v1:") && !sealed.includes(REFRESH), "encrypted");
  assertEquals(await cipher.open(sealed), REFRESH);
  assertClean(t.logs);
});

Deno.test("apple-token: without APPLE_TOKEN_KEY nothing is stored (never plain text) → 503, code not exchanged", async () => {
  const t = await tokenDeps({ cipher: await tokenCipher(null) });
  const res = await handleAppleToken(post({ authorization_code: CODE }), t.deps);
  assertEquals([res.status, await res.json()], [503, { error: "token_key_missing" }]);
  assertEquals(t.stored.length, 0);
  assertEquals(t.sent.length, 0, "no token issued that could not be kept");
  assert(t.logs.some((l) => l.startsWith("apple-token: refused, APPLE_TOKEN_KEY not set")));
  // a malformed key counts as none
  const m = await tokenDeps({ cipher: await tokenCipher(parseTokenKey("not-a-key")) });
  assertEquals((await handleAppleToken(post({ authorization_code: CODE }), m.deps)).status, 503);
  assertEquals(m.stored.length + m.sent.length, 0);
  assertClean([...t.logs, ...m.logs]);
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

Deno.test("apple-token: a code of the pre-rename build (legacy client id) is exchanged, stored and revoked with that id", async () => {
  const { cfg } = await config();
  const sent: Sent[] = [];
  const fetchFn = ((input: string | URL | Request, init?: RequestInit) => {
    const form = new URLSearchParams(String(init?.body ?? ""));
    sent.push({ url: String(input), form });
    const ok = form.get("client_id") === "app.heygate.flytrack";
    const body = ok ? { refresh_token: REFRESH, id_token: idToken(SUB) } : { error: "invalid_grant" };
    return Promise.resolve(new Response(JSON.stringify(body), { status: ok ? 200 : 400 }));
  }) as typeof fetch;
  const t = await tokenDeps({
    apple: { ...cfg, clientIds: ["com.flightnudge.ios", "app.heygate.flytrack"] },
    fetch: fetchFn,
  });
  const res = await handleAppleToken(post({ authorization_code: CODE }), t.deps);
  assertEquals([res.status, await res.json()], [200, { ok: true, stored: true }]);
  assertEquals(sent.map((s) => s.form.get("client_id")), ["com.flightnudge.ios", "app.heygate.flytrack"]);
  assertEquals(t.stored.map(([, clientId]) => clientId), ["app.heygate.flytrack"]);
  assertClean(t.logs);
});

// ---------- revoker ----------

Deno.test("appleRevoker: no row → nothing (notice only for an Apple user); not configured → row left, notice", async () => {
  const { cfg } = await config();
  const logs: string[] = [];
  const f = fakeFetch(200);
  let loads = 0;
  const marked: string[] = [];
  const base = {
    apple: cfg,
    load: () => {
      loads++;
      return Promise.resolve(null);
    },
    markRevoked: (_u: string, t: string) => {
      marked.push(t);
      return Promise.resolve();
    },
    cipher: await tokenCipher(parseTokenKey(KEY_HEX)),
    fetch: f.fn,
    log: (m: string, e?: Record<string, unknown>) => logs.push(m + " " + JSON.stringify(e ?? {})),
  };
  await appleRevoker(base)({ id: USER_ID, providers: ["google"] });
  await appleRevoker(base)({ id: USER_ID });
  assertEquals([loads, logs.length, f.sent.length], [2, 0, 0]);

  await appleRevoker(base)({ id: USER_ID, providers: ["apple"] });
  assert(logs.some((l) => l.startsWith("delete-account: Apple identity without a stored token")));

  const row = { clientId: "com.flightnudge.ios", refreshToken: await base.cipher.seal(REFRESH) };
  await appleRevoker({ ...base, apple: null, load: () => Promise.resolve(row) })({ id: USER_ID, providers: ["apple"] });
  assert(
    logs.some((l) =>
      l.startsWith("delete-account: Apple token queued for retry, Sign in with Apple key not configured")
    ),
  );
  assertEquals([f.sent.length, marked.length], [0, 0], "row left for the cascade to queue");
  assertClean(logs);
});

Deno.test("appleRevoker: a stored token is revoked whatever the current providers (Apple unlinked)", async () => {
  const { cfg } = await config();
  const cipher = await tokenCipher(parseTokenKey(KEY_HEX));
  const sealed = await cipher.seal(REFRESH);
  for (const providers of [["google"], [], undefined]) {
    const f = fakeFetch(200);
    const marked: [string, string][] = [];
    await appleRevoker({
      apple: cfg,
      cipher,
      fetch: f.fn,
      load: () => Promise.resolve({ clientId: "com.flightnudge.ios", refreshToken: sealed }),
      markRevoked: (u, t) => {
        marked.push([u, t]);
        return Promise.resolve();
      },
      log: () => {},
    })({ id: USER_ID, providers });
    assertEquals(f.sent.map((x) => x.form.get("token")), [REFRESH], JSON.stringify(providers));
    assertEquals(marked, [[USER_ID, sealed]]);
  }
});

Deno.test("appleRevoker: APPLE_TOKEN_KEY gone → unreadable v1 token is a handled failure; a plain legacy row is revoked", async () => {
  const { cfg } = await config();
  const sealed = await (await tokenCipher(parseTokenKey(KEY_HEX))).seal(REFRESH);
  const logs: string[] = [];
  const f = fakeFetch(200);
  const marked: string[] = [];
  const deps = {
    apple: cfg,
    cipher: await tokenCipher(null),
    fetch: f.fn,
    load: () => Promise.resolve({ clientId: "com.flightnudge.ios", refreshToken: sealed }),
    markRevoked: (_u: string, t: string) => {
      marked.push(t);
      return Promise.resolve();
    },
    log: (m: string, e?: Record<string, unknown>) => logs.push(m + " " + JSON.stringify(e ?? {})),
  };
  await appleRevoker(deps)({ id: USER_ID, providers: ["apple"] }); // resolves: no throw
  assertEquals([f.sent.length, marked.length], [0, 0]);
  assert(logs.some((l) => l.startsWith("delete-account: Apple token queued for retry, stored token unreadable")));

  // a row stored in plain text before the key was required: revoked as it is, with or without the key
  for (const cipher of [await tokenCipher(null), await tokenCipher(parseTokenKey(KEY_HEX))]) {
    const g = fakeFetch(200);
    const load = () => Promise.resolve({ clientId: "com.flightnudge.ios", refreshToken: "plain-r" });
    await appleRevoker({ ...deps, cipher, fetch: g.fn, load })({ id: USER_ID });
    assertEquals(g.sent.map((x) => x.form.get("token")), ["plain-r"]);
  }
  assertEquals(marked, ["plain-r", "plain-r"]);
  assertClean(logs);
});

// ---------- the code must belong to the account's Apple ID ----------

function idToken(sub: string): string {
  const enc = (v: unknown) => btoa(JSON.stringify(v)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  return `${enc({ alg: "RS256" })}.${enc({ sub, aud: "com.flightnudge.ios" })}.sig`;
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

Deno.test("apple-token: the account's own Apple ID is stored", async () => {
  const f = fakeFetch(200, { refresh_token: REFRESH, id_token: idToken(SUB) });
  const t = await tokenDeps({
    fetch: f.fn,
    getUser: () => Promise.resolve({ id: USER_ID, providers: ["apple"], appleSubjects: ["000000.old.0001", SUB] }),
  });
  const res = await handleAppleToken(post({ authorization_code: CODE }), t.deps);
  assertEquals(res.status, 200);
  assertEquals(t.stored.length, 1);
  assertEquals(f.sent.length, 1);
  assertClean(t.logs);
});

Deno.test("apple-token: fails closed when the account's Apple ID is unknown → 409, code not exchanged", async () => {
  for (const known of [[], undefined]) {
    const f = fakeFetch(200, { refresh_token: REFRESH, id_token: idToken(SUB) });
    const t = await tokenDeps({
      fetch: f.fn,
      getUser: () => Promise.resolve({ id: USER_ID, providers: ["apple"], appleSubjects: known }),
    });
    const res = await handleAppleToken(post({ authorization_code: CODE }), t.deps);
    assertEquals([res.status, await res.json()], [409, { error: "apple_unverified" }], JSON.stringify(known));
    assertEquals([t.stored.length, f.sent.length], [0, 0]);
    assert(t.logs.some((l) => l.startsWith("apple-token: refused, the account's Apple ID is not known")));
    assertClean(t.logs);
  }
});

Deno.test("apple-token: fails closed when Apple's id_token has no sub → 409, the issued token revoked, nothing stored", async () => {
  for (const body of [{ refresh_token: REFRESH }, { refresh_token: REFRESH, id_token: "a.b.c" }]) {
    const f = fakeFetch(200, body);
    const t = await tokenDeps({ fetch: f.fn });
    const res = await handleAppleToken(post({ authorization_code: CODE }), t.deps);
    assertEquals([res.status, await res.json()], [409, { error: "apple_unverified" }]);
    assertEquals(t.stored.length, 0);
    assertEquals(f.sent.map((s) => s.url), [APPLE_TOKEN_URL, APPLE_REVOKE_URL]);
    assertEquals(f.sent[1].form.get("token"), REFRESH);
    assertClean(t.logs);
  }
});

// ---------- retry of queued revocations ----------

const NOW = new Date("2026-12-10T12:00:00Z");
const REF = "a".repeat(64);

async function retrySetup(rows: QueuedRevocation[], over: Partial<AppleRetryDeps> = {}, status = 200) {
  const { cfg } = await config();
  const f = fakeFetch(status);
  const removed: number[] = [];
  const rescheduled: [number, number, string, Date][] = [];
  const logs: string[] = [];
  const deps: AppleRetryDeps = {
    apple: cfg,
    cipher: await tokenCipher(parseTokenKey(KEY_HEX)),
    fetch: f.fn,
    claim: () => Promise.resolve(rows),
    remove: (id) => {
      removed.push(id);
      return Promise.resolve();
    },
    reschedule: (...a) => {
      rescheduled.push(a);
      return Promise.resolve();
    },
    now: () => NOW,
    log: (m, e) => logs.push(m + " " + JSON.stringify(e ?? {})),
    ...over,
  };
  return { deps, sent: f.sent, removed, rescheduled, logs };
}

async function queued(id: number, attempts = 0, ageMs = 3600_000, token?: string): Promise<QueuedRevocation> {
  return {
    id,
    userRef: REF,
    clientId: "com.flightnudge.ios",
    refreshToken: token ?? await (await tokenCipher(parseTokenKey(KEY_HEX))).seal(REFRESH),
    attempts,
    createdAt: new Date(NOW.getTime() - ageMs),
  };
}

Deno.test("apple-revoke-retry: a queued token is revoked and its row deleted; plain legacy rows too", async () => {
  const t = await retrySetup([await queued(1), await queued(2, 3, 3600_000, "plain-legacy")]);
  assertEquals(await retryAppleRevocations(t.deps), { claimed: 2, revoked: 2, retry: 0, gave_up: 0 });
  assertEquals(t.sent.map((s) => [s.url, s.form.get("token")]), [
    [APPLE_REVOKE_URL, REFRESH],
    [APPLE_REVOKE_URL, "plain-legacy"],
  ]);
  assertEquals(t.removed, [1, 2]);
  assertEquals(t.rescheduled, []);
  for (const l of t.logs) assert(!l.includes(REFRESH) && !l.includes("plain-legacy"), l);
});

Deno.test("apple-revoke-retry: a failure is rescheduled with a growing backoff; the last attempt gives up, logged", async () => {
  assertEquals([1, 2, 3, 5, 6, 9].map((n) => revokeBackoffMs(n) / 3600_000), [1, 2, 4, 16, 24, 24]);
  const t = await retrySetup(
    [await queued(1, 0), await queued(2, 2), await queued(3, REVOKE_MAX_ATTEMPTS - 1)],
    {},
    503,
  );
  assertEquals(await retryAppleRevocations(t.deps), { claimed: 3, revoked: 0, retry: 2, gave_up: 1 });
  assertEquals(t.rescheduled.map(([id, n, e, at]) => [id, n, e, at.getTime() - NOW.getTime()]), [
    [1, 1, "revoke_503", 3600_000],
    [2, 3, "revoke_503", 4 * 3600_000],
  ]);
  assertEquals(t.removed, [3]);
  assert(
    t.logs.some((l) =>
      l.startsWith("apple-revoke-retry: gave up, Apple token not revoked") &&
      l.includes(`"attempts":${REVOKE_MAX_ATTEMPTS}`) && l.includes(REF)
    ),
  );
});

Deno.test("apple-revoke-retry: a token older than the age limit is given up without a try", async () => {
  const t = await retrySetup([await queued(7, 1, REVOKE_MAX_AGE_MS + 1)]);
  assertEquals(await retryAppleRevocations(t.deps), { claimed: 1, revoked: 0, retry: 0, gave_up: 1 });
  assertEquals([t.sent.length, t.removed], [0, [7]]);
  assert(t.logs.some((l) => l.startsWith("apple-revoke-retry: gave up") && l.includes('"error":"too_old"')));
});

Deno.test("apple-revoke-retry: APPLE_TOKEN_KEY gone → sealed tokens wait, no attempt counted; plain rows still revoked", async () => {
  // a row already at the last attempt is not given up either: only the age limit applies while the key is gone
  const t = await retrySetup(
    [
      await queued(1),
      await queued(2, REVOKE_MAX_ATTEMPTS - 1),
      await queued(3, 0, 3600_000, "plain-legacy"),
      await queued(4, 0, REVOKE_MAX_AGE_MS + 1),
    ],
    { cipher: await tokenCipher(null) },
  );
  assertEquals(await retryAppleRevocations(t.deps), { claimed: 4, revoked: 1, retry: 2, gave_up: 1 });
  assertEquals(t.sent.map((s) => s.form.get("token")), ["plain-legacy"]);
  assertEquals(t.rescheduled.map(([id, n, e, at]) => [id, n, e, at.getTime() - NOW.getTime()]), [
    [1, 0, "token_key_missing", 6 * 3600_000],
    [2, REVOKE_MAX_ATTEMPTS - 1, "token_key_missing", 6 * 3600_000],
  ]);
  assertEquals(t.removed, [3, 4]);
  assertEquals(t.logs.filter((l) => l.startsWith("apple-revoke-retry: APPLE_TOKEN_KEY not set")).length, 1);
});

Deno.test("apple-revoke-retry: a key that cannot open the token (wrong or rotated) counts as a failed attempt", async () => {
  const other = await tokenCipher(parseTokenKey("11".repeat(32)));
  const t = await retrySetup([await queued(1), await queued(2, REVOKE_MAX_ATTEMPTS - 1)], { cipher: other });
  assertEquals(await retryAppleRevocations(t.deps), { claimed: 2, revoked: 0, retry: 1, gave_up: 1 });
  assertEquals(t.sent.length, 0);
  assertEquals(t.rescheduled.map(([id, n, e]) => [id, n, e]), [[1, 1, "token_unreadable"]]);
  assertEquals(t.removed, [2]);
});

Deno.test("apple-revoke-retry: without the Sign in with Apple key nothing is tried and no attempt is counted", async () => {
  const t = await retrySetup([await queued(1, 2), await queued(2, 0, REVOKE_MAX_AGE_MS + 1)], { apple: null });
  assertEquals(await retryAppleRevocations(t.deps), { claimed: 2, revoked: 0, retry: 1, gave_up: 1 });
  assertEquals(t.sent.length, 0);
  assertEquals(t.rescheduled.map(([id, n, e]) => [id, n, e]), [[1, 2, "not_configured"]]);
  assertEquals(t.removed, [2], "the age limit still applies");
  assert(t.logs.some((l) => l.startsWith("apple-revoke-retry: Sign in with Apple key not configured")));
});

Deno.test("apple-revoke-retry: a database error on one row is logged and the pass goes on; an empty queue is quiet", async () => {
  let n = 0;
  const t = await retrySetup([await queued(1), await queued(2)], {
    remove: () => (n++ === 0 ? Promise.reject(new Error("db")) : Promise.resolve()),
  });
  const stats = await retryAppleRevocations(t.deps);
  assertEquals([stats.claimed, stats.revoked], [2, 1]);
  assert(t.logs.some((l) => l.startsWith("apple-revoke-retry: queue update failed")));
  const e = await retrySetup([]);
  assertEquals(await retryAppleRevocations(e.deps), { claimed: 0, revoked: 0, retry: 0, gave_up: 0 });
  assertEquals(e.logs, []);
});
