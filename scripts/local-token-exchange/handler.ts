import type { AccountPrincipal } from "../../supabase/functions/_shared/access-token.ts";

interface ExchangeSession {
  user: AccountPrincipal;
  expiresAt: number;
}

const json = (body: unknown, status: number) =>
  Response.json(body, {
    status,
    headers: { "cache-control": "no-store", pragma: "no-cache" },
  });

function base64Url(bytes: Uint8Array) {
  return btoa(String.fromCharCode(...bytes)).replaceAll("+", "-").replaceAll(
    "/",
    "_",
  ).replace(/=+$/, "");
}

export async function exchangeLocalToken(
  request: Request,
  databaseUrl: string,
  signingSecret: string,
  verify: (
    token: string,
    databaseUrl: string,
  ) => Promise<ExchangeSession | null>,
): Promise<Response> {
  if (request.method !== "POST") return json({ error: "method" }, 405);
  const loopback = (url: URL) =>
    ["127.0.0.1", "[::1]", "localhost"].includes(url.hostname) &&
    url.protocol === "http:";
  const encoder = new TextEncoder();
  try {
    if (
      !loopback(new URL(request.url)) || !loopback(new URL(databaseUrl)) ||
      encoder.encode(signingSecret).length < 32
    ) {
      return json({ error: "not_configured" }, 503);
    }
    const token = /^Bearer\s+(\S+)$/i.exec(
      request.headers.get("authorization") ?? "",
    )?.[1];
    if (!token) return json({ error: "unauthorized" }, 401);
    const session = await verify(token, databaseUrl);
    const now = Math.floor(Date.now() / 1000);
    if (
      !session || !Number.isFinite(session.expiresAt) ||
      Math.floor(session.expiresAt) <= now ||
      typeof session.user.is_anonymous !== "boolean" ||
      !/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(session.user.id)
    ) return json({ error: "unauthorized" }, 401);
    const exp = Math.min(now + 60, Math.floor(session.expiresAt));
    const claims = {
      sub: session.user.id,
      role: "authenticated",
      aud: "authenticated",
      is_anonymous: session.user.is_anonymous,
      iat: now,
      exp,
    };
    const encodeJson = (v: unknown) =>
      base64Url(encoder.encode(JSON.stringify(v)));
    const unsigned = encodeJson({ alg: "HS256", typ: "JWT" }) + "." +
      encodeJson(claims);
    const key = await crypto.subtle.importKey(
      "raw",
      encoder.encode(signingSecret),
      { name: "HMAC", hash: "SHA-256" },
      false,
      ["sign"],
    );
    const signature = await crypto.subtle.sign(
      "HMAC",
      key,
      encoder.encode(unsigned),
    );
    return json({
      access_token: unsigned + "." + base64Url(new Uint8Array(signature)),
      token_type: "bearer",
      expires_in: exp - now,
    }, 200);
  } catch {
    return json({ error: "auth_unavailable" }, 503);
  }
}
