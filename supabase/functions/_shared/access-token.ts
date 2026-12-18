// The issuer validates the access token's signature and revocation status through RFC 7662.
export interface AccountPrincipal {
  id: string;
  is_anonymous?: boolean;
}

export interface IdentityLink {
  issuer: string;
  subject: string;
  userId: string;
}

export function linkedAccount(
  links: IdentityLink[],
  issuer: string,
  subject: string,
): string | null {
  const matches = links.filter((link) =>
    link.issuer === issuer && link.subject === subject
  );
  if (matches.length !== 1) return null;
  const id = matches[0].userId;
  return typeof id === "string" &&
      /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id)
    ? id
    : null;
}

export function introspectedSession<T extends AccountPrincipal>(
  issuer: string,
  audience: string,
  introspect: (token: string) => Promise<Record<string, unknown>>,
  resolve: (issuer: string, subject: string) => Promise<T | null>,
): (token: string) => Promise<{ user: T; expiresAt: number } | null> {
  return async (token) => {
    if (!token || !issuer || !audience) return null;
    const claims = await introspect(token);
    const now = Date.now() / 1000;
    const audiences = Array.isArray(claims.aud) ? claims.aud : [claims.aud];
    if (
      claims.active !== true || claims.iss !== issuer ||
      !audiences.includes(audience) ||
      typeof claims.exp !== "number" || !Number.isFinite(claims.exp) ||
      claims.exp <= now ||
      (claims.nbf !== undefined &&
        (typeof claims.nbf !== "number" || claims.nbf > now)) ||
      typeof claims.sub !== "string" || !claims.sub
    ) return null;
    const user = await resolve(issuer, claims.sub);
    return user ? { user, expiresAt: claims.exp } : null;
  };
}

export function localIntrospection(endpoint: URL, authorization: string) {
  if (
    !["127.0.0.1", "[::1]"].includes(endpoint.hostname) ||
    endpoint.protocol !== "http:" || !authorization
  ) {
    throw new Error(
      "Local introspection requires an authenticated loopback endpoint",
    );
  }
  return async (token: string) => {
    const response = await fetch(endpoint, {
      method: "POST",
      redirect: "error",
      signal: AbortSignal.timeout(5000),
      headers: { Authorization: authorization },
      body: new URLSearchParams({ token, token_type_hint: "access_token" }),
    });
    if (!response.ok) throw new Error("Identity provider unavailable");
    return await response.json();
  };
}
