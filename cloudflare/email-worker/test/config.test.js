// wrangler.toml guards: the stored logs must never carry the recipient address (the user's token).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const toml = readFileSync(new URL("../wrangler.toml", import.meta.url), "utf8");

test("wrangler.toml turns Cloudflare's invocation log off (it records rcptTo = trips+<token>@...)", () => {
  assert.match(toml, /^\[observability\.logs\]\s*$/m);
  assert.match(toml, /^invocation_logs\s*=\s*false\s*$/m);
});

test("wrangler.toml holds no secret and keeps the URL placeholder for the owner", () => {
  assert.doesNotMatch(toml, /^\s*(?:INBOUND_EMAIL_SECRET|INBOUND_EMAIL_WORKER_SIGNING_SECRET)\s*=/m);
  assert.match(toml, /^INBOUND_URL = "https:\/\/<project-ref>\.supabase\.co\/functions\/v1\/inbound-email"$/m);
  assert.match(toml, /^workers_dev = false$/m);
});
