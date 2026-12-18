import { createClient } from "npm:@supabase/supabase-js@2";
import {
  introspectedSession,
  linkedAccount,
  localIntrospection,
} from "./access-token.ts";
import { serviceClient } from "./supabase-repo.ts";

export async function localAccountSession(token: string, url: string) {
  const endpoint = Deno.env.get("FLYTRACK_LOCAL_INTROSPECTION_URL");
  if (!endpoint) return null;
  if (!["127.0.0.1", "[::1]", "localhost"].includes(new URL(url).hostname)) {
    throw new Error("Local auth requires a loopback database");
  }
  const issuer = Deno.env.get("FLYTRACK_LOCAL_AUTH_ISSUER") ?? "";
  const links = JSON.parse(
    Deno.env.get("FLYTRACK_LOCAL_IDENTITY_LINKS") ?? "[]",
  );
  return await introspectedSession(
    issuer,
    Deno.env.get("FLYTRACK_LOCAL_AUTH_AUDIENCE") ?? "",
    localIntrospection(
      new URL(endpoint),
      Deno.env.get("FLYTRACK_LOCAL_INTROSPECTION_AUTH") ?? "",
    ),
    async (iss, sub) => {
      const id = linkedAccount(links, iss, sub);
      if (!id) return null;
      const { data, error } = await serviceClient().auth.admin.getUserById(
        id,
      );
      if (
        error || !data.user || data.user.id !== id ||
        (data.user.banned_until &&
          Date.parse(data.user.banned_until) > Date.now())
      ) {
        return null;
      }
      return data.user;
    },
  )(token);
}

export async function authenticateAccount(
  token: string,
  url: string,
  key: string,
) {
  if (Deno.env.get("FLYTRACK_LOCAL_INTROSPECTION_URL")) {
    return (await localAccountSession(token, url))?.user ?? null;
  }
  const userClient = createClient(url, key, {
    global: { headers: { Authorization: `Bearer ${token}` } },
    auth: { persistSession: false },
  });
  const { data, error } = await userClient.auth.getUser(token);
  return error ? null : data.user;
}
