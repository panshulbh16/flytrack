// Account deletion (docs/LAUNCH_CORE_SPEC.md B.4, B.7) with fake deps.
import { assert, assertEquals } from "@std/assert";
import {
  type DeleteAccountDeps,
  type DeleteAccountUser,
  handleDeleteAccount,
  USER_STORAGE_PREFIXES,
  userRef,
} from "../_shared/delete-account.ts";
import { APPLE_REVOKE_URL, type AppleConfig, appleRevoker, type AppleRevokeDeps } from "../_shared/apple-signin.ts";
import { parseTokenKey, tokenCipher } from "../_shared/tripit.ts";

const USER_ID = "3f0c7a52-9d1e-4b7a-8c11-5a2e9d4b7c10";
const JWT = "header.payload.signature";
const COUNTS = { devices: 2, user_flights: 7, flight_shares: 0 };

function fake(over: Partial<DeleteAccountDeps> = {}, user: DeleteAccountUser | null = { id: USER_ID, isAnonymous: true }) {
  const calls: string[] = [];
  const logs: string[] = [];
  const args: Record<string, unknown[]> = {};
  const deps: DeleteAccountDeps = {
    configured: true,
    getUser: (jwt) => {
      calls.push("getUser");
      return Promise.resolve(jwt === JWT ? user : null);
    },
    deleteUserData: (...a) => {
      calls.push("data");
      args.data = a;
      return Promise.resolve(COUNTS);
    },
    removeStorage: (prefix) => {
      calls.push(`storage:${prefix}`);
      return Promise.resolve();
    },
    deleteAuthUser: () => {
      calls.push("auth");
      return Promise.resolve("deleted");
    },
    rowsRemaining: () => {
      calls.push("verify");
      return Promise.resolve({});
    },
    markDeleted: () => {
      calls.push("mark");
      return Promise.resolve();
    },
    log: (msg, extra) => logs.push(msg + " " + JSON.stringify(extra ?? {})),
    ...over,
  };
  return { deps, calls, logs, args };
}

