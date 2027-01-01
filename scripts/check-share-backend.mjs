// Probe the handler without sending a real share link or reading any flight.
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

export async function checkShareBackend(config, request = fetch) {
  const base = config.match(/^\s*SUPABASE_URL:\s*"(https:\/\/[a-z0-9-]+\.supabase\.co)"/m)?.[1];
  if (!base) throw new Error("Cannot determine the public share backend from config.js");
  const response = await request(base + "/functions/v1/shared-flight", {
    method: "OPTIONS", redirect: "error", cache: "no-store", signal: AbortSignal.timeout(15000),
  });
  if (response.status !== 204 || response.headers.get("x-flight-share-contract") !== "expiry-v2") {
    throw new Error("Website held: deploy and verify the expiry-aware shared-flight backend first.");
  }
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  await checkShareBackend(readFileSync(new URL("../web/share/config.js", import.meta.url), "utf8"));
}
