// Guest → saved account merge (docs/ACCOUNTS_RELEASE_SPEC.md A.6, A.10) with fake deps.
import { assert, assertEquals } from "@std/assert";
import {
  handleMergeGuest,
  type MergeGuestDeps,
  type MergeRpcAnswer,
  MergeRpcError,
  type MergeUser,
} from "../_shared/merge-guest.ts";
import { userRef } from "../_shared/delete-account.ts";

const TARGET = "7b1e0c52-9d1e-4b7a-8c11-5a2e9d4b7c20";
const GUEST = "3f0c7a52-9d1e-4b7a-8c11-5a2e9d4b7c10";
const JWT = "header.payload.signature";
const TICKET = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789-_AbCdE"; // 43 chars
const RESULT = {
  moved: { user_flights: 3 },
  duplicates: { user_flights: 1 },
  flights_moved: 3,
  plan_upgraded: true,
  restore_purchases: true,
  forwarding_address_changed: false,
  calendar_link_changed: true,
};
const RESULT_BODY = {
  flights_moved: 3,
  plan_upgraded: true,
  restore_purchases: true,
  forwarding_address_changed: false,
  calendar_link_changed: true,
};

function fake(
  over: Partial<MergeGuestDeps> = {},
  user: MergeUser | null = { id: TARGET, isAnonymous: false },
  answer: MergeRpcAnswer = { ...RESULT, status: "data_moved", replay: false, guest_id: GUEST },
) {
  const calls: string[] = [];
  const logs: string[] = [];
  const args: Record<string, unknown[]> = {};
  const deps: MergeGuestDeps = {
    configured: true,
    getUser: (jwt) => {
      calls.push("getUser");
      return Promise.resolve(jwt === JWT ? user : null);
    },
    mergeData: (...a) => {
      calls.push("merge");
      args.merge = a;
      return Promise.resolve(answer);
    },
    deleteUserData: (...a) => {
      calls.push("data");
      args.data = a;
      return Promise.resolve({ devices: 1 });
    },
    deleteAuthUser: (...a) => {
      calls.push("auth");
      args.auth = a;
      return Promise.resolve("deleted");
    },
    finish: (...a) => {
      calls.push("finish");
      args.finish = a;
      return Promise.resolve();
    },
    rowsRemaining: (...a) => {
      calls.push("verify");
      args.verify = a;
      return Promise.resolve({});
    },
    log: (msg, extra) => logs.push(msg + " " + JSON.stringify(extra ?? {})),
    ...over,
  };
  return { deps, calls, logs, args };
}

