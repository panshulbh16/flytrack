import { assert, assertEquals } from "@std/assert";
import { FcmPusher } from "../_shared/infrastructure/fcm.ts";
import { LogPusher } from "../_shared/infrastructure/log-pusher.ts";
import type { Pusher, PushMessage } from "../_shared/domain/notifications.ts";

async function account() {
  const pair = await crypto.subtle.generateKey({ name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" }, true, ["sign", "verify"]);
  const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  return JSON.stringify({ project_id: "synthetic", client_email: "synthetic@example.test", private_key: `-----BEGIN PRIVATE KEY-----\n${btoa(String.fromCharCode(...der))}\n-----END PRIVATE KEY-----` });
}

for (const adapter of ["log", "fcm"] as const) {
  Deno.test(`${adapter} notification contract: delivery preserves identity and message`, async () => {
    const sent: PushMessage[] = [];
    const message: PushMessage = { token: "device", data: { event_id: "stable-event", flight_id: "stable-flight", kind: "alert" } };
    const pusher: Pusher = adapter === "log" ? new LogPusher() : new FcmPusher(await account(), ((url, init) => {
      if (String(url).includes("oauth2")) return Promise.resolve(Response.json({ access_token: "synthetic", expires_in: 3600 }));
      sent.push(JSON.parse(String(init?.body)).message);
      return Promise.resolve(Response.json({ name: "synthetic-message" }));
    }) as typeof fetch);
    const result = await pusher.send(message);
    assertEquals(result.ok, true);
    assert(typeof result.messageId === "string");
    assertEquals(adapter === "log" ? (pusher as LogPusher).sent : sent, [message]);
  });
}

Deno.test("FCM retries transient responses with bounded attempts and stable event identity", async () => {
  let attempts = 0;
  const waits: number[] = [];
  const pusher = new FcmPusher(await account(), ((url, init) => {
    if (String(url).includes("oauth2")) {
      assert(init?.signal, "OAuth must also have a timeout");
      return Promise.resolve(Response.json({ access_token: "synthetic" }));
    }
    attempts++;
    assertEquals(JSON.parse(String(init?.body)).message.data.event_id, "same-event");
    return Promise.resolve(attempts < 3 ? new Response("busy", { status: 503 }) : Response.json({ name: "accepted" }));
  }) as typeof fetch, async (ms) => { waits.push(ms); });
  const result = await pusher.send({ token: "device", data: { event_id: "same-event" } });
  assertEquals(result.ok, true);
  assertEquals(attempts, 3);
  assertEquals(waits, [400, 800]);
});

Deno.test("FCM HTTP success without a message id never repeats an accepted POST", async () => {
  for (const payload of ["{}", "", "not-json", "null"]) {
    let sends = 0;
    const pusher = new FcmPusher(await account(), ((url) => {
      if (String(url).includes("oauth2")) return Promise.resolve(Response.json({ access_token: "synthetic" }));
      sends++;
      return Promise.resolve(new Response(payload, { status: 200 }));
    }) as typeof fetch, () => Promise.resolve());
    const result = await pusher.send({ token: "device", data: { event_id: "accepted-event" } });
    assertEquals(result.ok, true, "HTTP acknowledgement means accepted, not device-delivered");
    assertEquals(result.messageId, undefined);
    assertEquals(sends, 1);
  }
});

Deno.test("FCM retains valid registrations on generic 404 and deletes only structured token rejection", async () => {
  for (const [body, invalid] of [
    [{ error: { status: "NOT_FOUND", message: "Unknown project" } }, false],
    [{ error: { message: "UNREGISTERED mentioned in text" } }, false],
    [{ error: { details: [{ "@type": "type.googleapis.com/google.firebase.fcm.v1.FcmError", errorCode: "UNREGISTERED" }] } }, true],
  ] as const) {
    const pusher = new FcmPusher(await account(), ((url) => Promise.resolve(String(url).includes("oauth2")
      ? Response.json({ access_token: "synthetic" })
      : Response.json(body, { status: 404 }))) as typeof fetch);
    assertEquals((await pusher.send({ token: "device" })).invalidToken, invalid);
  }
});

Deno.test("FCM permanent OAuth rejection fails without retries and exposes no upstream body", async () => {
  let attempts = 0;
  const pusher = new FcmPusher(await account(), (() => {
    attempts++;
    return Promise.resolve(new Response("sensitive-upstream-details", { status: 401 }));
  }) as typeof fetch, () => Promise.resolve());
  const result = await pusher.send({ token: "device" });
  assertEquals(result.ok, false);
  assertEquals(result.retryable, false);
  assertEquals(attempts, 1);
  assert(!result.error?.includes("sensitive-upstream-details"));
});

Deno.test("FCM rechecks private access after backoff and before retrying delivery", async () => {
  let allowed = true;
  let sends = 0;
  const pusher = new FcmPusher(await account(), ((url) => {
    if (String(url).includes("oauth2")) return Promise.resolve(Response.json({ access_token: "test" }));
    sends++;
    return Promise.resolve(new Response("busy", { status: 503 }));
  }) as typeof fetch, () => {
    allowed = false;
    return Promise.resolve();
  });
  const result = await pusher.send({ token: "device" }, () => Promise.resolve(allowed));
  assertEquals(sends, 1);
  assertEquals(result, { ok: false, retryable: false, error: "access_ended" });
});