function post(body: unknown, headers: Record<string, string> = { authorization: `Bearer ${JWT}` }) {
  return new Request("https://x.supabase.co/functions/v1/delete-account", {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

Deno.test("delete-account: happy path runs data → auth → verify → mark and answers 200", async () => {
  const f = fake();
  const res = await handleDeleteAccount(post({ confirm: "DELETE", platform: "ios" }), f.deps);
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { ok: true, deleted: true });
  assertEquals(f.calls, ["getUser", "data", "auth", "verify", "mark"]);
  assertEquals(f.args.data, [USER_ID, "ios", true]);
  assertEquals(res.headers.get("access-control-allow-origin"), "*");
  assertEquals(USER_STORAGE_PREFIXES.length, 0, "no user storage today");
});

Deno.test("delete-account: works for signed-in users; platform is optional and anything else is dropped", async () => {
  const f = fake({}, { id: USER_ID, isAnonymous: false });
  assertEquals((await handleDeleteAccount(post({ confirm: "DELETE" }), f.deps)).status, 200);
  assertEquals(f.args.data, [USER_ID, null, false]);
  const g = fake();
  assertEquals((await handleDeleteAccount(post({ confirm: "DELETE", platform: "windows" }), g.deps)).status, 200);
  assertEquals(g.args.data, [USER_ID, null, true]);
});

Deno.test("delete-account: confirm missing or wrong → 400 and nothing is deleted", async () => {
  for (const body of [{}, { confirm: "delete" }, { confirm: "DELETE " }, { confirm: true }, { platform: "ios" }]) {
    const f = fake();
    const res = await handleDeleteAccount(post(body), f.deps);
    assertEquals(res.status, 400);
    assertEquals(await res.json(), { error: "confirm_required" });
    assertEquals(f.calls, ["getUser"], "nothing called");
  }
  for (const body of ["not json", "[1]", '"DELETE"', ""]) {
    const f = fake();
    const res = await handleDeleteAccount(post(body), f.deps);
    assertEquals(res.status, 400);
    assertEquals(await res.json(), { error: "bad_input" });
    assertEquals(f.calls, ["getUser"]);
  }
});

Deno.test("delete-account: no JWT, a bad JWT or a user that no longer exists → 401", async () => {
  for (const headers of [{}, { authorization: "" }, { authorization: "Bearer wrong" }, { authorization: "Basic abc" }]) {
    const f = fake();
    const res = await handleDeleteAccount(post({ confirm: "DELETE" }, headers as Record<string, string>), f.deps);
    assertEquals(res.status, 401);
    assertEquals(await res.json(), { error: "unauthorized" });
    assert(!f.calls.includes("data") && !f.calls.includes("auth"));
  }
  // the auth user is already gone (a retry after success): the token no longer resolves
  const gone = fake({}, null);
  assertEquals((await handleDeleteAccount(post({ confirm: "DELETE" }), gone.deps)).status, 401);
  // a throwing auth lookup is also 401, never a crash
  const broken = fake({ getUser: () => Promise.reject(new Error("auth down")) });
  assertEquals((await handleDeleteAccount(post({ confirm: "DELETE" }), broken.deps)).status, 401);
});

Deno.test("delete-account: method and configuration", async () => {
  const f = fake();
  const get = await handleDeleteAccount(new Request("https://x/functions/v1/delete-account"), f.deps);
  assertEquals([get.status, await get.json()], [405, { error: "method" }]);
  const options = await handleDeleteAccount(new Request("https://x/", { method: "OPTIONS" }), f.deps);
  assertEquals(options.status, 200);
  const off = fake({ configured: false });
  const res = await handleDeleteAccount(post({ confirm: "DELETE" }), off.deps);
  assertEquals([res.status, await res.json()], [503, { error: "not_configured" }]);
  assertEquals(off.calls, []);
});

Deno.test("delete-account: the auth user already gone counts as success (idempotent retry)", async () => {
  const f = fake({ deleteAuthUser: () => Promise.resolve("not_found") });
  const res = await handleDeleteAccount(post({ confirm: "DELETE", platform: "android" }), f.deps);
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { ok: true, deleted: true });
});

Deno.test("delete-account: data step fails → 500 stage data, the auth user is not touched", async () => {
  const f = fake({
    deleteUserData: () => Promise.reject(new Error(`db error for ${USER_ID}`)),
  });
  const res = await handleDeleteAccount(post({ confirm: "DELETE" }), f.deps);
  assertEquals(res.status, 500);
  assertEquals(await res.json(), { error: "delete_failed", stage: "data" });
  assertEquals(f.calls, ["getUser"], "auth delete, verify and mark were not called");
});

Deno.test("delete-account: auth delete fails → 500 stage auth; verify finds rows → 500 stage verify", async () => {
  const a = fake({
    deleteAuthUser: () => {
      a.calls.push("auth");
      return Promise.reject(new Error("gotrue 500"));
    },
  });
  const res = await handleDeleteAccount(post({ confirm: "DELETE" }), a.deps);
  assertEquals([res.status, await res.json()], [500, { error: "delete_failed", stage: "auth" }]);
  assertEquals(a.calls, ["getUser", "data", "auth"]);

  const v = fake({ rowsRemaining: () => Promise.resolve({ "new_table.user_id": 3, "another.owner": 1 }) });
  const res2 = await handleDeleteAccount(post({ confirm: "DELETE" }), v.deps);
  assertEquals([res2.status, await res2.json()], [500, { error: "delete_failed", stage: "verify" }]);
  assert(!v.calls.includes("mark"), "not marked as deleted");
  assert(v.logs.some((l) => l.includes('"tables":["another.owner","new_table.user_id"]')), "the log names the tables");

  const e = fake({ rowsRemaining: () => Promise.reject(new Error("rpc failed")) });
  const res3 = await handleDeleteAccount(post({ confirm: "DELETE" }), e.deps);
  assertEquals([res3.status, await res3.json()], [500, { error: "delete_failed", stage: "verify" }]);
});

Deno.test("delete-account: a row written during the deletion is cleaned by a second data pass, then verified", async () => {
  let checks = 0;
  const f = fake({
    rowsRemaining: () => {
      f.calls.push("verify");
      // first check: a provider call logged by a search that was still running; after the second pass: none
      const left: Record<string, number> = ++checks === 1 ? { "provider_calls.user_id": 1 } : {};
      return Promise.resolve(left);
    },
  });
  const res = await handleDeleteAccount(post({ confirm: "DELETE" }), f.deps);
  assertEquals([res.status, await res.json()], [200, { ok: true, deleted: true }]);
  assertEquals(f.calls, ["getUser", "data", "auth", "verify", "data", "verify", "mark"]);
});

Deno.test("delete-account: storage prefixes are cleared between the data step and the auth delete", async () => {
  const f = fake({ storagePrefixes: ["tickets/{user}", "avatars/{user}"] });
  assertEquals((await handleDeleteAccount(post({ confirm: "DELETE" }), f.deps)).status, 200);
  assertEquals(f.calls, ["getUser", "data", "storage:tickets/{user}", "storage:avatars/{user}", "auth", "verify", "mark"]);
  const bad = fake({ storagePrefixes: ["tickets/{user}"], removeStorage: () => Promise.reject(new Error("storage down")) });
  const res = await handleDeleteAccount(post({ confirm: "DELETE" }), bad.deps);
  assertEquals([res.status, await res.json()], [500, { error: "delete_failed", stage: "data" }]);
  assert(!bad.calls.includes("auth"));
});

Deno.test("delete-account: store subscriber deletion and token revocation run but never fail the request", async () => {
  const order: string[] = [];
  const f = fake({
    revokeIdentityTokens: () => {
      order.push("revoke");
      return Promise.reject(new Error("apple down"));
    },
    deleteStoreSubscriber: () => {
      order.push("store");
      return Promise.reject(new Error("revenuecat 500"));
    },
  });
  const res = await handleDeleteAccount(post({ confirm: "DELETE" }), f.deps);
  assertEquals(res.status, 200);
  assertEquals(order, ["revoke", "store"]);
  assertEquals(f.calls, ["getUser", "data", "auth", "verify", "mark"]);
  // a failing mark does not turn a finished deletion into an error
  const m = fake({ markDeleted: () => Promise.reject(new Error("rpc")) });
  assertEquals((await handleDeleteAccount(post({ confirm: "DELETE" }), m.deps)).status, 200);
});

Deno.test("delete-account: logs carry the user_ref hash, never the account id", async () => {
  const ref = await userRef(USER_ID);
  assertEquals(ref.length, 64);
  // sha256("abc")
  assertEquals(await userRef("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
  const runs = [
    fake(),
    fake({ deleteUserData: () => Promise.reject(new Error(`boom ${USER_ID}`)) }),
    fake({ deleteAuthUser: () => Promise.reject(new Error(`boom ${USER_ID}`)) }),
    fake({ rowsRemaining: () => Promise.resolve({ "t.c": 1 }) }),
    fake({ deleteStoreSubscriber: () => Promise.reject(new Error(`boom ${USER_ID}`)) }),
  ];
  for (const f of runs) {
    await handleDeleteAccount(post({ confirm: "DELETE", platform: "ios" }), f.deps);
    assert(f.logs.length > 0);
    for (const line of f.logs) {
      assert(!line.includes(USER_ID), `account id in a log line: ${line}`);
      assert(!line.includes(JWT), "token in a log line");
      assert(line.includes(ref), `no user_ref in: ${line}`);
    }
  }
});

// ---------- Sign in with Apple revocation (docs/ACCOUNTS_RELEASE_SPEC.md A.7.4) ----------

async function appleSetup(
  apple: "configured" | "missing",
  stored: boolean,
  revokeStatus = 200,
  opts: { providers?: string[]; tokenKey?: boolean; storedToken?: string } = {},
) {
  let cfg: AppleConfig | null = null;
  if (apple === "configured") {
    const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
    const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
    let bin = "";
    for (const b of der) bin += String.fromCharCode(b);
    cfg = {
      teamId: "TEAM123456",
      keyId: "KEY1234567",
      privateKeyPem: `-----BEGIN PRIVATE KEY-----\n${btoa(bin)}\n-----END PRIVATE KEY-----`,
      clientIds: ["com.voylark.airbourne"],
    };
  }
  const keyed = await tokenCipher(parseTokenKey("00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"));
  const sealed = opts.storedToken ?? await keyed.seal("apple-refresh-1");
  // tokenKey: false = APPLE_TOKEN_KEY removed after the token was stored
  const cipher = opts.tokenKey === false ? await tokenCipher(null) : keyed;
  const marked: string[] = [];
  const order: string[] = [];
  const revoked: URLSearchParams[] = [];
  const f = fake({
    deleteAuthUser: () => {
      order.push("auth");
      return Promise.resolve("deleted");
    },
  }, { id: USER_ID, isAnonymous: false, providers: opts.providers ?? ["apple"] });
  const revokeDeps: AppleRevokeDeps = {
    apple: cfg,
    cipher,
    load: () => {
      order.push("load");
      return Promise.resolve(stored ? { clientId: "com.voylark.airbourne", refreshToken: sealed } : null);
    },
    markRevoked: (_userId, storedToken) => {
      order.push("markRevoked");
      marked.push(storedToken);
      return Promise.resolve();
    },
    fetch: ((url: string | URL | Request, init?: RequestInit) => {
      order.push(`fetch:${String(url)}`);
      revoked.push(new URLSearchParams(String(init?.body ?? "")));
      return Promise.resolve(new Response("", { status: revokeStatus }));
    }) as typeof fetch,
    log: f.deps.log,
  };
  f.deps.revokeIdentityTokens = appleRevoker(revokeDeps);
  return { f, order, revoked, marked, sealed };
}

Deno.test("delete-account: Apple user + key + stored token → revoked at Apple before the auth delete, row deleted", async () => {
  const { f, order, revoked, marked, sealed } = await appleSetup("configured", true);
  const res = await handleDeleteAccount(post({ confirm: "DELETE", platform: "ios" }), f.deps);
  assertEquals(res.status, 200);
  assertEquals(order, ["load", `fetch:${APPLE_REVOKE_URL}`, "markRevoked", "auth"]);
  assertEquals(marked, [sealed], "only the token that was revoked is dropped unqueued");
  assertEquals(revoked[0].get("token"), "apple-refresh-1", "the decrypted token is revoked");
  assertEquals(revoked[0].get("token_type_hint"), "refresh_token");
  assertEquals(revoked[0].get("client_id"), "com.voylark.airbourne");
  for (const line of f.logs) assert(!line.includes("apple-refresh-1") && !line.includes(USER_ID), line);
});

Deno.test("delete-account: Apple user without the key → row left for the queue, logged, deletion still 200", async () => {
  const { f, order } = await appleSetup("missing", true);
  const res = await handleDeleteAccount(post({ confirm: "DELETE" }), f.deps);
  assertEquals(res.status, 200);
  assertEquals(order, ["load", "auth"], "not marked revoked: the auth delete's cascade queues it");
  assert(
    f.logs.some((l) => l.startsWith("delete-account: Apple token queued for retry, Sign in with Apple key not configured")),
  );
});

Deno.test("delete-account: Apple refuses the revocation → logged, the account is still deleted", async () => {
  const { f, order } = await appleSetup("configured", true, 400);
  const res = await handleDeleteAccount(post({ confirm: "DELETE" }), f.deps);
  assertEquals(res.status, 200);
  assertEquals(order, ["load", `fetch:${APPLE_REVOKE_URL}`, "auth"], "not marked revoked: queued by the cascade");
  assert(f.logs.some((l) => l.startsWith("delete-account: revoke failed, Apple token queued for retry")));
  assert(f.logs.some((l) => l.includes('"error":"revoke_400"')));
});

Deno.test("delete-account: APPLE_TOKEN_KEY removed after storing → unreadable token logged and queued, deletion 200", async () => {
  const { f, order } = await appleSetup("configured", true, 200, { tokenKey: false });
  const res = await handleDeleteAccount(post({ confirm: "DELETE" }), f.deps);
  assertEquals([res.status, await res.json()], [200, { ok: true, deleted: true }]);
  assertEquals(order, ["load", "auth"], "nothing sent to Apple, row left for the queue");
  assert(f.logs.some((l) => l.startsWith("delete-account: Apple token queued for retry, stored token unreadable")));
  assert(!f.logs.some((l) => l.startsWith("delete-account: revoke failed {")), "handled, not an escaped error");
  for (const line of f.logs) assert(!line.includes(USER_ID), line);
});

Deno.test("delete-account: a plain-text token stored before the key was required is still revoked", async () => {
  const { f, order, revoked } = await appleSetup("configured", true, 200, { storedToken: "legacy-plain-refresh" });
  assertEquals((await handleDeleteAccount(post({ confirm: "DELETE" }), f.deps)).status, 200);
  assertEquals(order, ["load", `fetch:${APPLE_REVOKE_URL}`, "markRevoked", "auth"]);
  assertEquals(revoked[0].get("token"), "legacy-plain-refresh");
  for (const line of f.logs) assert(!line.includes("legacy-plain-refresh"), line);
});

Deno.test("delete-account: Apple identity without a stored token → notice, nothing sent", async () => {
  const { f, order } = await appleSetup("configured", false);
  assertEquals((await handleDeleteAccount(post({ confirm: "DELETE" }), f.deps)).status, 200);
  assertEquals(order, ["load", "auth"]);
  assert(f.logs.some((l) => l.startsWith("delete-account: Apple identity without a stored token")));
});

Deno.test("delete-account: a user who unlinked Apple but still has a stored token → revoked all the same", async () => {
  for (const providers of [["google"], []]) {
    const { f, order, revoked } = await appleSetup("configured", true, 200, { providers });
    assertEquals((await handleDeleteAccount(post({ confirm: "DELETE" }), f.deps)).status, 200);
    assertEquals(order, ["load", `fetch:${APPLE_REVOKE_URL}`, "markRevoked", "auth"], JSON.stringify(providers));
    assertEquals(revoked[0].get("token"), "apple-refresh-1");
  }
});

Deno.test("delete-account: no stored token and no Apple identity → nothing sent, no notice", async () => {
  const { f, order } = await appleSetup("configured", false, 200, { providers: ["google"] });
  assertEquals((await handleDeleteAccount(post({ confirm: "DELETE" }), f.deps)).status, 200);
  assertEquals(order, ["load", "auth"]);
  assert(!f.logs.some((l) => l.includes("Apple")), "no Apple notice for a non-Apple user");
});
