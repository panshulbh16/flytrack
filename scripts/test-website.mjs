import test from "node:test";
import assert from "node:assert/strict";
import worker, { secure } from "../cloudflare/website.mjs";
test("preserves response and restricts frames", async () => {
  const r = secure(new Response("missing", { status: 404 }));
  assert.equal(r.status, 404);
  assert.equal(await r.text(), "missing");
  assert.match(r.headers.get("Content-Security-Policy"), /frame-ancestors 'none'/);
  assert.equal(r.headers.get("X-Frame-Options"), "DENY");
});
test("rate binding refuses requests before origin", async () => {
  const r = await worker.fetch(new Request("https://flightnudge.com", {headers: {"CF-Connecting-IP":"192.0.2.1"}}),
    {PUBLIC_LIMIT:{limit: async ({key}) => ({success:key !== "192.0.2.1"})}});
  assert.equal(r.status, 429);
});
test("Apple association file has a JSON content type, preserving origin errors and unrelated pages", async t => {
  const url = "https://flightnudge.com/.well-known/apple-app-site-association";
  let status = 200;
  t.mock.method(globalThis, "fetch", async () => new Response("{}", {
    status, headers: { "Content-Type": "application/octet-stream" }
  }));
  const ok = await worker.fetch(new Request(url), {});
  assert.equal(ok.headers.get("Content-Type"), "application/json");
  assert.deepEqual(await ok.json(), {});
  const other = await worker.fetch(new Request(url + ".txt"), {});
  assert.equal(other.headers.get("Content-Type"), "application/octet-stream");
  status = 404;
  const missing = await worker.fetch(new Request(url), {});
  assert.equal(missing.status, 404);
  assert.equal(missing.headers.get("Content-Type"), "application/octet-stream");
});
