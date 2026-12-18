import { assertEquals } from "@std/assert";
import {
  introspectedSession,
  linkedAccount,
  localIntrospection,
} from "../_shared/access-token.ts";

Deno.test("local identity mapping requires a live issuer-validated access token", async () => {
  const claims = {
    active: true,
    iss: "local",
    aud: ["search"],
    sub: "external",
    exp: Date.now() / 1000 + 120,
  };
  function verify(overrides: Record<string, unknown>) {
    return introspectedSession(
      "local",
      "search",
      () => Promise.resolve({ ...claims, ...overrides }),
      (_issuer, subject) =>
        Promise.resolve(
          subject === "external" ? { id: "stable", is_anonymous: true } : null,
        ),
    )("token");
  }
  assertEquals(await verify({}), {
    user: { id: "stable", is_anonymous: true },
    expiresAt: claims.exp,
  });
  for (
    const change of [
      { active: false },
      { sub: "stable" },
      { iss: "other" },
      { aud: "other" },
      { exp: 0 },
      { exp: "future" },
      { nbf: claims.exp },
    ]
  ) {
    assertEquals(await verify(change), null);
  }
});

Deno.test("route introspection submits credentials and access token to the configured loopback issuer", async () => {
  const server = Deno.serve(
    { hostname: "127.0.0.1", port: 0, onListen() {} },
    async (request) => {
      const params = new URLSearchParams(await request.text());
      const active = request.method === "POST" &&
        request.headers.get("Authorization") === "Basic fixture" &&
        params.get("token") === "synthetic" &&
        params.get("token_type_hint") === "access_token";
      return Response.json({ active });
    },
  );
  try {
    const query = localIntrospection(
      new URL(`http://127.0.0.1:${server.addr.port}/introspect`),
      "Basic fixture",
    );
    assertEquals(await query("synthetic"), { active: true });
    assertEquals(await query("different"), { active: false });
  } finally {
    await server.shutdown();
  }
});

Deno.test("issuer-scoped subjects resolve one canonical UUID and deny unknown or ambiguous ownership", () => {
  const alice = {
    issuer: "a",
    subject: "123",
    userId: "10000000-0000-0000-0000-000000000001",
  };
  const bob = {
    issuer: "b",
    subject: "123",
    userId: "20000000-0000-0000-0000-000000000002",
  };
  const links = [alice, bob];
  assertEquals(linkedAccount(links, "a", "123"), alice.userId);
  assertEquals(linkedAccount(links, "b", "123"), bob.userId);
  assertEquals(linkedAccount(links, "a", bob.userId), null);
  assertEquals(
    linkedAccount([...links, { ...bob, issuer: "a" }], "a", "123"),
    null,
  );
  assertEquals(linkedAccount([{ ...alice, userId: "" }], "a", "123"), null);
});