function post(body: unknown, headers: Record<string, string> = { authorization: `Bearer ${JWT}` }) {
  return new Request("https://x.supabase.co/functions/v1/merge-guest", {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

function assertNoSecrets(logs: string[]) {
  const all = logs.join("\n");
  assert(!all.includes(GUEST), "no guest id in logs");
  assert(!all.includes(TARGET), "no target id in logs");
  assert(!all.includes(TICKET), "no ticket in logs");
  assert(!all.includes(JWT), "no JWT in logs");
}

Deno.test("merge-guest: happy path runs getUser → merge → data → auth → finish → verify and answers 200", async () => {
  const f = fake();
  const res = await handleMergeGuest(post({ ticket: TICKET, platform: "ios" }), f.deps);
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { ok: true, status: "done", replay: false, result: RESULT_BODY });
  assertEquals(f.calls, ["getUser", "merge", "data", "auth", "finish", "verify"]);
  assertEquals(f.args.merge, [TICKET, TARGET], "the target comes from the JWT, never from the body");
  assertEquals(f.args.data, [GUEST, "ios"]);
  assertEquals(f.args.auth, [GUEST]);
  assertEquals(f.args.finish, [TICKET, TARGET]);
  assertEquals(f.args.verify, [GUEST]);
  assertEquals(res.headers.get("access-control-allow-origin"), "*");
  assertNoSecrets(f.logs);
  const guestRef = await userRef(GUEST);
  assert(f.logs.some((l) => l.includes(guestRef)), "the guest is logged by its hash");
});

Deno.test("merge-guest: a target in the body is ignored; the JWT decides", async () => {
  const f = fake();
  const res = await handleMergeGuest(post({ ticket: TICKET, target: GUEST, user_id: GUEST }), f.deps);
  assertEquals(res.status, 200);
  assertEquals(f.args.merge, [TICKET, TARGET]);
});

Deno.test("merge-guest: anonymous caller → 403 target_is_guest and nothing else runs", async () => {
  const f = fake({}, { id: TARGET, isAnonymous: true });
  const res = await handleMergeGuest(post({ ticket: TICKET }), f.deps);
  assertEquals(res.status, 403);
  assertEquals(await res.json(), { error: "target_is_guest" });
  assertEquals(f.calls, ["getUser"]);
});

Deno.test("merge-guest: an anonymous-flagged caller with a linked Apple / Google identity is a saved account", async () => {
  const f = fake({}, { id: TARGET, isAnonymous: true, providers: ["anonymous", "apple"] });
  assertEquals((await handleMergeGuest(post({ ticket: TICKET }), f.deps)).status, 200);
  const g = fake({}, { id: TARGET, isAnonymous: true, providers: ["anonymous"] });
  assertEquals((await handleMergeGuest(post({ ticket: TICKET }), g.deps)).status, 403);
});

Deno.test("merge-guest: missing or bad JWT → 401", async () => {
  const f = fake();
  assertEquals((await handleMergeGuest(post({ ticket: TICKET }, {}), f.deps)).status, 401);
  assertEquals(
    (await handleMergeGuest(post({ ticket: TICKET }, { authorization: "Bearer nope" }), f.deps)).status,
    401,
  );
  const g = fake({ getUser: () => Promise.reject(new Error("boom")) });
  assertEquals((await handleMergeGuest(post({ ticket: TICKET }), g.deps)).status, 401);
  assert(!f.calls.includes("merge") && !g.calls.includes("merge"));
});

Deno.test("merge-guest: bad input → 400 and nothing is merged", async () => {
  for (
    const body of [
      "not json",
      [],
      {},
      { ticket: "short" },
      { ticket: TICKET + "x" },
      { ticket: TICKET.slice(0, 42) + "+" },
      { ticket: 42 },
      { ticket: TICKET, action: "discard" }, // after the MVP line
      { ticket: TICKET, action: "steal" },
    ]
  ) {
    const f = fake();
    const res = await handleMergeGuest(post(body), f.deps);
    assertEquals(res.status, 400, JSON.stringify(body));
    assertEquals(await res.json(), { error: "bad_input" });
    assertEquals(f.calls, ["getUser"]);
  }
  const ok = fake();
  assertEquals(
    (await handleMergeGuest(post({ ticket: TICKET, action: "merge", platform: "windows" }), ok.deps)).status,
    200,
  );
  assertEquals(ok.args.data, [GUEST, null], "unknown platform dropped");
});

Deno.test("merge-guest: method, CORS preflight and missing service key", async () => {
  const f = fake();
  const get = new Request("https://x.supabase.co/functions/v1/merge-guest", { method: "GET" });
  assertEquals((await handleMergeGuest(get, f.deps)).status, 405);
  const opt = new Request("https://x.supabase.co/functions/v1/merge-guest", { method: "OPTIONS" });
  assertEquals((await handleMergeGuest(opt, f.deps)).status, 200);
  const g = fake({ configured: false });
  const res = await handleMergeGuest(post({ ticket: TICKET }), g.deps);
  assertEquals(res.status, 503);
  assertEquals(await res.json(), { error: "not_configured" });
  assertEquals(f.calls.length + g.calls.length, 0);
});

Deno.test("merge-guest: each refusal of the RPC maps to its status, nothing is deleted", async () => {
  const cases: [string, number][] = [
    ["ticket_not_found", 404],
    ["same_account", 409],
    ["guest_not_anonymous", 409],
    ["target_is_guest", 403],
  ];
  for (const [code, status] of cases) {
    const f = fake({
      mergeData: () => {
        f.calls.push("merge");
        return Promise.reject(new MergeRpcError(code));
      },
    });
    const res = await handleMergeGuest(post({ ticket: TICKET }), f.deps);
    assertEquals(res.status, status, code);
    assertEquals(await res.json(), { error: code });
    assertEquals(f.calls, ["getUser", "merge"]);
    assertNoSecrets(f.logs);
  }
});

Deno.test("merge-guest: data stage failure → 500 data; auth is never called", async () => {
  const f = fake({
    mergeData: () => {
      f.calls.push("merge");
      return Promise.reject(new Error(`db down for ${GUEST}`));
    },
  });
  const res = await handleMergeGuest(post({ ticket: TICKET }), f.deps);
  assertEquals(res.status, 500);
  assertEquals(await res.json(), { error: "merge_failed", stage: "data" });
  assertEquals(f.calls, ["getUser", "merge"]);
  assertNoSecrets(f.logs);
  // an unknown P0001 code is a failure, not an answer
  const g = fake({ mergeData: () => Promise.reject(new MergeRpcError("something_else")) });
  assertEquals((await handleMergeGuest(post({ ticket: TICKET }), g.deps)).status, 500);
});

Deno.test("merge-guest: cleanup / auth / finish failures → 500 with their stage; later steps do not run", async () => {
  const a = fake({ deleteUserData: () => Promise.reject(new Error("x")) });
  let res = await handleMergeGuest(post({ ticket: TICKET }), a.deps);
  assertEquals([res.status, await res.json()], [500, { error: "merge_failed", stage: "cleanup" }]);
  assert(!a.calls.includes("auth") && !a.calls.includes("finish"));

  const b = fake({ deleteAuthUser: () => Promise.reject(new Error("x")) });
  res = await handleMergeGuest(post({ ticket: TICKET }), b.deps);
  assertEquals([res.status, await res.json()], [500, { error: "merge_failed", stage: "auth" }]);
  assert(!b.calls.includes("finish"));

  const c = fake({ finish: () => Promise.reject(new Error("x")) });
  res = await handleMergeGuest(post({ ticket: TICKET }), c.deps);
  assertEquals([res.status, await res.json()], [500, { error: "merge_failed", stage: "verify" }]);
  assert(!c.calls.includes("verify"));
  for (const f of [a, b, c]) assertNoSecrets(f.logs);
});

Deno.test("merge-guest: the guest's auth user already gone counts as success", async () => {
  const f = fake({
    deleteAuthUser: () => {
      f.calls.push("auth");
      return Promise.resolve("not_found");
    },
  });
  const res = await handleMergeGuest(post({ ticket: TICKET }), f.deps);
  assertEquals(res.status, 200);
  assertEquals(f.calls, ["getUser", "merge", "data", "auth", "finish", "verify"]);
});

Deno.test("merge-guest: retry of a data_moved merge deletes the guest again and answers replay", async () => {
  const f = fake({}, undefined, { ...RESULT, status: "data_moved", replay: true, guest_id: GUEST });
  const res = await handleMergeGuest(post({ ticket: TICKET }), f.deps);
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { ok: true, status: "done", replay: true, result: RESULT_BODY });
  assertEquals(f.calls, ["getUser", "merge", "data", "auth", "finish", "verify"]);
});

Deno.test("merge-guest: replay of a finished merge → 200 without any deletion", async () => {
  const f = fake({}, undefined, { ...RESULT, status: "done", replay: true, guest_id: null });
  const res = await handleMergeGuest(post({ ticket: TICKET }), f.deps);
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { ok: true, status: "done", replay: true, result: RESULT_BODY });
  assertEquals(f.calls, ["getUser", "merge"]);
});

