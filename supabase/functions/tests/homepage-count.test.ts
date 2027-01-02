import { counter } from "../homepage-count/handler.ts";

Deno.test("only bounded public website increments, no response data", async () => {
  const calls: string[] = [];
  const handle = counter(async (kind) => {
    calls.push(kind);
  });
  const url = "https://example.test/homepage-count";
  const origin = "https://flightnudge.com";
  async function check(status: number, body?: string, headers = {}, path = "", method = "POST") {
    const r = await handle(new Request(url + path, { method, body, headers: { origin, ...headers } }));
    if (r.status !== status || r.body || r.headers.get("access-control-allow-origin") !== origin) {
      throw Error(String(status));
    }
  }
  await check(204, undefined, {}, "", "OPTIONS");
  await check(405, undefined, {}, "", "GET");
  await check(403, "view", { origin: "https://example.com" });
  await check(403, "view", { origin: "" });
  await check(403, "view", { "sec-gpc": "1" });
  await check(403, "view", { dnt: "1" });
  await check(400, "view", {}, "?id=1");
  await check(400, "view", {}, "/anything");
  await check(415, "view", { "content-type": "application/json" });
  for (const invalid of ["view ", "other", "store1", "x".repeat(10000)]) await check(400, invalid);
  await check(204, "view");
  await check(204, "store");
  if (calls.join() !== "view,store") throw Error("unexpected write");
});
