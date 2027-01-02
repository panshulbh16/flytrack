import { secretKey } from "../_shared/supabase-keys.ts";
import { counter } from "./handler.ts";

Deno.serve(counter(async (kind) => {
  const key = secretKey();
  if (!key) throw new Error("unavailable");
  const headers = new Headers({ apikey: key, "Content-Type": "application/json" });
  if (!key.startsWith("sb_secret_")) headers.set("Authorization", "Bearer " + key);
  const response = await fetch(Deno.env.get("SUPABASE_URL") + "/rest/v1/rpc/count_homepage_event", {
    method: "POST",
    headers,
    body: JSON.stringify({ kind }),
    redirect: "error",
    signal: AbortSignal.timeout(4000),
  });
  await response.body?.cancel();
  if (!response.ok) throw new Error("unavailable");
}));
