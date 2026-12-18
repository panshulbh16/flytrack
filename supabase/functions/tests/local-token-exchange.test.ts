import { assertEquals } from "@std/assert";
import { exchangeLocalToken } from "../../../scripts/local-token-exchange/handler.ts";

const base = "http://127.0.0.1";
const secret = "local-synthetic-key-".repeat(2);
const user = { id: "29000000-0000-4000-8000-000000000001", is_anonymous: true };
const request = (url = base) =>
  new Request(url, {
    method: "POST",
    headers: { authorization: "Bearer fixture" },
  });
const ttl = () => Math.floor(Date.now() / 1000);

Deno.test("local exchange signs a least-privilege JWT with capped lifetime and canonical ownership", async () => {
  for (const lifetime of [20, 120]) {
    const expiresAt = ttl() + lifetime;
    const res = await exchangeLocalToken(
      request(),
      base,
      secret,
      () => Promise.resolve({ user, expiresAt }),
    );
    assertEquals(res.status, 200);
    assertEquals(res.headers.get("cache-control"), "no-store");
    const { access_token, expires_in } = await res.json();
    const [h, p, s] = access_token.split(".");
    const bytes = (v: string) =>
      Uint8Array.from(
        atob(v.replaceAll("-", "+").replaceAll("_", "/")),
        (c) => c.charCodeAt(0),
      );
    const claims = JSON.parse(new TextDecoder().decode(bytes(p)));
    assertEquals(claims.sub, user.id);
    assertEquals(claims.role, "authenticated");
    assertEquals(claims.aud, "authenticated");
    assertEquals(claims.is_anonymous, true);
    assertEquals(claims.exp, Math.min(expiresAt, claims.iat + 60));
    assertEquals(expires_in, claims.exp - claims.iat);
    const key = await crypto.subtle.importKey(
      "raw",
      new TextEncoder().encode(secret),
      { name: "HMAC", hash: "SHA-256" },
      false,
      ["verify"],
    );
    assertEquals(
      await crypto.subtle.verify(
        "HMAC",
        key,
        bytes(s),
        new TextEncoder().encode(h + "." + p),
      ),
      true,
    );
  }
});

Deno.test("exchange denies missing, expired and incomplete identity; restricts both URLs and requires staging key", async () => {
  for (
    const session of [null, { user, expiresAt: ttl() - 1 }, {
      user: { id: user.id },
      expiresAt: ttl() + 30,
    }]
  ) {
    assertEquals(
      (await exchangeLocalToken(
        request(),
        base,
        secret,
        () => Promise.resolve(session),
      )).status,
      401,
    );
  }
  for (
    const [requestUrl, databaseUrl, key] of [
      ["https://example.invalid", base, secret],
      [base, "https://example.invalid", secret],
      [base, base, ""],
    ]
  ) {
    assertEquals(
      (await exchangeLocalToken(request(requestUrl), databaseUrl, key, () => {
        throw Error("unexpected verify");
      })).status,
      503,
    );
  }
});
