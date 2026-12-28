import { assert, assertEquals } from "@std/assert";
import { calendarChange } from "../calendar-change/handler.ts";
const channel = "55555555-3333-4444-aaaa-222222222222";
const headers = {
  "x-goog-channel-id": channel,
  "x-goog-resource-id": "resource",
  "x-goog-resource-state": "exists",
  "x-goog-message-number": "2",
  "x-goog-channel-token": "a".repeat(64),
};
const post = (changes: Record<string, string> = {}) =>
  new Request("https://example.org", { method: "POST", headers: { ...headers, ...changes } });
Deno.test("calendar ignores malformed, sync and unsigned callbacks before database access", async () => {
  let calls = 0;
  for (
    const change of [
      { "x-goog-resource-state": "sync" },
      { "x-goog-message-number": "-1" },
      { "x-goog-channel-id": "bad" },
      { "x-goog-channel-token": "" },
      { "x-goog-resource-id": "" },
    ] as Record<string, string>[]
  ) {
    await calendarChange(post(change), () => {
      calls++;
      return Promise.resolve(null);
    }, {
      send: () => {
        calls++;
        return Promise.resolve({ ok: true });
      },
    });
  }
  assertEquals(calls, 0);
});
Deno.test("unclaimed callbacks never reach FCM", async () => {
  let sent = false;
  await calendarChange(post(), () => Promise.resolve(null), {
    send: () => {
      sent = true;
      return Promise.resolve({ ok: true });
    },
  });
  assert(!sent);
});
Deno.test("calendar sends only opaque channel to the claimed device and retries transient failure once", async () => {
  let calls = 0;
  const response = await calendarChange(post(), (args) => {
    assertEquals(args.p_channel, channel);
    assertEquals(args.p_hash.length, 64);
    assert(!JSON.stringify(args).includes("a".repeat(64)));
    return Promise.resolve("owned");
  }, {
    send: (m) => {
      assertEquals(m.token, "owned");
      assertEquals(m.apns?.payload, { aps: { "content-available": 1 }, calendar_channel: channel });
      calls++;
      return Promise.resolve({ ok: false, retryable: true });
    },
  });
  assertEquals(response.status, 204);
  assertEquals(calls, 2);
});