Deno.test("merge-guest: leftover guest rows → one more cleanup; still leftover → logged by table, still 200", async () => {
  let n = 0;
  const f = fake({
    rowsRemaining: () => {
      f.calls.push("verify");
      n++;
      return Promise.resolve({ "push_log.user_id": 1 });
    },
  });
  const res = await handleMergeGuest(post({ ticket: TICKET }), f.deps);
  assertEquals(res.status, 200);
  assertEquals(f.calls, ["getUser", "merge", "data", "auth", "finish", "verify", "data", "verify"]);
  assert(f.logs.some((l) => l.includes("guest rows remain") && l.includes("push_log.user_id")));
  assertNoSecrets(f.logs);

  let m = 0;
  const g = fake({
    rowsRemaining: () => {
      g.calls.push("verify");
      const left: Record<string, number> = m++ === 0 ? { "push_log.user_id": 1 } : {};
      return Promise.resolve(left);
    },
  });
  assertEquals((await handleMergeGuest(post({ ticket: TICKET }), g.deps)).status, 200);
  assert(!g.logs.some((l) => l.includes("guest rows remain")));

  const h = fake({ rowsRemaining: () => Promise.reject(new Error("x")) });
  assertEquals(
    (await handleMergeGuest(post({ ticket: TICKET }), h.deps)).status,
    200,
    "verify errors never fail the user",
  );
});

Deno.test("merge-guest: an answer without a guest id is a data failure (nothing is deleted)", async () => {
  const f = fake({}, undefined, { ...RESULT, status: "data_moved", replay: false, guest_id: null });
  const res = await handleMergeGuest(post({ ticket: TICKET }), f.deps);
  assertEquals(res.status, 500);
  assertEquals(f.calls, ["getUser", "merge"]);
});
