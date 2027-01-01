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

test("logs sensitive hits and rejections once without path, query, identifiers or headers", async (t) => {
  const events = [];
  t.mock.method(console, "log", (line) => events.push(JSON.parse(line)));
  t.mock.method(globalThis, "fetch", () => Promise.resolve(new Response("origin", { status: 404 })));
  const req = (path) => new Request("https://example.org/" + path + "?token=private", {
    headers: { "CF-Connecting-IP": "192.0.2.1", authorization: "Bearer private" },
  });
  for (const path of ["%2Eenv.local", "admin/private", "private.sql.gz", "private.js.map", "%zz"]) {
    assert.equal(await (await worker.fetch(req(path), {})).text(), "origin");
  }
  await worker.fetch(req("private"), { PUBLIC_LIMIT: { limit: () => ({ success: false }) } });
  assert.deepEqual(events.map(({ at, ...event }) => {
    assert.ok(Number.isFinite(Date.parse(at)));
    return event;
  }), [
    ...Array(4).fill({ event: "sensitive_path", endpoint: "website", status: 404 }),
    { event: "request_rejected", endpoint: "website", status: 404 },
    { event: "request_rejected", endpoint: "website", status: 429 },
  ]);
});

test("launch copy links directly to the live iPhone listing", async () => {
  const { readFile } = await import("node:fs/promises");
  const listing = "https://apps.apple.com/app/id6845863471";
  for (const page of ["index", "404", "support/index", "delete-account/index", "privacy/index", "terms/index", "pro/index"]) {
    const html = await readFile(new URL(`../web/${page}.html`, import.meta.url), "utf8");
    assert.doesNotMatch(html, /early(?:%20| )access|coming soon|#waitlist|waitlist\.js/i, page);
    const links = [...html.matchAll(/<a\b[^>]*href="(https:\/\/apps\.apple\.com\/[^"]+)"/g)];
    assert.ok(links.length > 0, page);
    for (const [, href] of links) assert.equal(href, listing, page);
    if (page === "index") {
      assert.match(html, /available worldwide on iPhone/i);
      assert.doesNotMatch(html, /Android|Google Play|early 2027/i);
      assert.ok(links.length >= 4, "navigation, hero, FAQ and closing download links");
    }
  }
});

test("share, privacy and support pages give the same 24-hour limit", async () => {
  const { readFile } = await import("node:fs/promises");
  for (const page of ["index", "privacy/index", "support/index", "share/index"]) {
    const html = await readFile(new URL(`../staging/share-v2/${page}.html`, import.meta.url), "utf8");
    assert.match(html, /24 hours after (?:creation|it was created)/i, page);
    assert.doesNotMatch(html, /two days after the flight lands/i, page);
  }
});

test("the flight guide describes departure planning and opening alerts", async () => {
  const { readFile } = await import("node:fs/promises");
  const page = await readFile(new URL("../staging/share-v2/index.html", import.meta.url), "utf8");
  assert.match(page, /1 hour and 40 minutes before departure/);
  assert.match(page, /60 minutes for the drive/);
  assert.match(page, /web check-in opens/i);
  assert.doesNotMatch(page, /airport cab|\bUber\b|check-in closes|before it closes/i);
});
