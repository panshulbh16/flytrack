// The Cloudflare Email Worker → inbound-email path (docs/LAUNCH_CORE_SPEC.md C.4 to C.6, C.10): signature,
// sender checks, de-duplication, daily limit, Gmail confirmation, and the import through the rule parsers.
import { assert, assertEquals, assertFalse } from "@std/assert";
import {
  type EmailImportRow,
  handleInboundEmail,
  type InboundDeps,
  type InboundUser,
  MAX_EMAILS_PER_DAY,
  MAX_REQUEST_BYTES,
  messageHash,
  parseInboundEmail,
  sha256Hex,
} from "../_shared/email.ts";
import {
  isBounce,
  parseInboundMeta,
  signInbound,
  verifyInboundSignature,
} from "../_shared/email-cloudflare.ts";
import type { GmailConfirmation } from "../_shared/gmail-confirmation.ts";
import GMAIL from "./fixtures/email/booking/gmail-forwarding-confirmation.ts";
import { BOOKING_FIXTURES } from "./fixtures/email/booking/index.ts";
import { POSTMARK_INDIGO, POSTMARK_TOKEN } from "./fixtures/email/postmark-inbound.ts";

const SECRET = "test-secret-do-not-use";
const NOW = new Date("2026-12-02T10:00:00Z");
const TS = String(Math.floor(NOW.getTime() / 1000));
const TOKEN = "abcdefghjk";
const TO = `trips+${TOKEN}@in.airbourne.voylark.com`;
const PRO: InboundUser = { userId: "user-pro", isPro: true, alertLanguage: null };
const FREE: InboundUser = { userId: "user-free", isPro: false, alertLanguage: null };
const INDIGO = BOOKING_FIXTURES.find((f) => f.name === "indigo-oneway")!;

interface Harness {
  deps: InboundDeps;
  records: EmailImportRow[];
  confirmations: { userId: string; c: GmailConfirmation }[];
  searches: string[];
  tracked: [string, string | null][];
  parsed: number;
  logs: string[];
  today: number;
}

function harness(over: Partial<InboundDeps> = {}): Harness {
  const h: Harness = { deps: null as unknown as InboundDeps, records: [], confirmations: [], searches: [], tracked: [], parsed: 0, logs: [], today: 0 };
  h.deps = {
    secret: SECRET,
    now: () => NOW,
    findUser: (t) => Promise.resolve(t === TOKEN || t === POSTMARK_TOKEN ? PRO : t === "freeuser22" ? FREE : null),
    parse: () => {
      h.parsed++;
      return Promise.resolve({ ok: false, error: "not_configured" }); // no ANTHROPIC_API_KEY
    },
    search: (_u, flight, date) => {
      h.searches.push(`${flight} ${date}`);
      return Promise.resolve({ ok: true, legs: [{ id: `${flight}|${date}`, dep_iata: "DEL", arr_iata: "BOM" }] });
    },
    track: (_u, id, pnr) => {
      h.tracked.push([id, pnr]);
      return Promise.resolve("added");
    },
    record: (row) => {
      h.records.push(row);
      return Promise.resolve();
    },
    notify: () => Promise.resolve(),
    log: (msg, extra) => h.logs.push(JSON.stringify({ msg, ...extra })),
    // email_imports, as the Edge Function reads it
    seenMessage: (userId, hash) =>
      Promise.resolve(h.records.some((r) => r.userId === userId && r.messageHash === hash && r.status !== "error")),
    countToday: (userId) => Promise.resolve(h.today + h.records.filter((r) => r.userId === userId).length),
    storeConfirmation: (userId, c) => {
      h.confirmations.push({ userId, c });
      return Promise.resolve();
    },
    ...over,
  };
  return h;
}

/** A request exactly as the worker sends it. */
async function signed(body: unknown, opts: { secret?: string; ts?: string; tamper?: (raw: string) => string; headers?: Record<string, string> } = {}) {
  const raw = typeof body === "string" ? body : JSON.stringify(body);
  const ts = opts.ts ?? TS;
  const signature = await signInbound(opts.secret ?? SECRET, ts, raw);
  return new Request("https://x.supabase.co/functions/v1/inbound-email", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-inbound-source": "cloudflare",
      "x-inbound-timestamp": ts,
      "x-inbound-signature": signature,
      ...opts.headers,
    },
    body: opts.tamper ? opts.tamper(raw) : raw,
  });
}

function workerBody(over: Record<string, unknown> = {}) {
  return {
    v: 1,
    to: TO,
    token: TOKEN,
    envelope_from: "asha@example.com",
    from: INDIGO.from,
    subject: INDIGO.subject,
    message_id: "<CAF-0001@mail.example.com>",
    date: "2026-12-02T08:14:00Z",
    text: INDIGO.text,
    html: "",
    truncated: false,
    attachments: [],
    attachments_dropped: 0,
    ...over,
  };
}

// ---------- signature ----------

Deno.test("signature: the shared test vector", async () => {
  const body = '{"v":1,"to":"trips+abcdefghjk@in.airbourne.voylark.com"}';
  assertEquals(
    await signInbound("test-secret-do-not-use", "1796212800", body),
    "v1=ddb8d46da37d0b4ded2f8108ce2a8c3473af3805dfb12a1f28546a2a3e8803ac",
  );
  // bytes and string give the same result
  assertEquals(
    await signInbound("test-secret-do-not-use", "1796212800", new TextEncoder().encode(body)),
    "v1=ddb8d46da37d0b4ded2f8108ce2a8c3473af3805dfb12a1f28546a2a3e8803ac",
  );
  const headers = new Headers({
    "x-inbound-timestamp": "1796212800",
    "x-inbound-signature": "v1=ddb8d46da37d0b4ded2f8108ce2a8c3473af3805dfb12a1f28546a2a3e8803ac",
  });
  const at = (offset: number) => new Date((1796212800 + offset) * 1000);
  const bytes = new TextEncoder().encode(body);
  assert(await verifyInboundSignature(headers, bytes, "test-secret-do-not-use", at(0)));
  assert(await verifyInboundSignature(headers, bytes, "test-secret-do-not-use", at(300)), "300 s is still fine");
  assert(await verifyInboundSignature(headers, bytes, "test-secret-do-not-use", at(-300)));
  assertFalse(await verifyInboundSignature(headers, bytes, "test-secret-do-not-use", at(301)), "301 s is stale");
  assertFalse(await verifyInboundSignature(headers, bytes, "test-secret-do-not-use", at(-301)));
  assertFalse(await verifyInboundSignature(headers, bytes, "another-secret", at(0)));
  assertFalse(await verifyInboundSignature(headers, new TextEncoder().encode(body + " "), "test-secret-do-not-use", at(0)));
  assertFalse(await verifyInboundSignature(headers, bytes, "", at(0)));
  for (const bad of ["", "v1=", "v2=ddb8", "ddb8d46da37d0b4ded2f8108ce2a8c3473af3805dfb12a1f28546a2a3e8803ac", "v1=DDB8D46DA37D0B4DED2F8108CE2A8C3473AF3805DFB12A1F28546A2A3E8803AC"]) {
    const h = new Headers({ "x-inbound-timestamp": "1796212800", "x-inbound-signature": bad });
    assertFalse(await verifyInboundSignature(h, bytes, "test-secret-do-not-use", at(0)), bad);
  }
  for (const badTs of ["", "abc", "1796212800.5", "-1796212800"]) {
    const h = new Headers({ "x-inbound-timestamp": badTs, "x-inbound-signature": "v1=ddb8d46da37d0b4ded2f8108ce2a8c3473af3805dfb12a1f28546a2a3e8803ac" });
    assertFalse(await verifyInboundSignature(h, bytes, "test-secret-do-not-use", at(0)), badTs);
  }
});

Deno.test("inbound-email: a signed worker request is accepted without x-inbound-secret and imported by the rules", async () => {
  const h = harness();
  const res = await handleInboundEmail(await signed(workerBody()), h.deps);
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { ok: true, status: "added", flights_added: 1 });
  assertEquals(h.searches, ["6E 2341 2026-12-12"]);
  assertEquals(h.tracked, [["6E 2341|2026-12-12", "T6QW3N"]]);
  assertEquals(h.parsed, 0, "no model, no key needed");
  const rec = h.records[0];
  assertEquals([rec.status, rec.flightsAdded, rec.parser, rec.source, rec.fromDomain], ["added", 1, "indigo", "cloudflare", "customer.goindigo.in"]);
  assertEquals(rec.messageHash, await sha256Hex("id:<CAF-0001@mail.example.com>"));
  // nothing of the email is recorded or logged
  const stored = JSON.stringify(h.records) + h.logs.join("\n");
  for (const bit of ["Asha", "T6QW3N", "asha@example.com", "CAF-0001", TOKEN, "Itinerary"]) assertFalse(stored.includes(bit), `${bit} leaked`);
});

Deno.test("inbound-email: stale timestamp, altered body, wrong secret and a missing signature are refused", async () => {
  const cases: [string, Request][] = [
    ["stale (301 s)", await signed(workerBody(), { ts: String(Number(TS) - 301) })],
    ["from the future (301 s)", await signed(workerBody(), { ts: String(Number(TS) + 301) })],
    ["body altered", await signed(workerBody(), { tamper: (raw) => raw.replace(TOKEN, "freeuser22") })],
    ["wrong secret", await signed(workerBody(), { secret: "not-the-secret" })],
    ["source cloudflare without a signature", new Request("https://x/", {
      method: "POST", headers: { "content-type": "application/json", "x-inbound-source": "cloudflare" }, body: JSON.stringify(workerBody()),
    })],
    // the shared secret does not rescue a request that claims to be the worker's
    ["source cloudflare with only the secret header", new Request("https://x/", {
      method: "POST", headers: { "x-inbound-source": "cloudflare", "x-inbound-secret": SECRET }, body: JSON.stringify(workerBody()),
    })],
    ["a bad signature next to the right secret header", new Request("https://x/", {
      method: "POST",
      headers: { "x-inbound-secret": SECRET, "x-inbound-timestamp": TS, "x-inbound-signature": "v1=" + "0".repeat(64) },
      body: JSON.stringify(workerBody()),
    })],
    ["signature without a timestamp", new Request("https://x/", {
      method: "POST", headers: { "x-inbound-signature": await signInbound(SECRET, TS, JSON.stringify(workerBody())) }, body: JSON.stringify(workerBody()),
    })],
  ];
  for (const [name, req] of cases) {
    const h = harness();
    const res = await handleInboundEmail(req, h.deps);
    assertEquals(res.status, 401, name);
    assertEquals(await res.json(), { error: "unauthorized" }, name);
    assertEquals([h.records.length, h.searches.length], [0, 0], name);
  }
  // 299 s old is fine
  const h = harness();
  assertEquals((await handleInboundEmail(await signed(workerBody(), { ts: String(Number(TS) - 299) }), h.deps)).status, 200);
  // a signed body that is too long to verify is refused, not processed
  const big = harness();
  const huge = await signed(workerBody({ html: "x".repeat(MAX_REQUEST_BYTES + 10) }));
  assertEquals((await handleInboundEmail(huge, big.deps)).status, 401);
  // signed but not JSON / no recipient → 400 as before
  assertEquals((await handleInboundEmail(await signed("not json"), harness().deps)).status, 400);
  assertEquals((await handleInboundEmail(await signed({ v: 1 }), harness().deps)).status, 400);
  // no secret configured → 503 whatever the headers
  const off = harness({ secret: undefined });
  assertEquals((await handleInboundEmail(await signed(workerBody()), off.deps)).status, 503);
});

Deno.test("inbound-email: the Postmark path is unchanged (Basic auth or the secret header)", async () => {
  const basic = "Basic " + btoa(`postmark:${SECRET}`);
  const h = harness();
  const res = await handleInboundEmail(
    new Request("https://x/", { method: "POST", headers: { authorization: basic }, body: JSON.stringify(POSTMARK_INDIGO) }),
    h.deps,
  );
  assertEquals(res.status, 200);
  assertEquals((await res.json()).status, "added");
  assertEquals([h.records[0].source, h.records[0].parser], ["postmark", "indigo"]);
  assert(h.records[0].messageHash, "Postmark's MessageID is hashed for de-duplication");

  // the neutral body with the secret header: source "other"
  const o = harness();
  const plain = await handleInboundEmail(
    new Request("https://x/", { method: "POST", headers: { "x-inbound-secret": SECRET }, body: JSON.stringify({ to: TO, from: INDIGO.from, subject: INDIGO.subject, text: INDIGO.text }) }),
    o.deps,
  );
  assertEquals((await plain.json()).status, "added");
  assertEquals([o.records[0].source, o.records[0].messageHash], ["other", null]);

  // no credentials at all: 401 with the Basic challenge, as before
  const none = await handleInboundEmail(new Request("https://x/", { method: "POST", body: JSON.stringify(POSTMARK_INDIGO) }), harness().deps);
  assertEquals(none.status, 401);
  assert(none.headers.get("www-authenticate")?.startsWith("Basic"));
});

Deno.test("inbound-email: token from the worker's field or the +tag; unknown recipients are ignored", async () => {
  const h = harness();
  // token field missing: read from `to`
  const { token: _t, ...noToken } = workerBody();
  assertEquals((await (await handleInboundEmail(await signed(noToken), h.deps)).json()).status, "added");
  // a malformed token field falls back to `to`
  const h2 = harness();
  assertEquals((await (await handleInboundEmail(await signed(workerBody({ token: "NOT A TOKEN" })), h2.deps)).json()).status, "added");
  const h3 = harness();
  const r = await handleInboundEmail(await signed(workerBody({ to: "trips+zzzzzzzzzz@in.airbourne.voylark.com", token: "zzzzzzzzzz" })), h3.deps);
  assertEquals(await r.json(), { ok: true, status: "ignored", reason: "unknown_recipient" });
  assertEquals(h3.records.length, 0);
});

// ---------- sender checks ----------

Deno.test("inbound-email: bounces and auto-replies are ignored without a record", async () => {
  const bodies = [
    workerBody({ envelope_from: "" }),
    workerBody({ envelope_from: "<>" }),
    workerBody({ envelope_from: "MAILER-DAEMON@mx.example.net" }),
    workerBody({ envelope_from: "postmaster@example.net" }),
    workerBody({ from: "Mail Delivery Subsystem <mailer-daemon@googlemail.example>" }),
    workerBody({ subject: "Undeliverable: Your IndiGo Itinerary" }),
    workerBody({ subject: "Delivery Status Notification (Failure)" }),
    workerBody({ subject: "Automatic reply: Your IndiGo Itinerary" }),
    workerBody({ subject: "Out of Office until Monday" }),
  ];
  for (const body of bodies) {
    const h = harness();
    const res = await handleInboundEmail(await signed(body), h.deps);
    assertEquals(await res.json(), { ok: true, status: "ignored", reason: "bounce" }, JSON.stringify(body).slice(0, 120));
    assertEquals([h.records.length, h.searches.length], [0, 0]);
  }
  assertFalse(isBounce("someone@gmail.example", "IndiGo <noreply@goindigo.in>", "Fwd: Your itinerary"));
  assertFalse(isBounce(null, "IndiGo <noreply@goindigo.in>", "Your itinerary"), "no envelope sender known (Postmark) is not a bounce");
  assert(isBounce("", "x@y.example", "hello"));
});

Deno.test("inbound-email: the same Message-ID twice is a duplicate; nothing is recorded or searched twice", async () => {
  const h = harness();
  const first = await handleInboundEmail(await signed(workerBody()), h.deps);
  assertEquals((await first.json()).status, "added");
  const again = await handleInboundEmail(await signed(workerBody()), h.deps);
  assertEquals(await again.json(), { ok: true, status: "duplicate" });
  assertEquals([h.records.length, h.searches.length, h.tracked.length], [1, 1, 1]);
  // another message with the same content but its own id is not a duplicate
  const other = await handleInboundEmail(await signed(workerBody({ message_id: "<CAF-0002@mail.example.com>" })), h.deps);
  assertEquals((await other.json()).status, "added");
  // the same id for another user is that user's own message
  const free = await handleInboundEmail(await signed(workerBody({ to: "trips+freeuser22@in.airbourne.voylark.com", token: "freeuser22" })), h.deps);
  assertEquals((await free.json()).status, "not_pro");

  // without a Message-ID: from + subject + date
  const a = parseInboundEmail(workerBody({ message_id: undefined }))!;
  const b = parseInboundEmail(workerBody({ message_id: undefined, date: "2026-12-02T09:00:00Z" }))!;
  assertEquals(await messageHash(a), await messageHash(parseInboundEmail(workerBody({ message_id: "" }))!));
  assert(await messageHash(a) !== await messageHash(b));
  assertEquals(await messageHash(parseInboundEmail({ to: TO, from: "x@y.example", subject: "s" })!), null, "no id and no date: no hash");
  // an import that ended in an error is not a duplicate: the same message can be forwarded again
  const failed = harness({ search: () => Promise.resolve({ ok: false as const, error: "provider_budget" as const }) });
  const f1 = await (await handleInboundEmail(await signed(workerBody({ message_id: "<retry-1@example.com>" })), failed.deps)).json();
  assertEquals(f1.status, "error");
  failed.deps.search = harness().deps.search;
  const f2 = await (await handleInboundEmail(await signed(workerBody({ message_id: "<retry-1@example.com>" })), failed.deps)).json();
  assertEquals(f2.status, "added", "a failed import may be forwarded again");
  const f3 = await (await handleInboundEmail(await signed(workerBody({ message_id: "<retry-1@example.com>" })), failed.deps)).json();
  assertEquals(f3.status, "duplicate", "once it worked, the same message is a duplicate again");
  // a failing duplicate check never blocks an import
  const broken = harness({ seenMessage: () => Promise.reject(new Error("db")) });
  assertEquals((await (await handleInboundEmail(await signed(workerBody()), broken.deps)).json()).status, "added");
});

Deno.test("inbound-email: the 31st email of the day is refused as sender_rate and nothing is parsed", async () => {
  const h = harness();
  h.today = MAX_EMAILS_PER_DAY - 1; // 29 so far today
  const ok = await handleInboundEmail(await signed(workerBody({ message_id: "<30@example.com>" })), h.deps);
  assertEquals((await ok.json()).status, "added", "the 30th is still imported");
  const over = await handleInboundEmail(await signed(workerBody({ message_id: "<31@example.com>" })), h.deps);
  assertEquals(await over.json(), { ok: true, status: "ignored", reason: "sender_rate" });
  assertEquals(h.searches.length, 1, "nothing parsed or searched over the limit");
  assertEquals([h.records[1].status, h.records[1].error, h.records[1].flightsAdded], ["error", "sender_rate", 0]);
  // the flood after it is not even recorded
  for (let i = 32; i < 40; i++) {
    const r = await handleInboundEmail(await signed(workerBody({ message_id: `<${i}@example.com>` })), h.deps);
    assertEquals((await r.json()).reason, "sender_rate");
  }
  assertEquals(h.records.length, 2);
  // a Gmail confirmation is also held back once the limit is reached
  const g = await handleInboundEmail(await signed(workerBody({ ...GMAIL, message_id: "<g@example.com>" })), h.deps);
  assertEquals((await g.json()).reason, "sender_rate");
  assertEquals(h.confirmations.length, 0);
});

// ---------- Gmail confirmation ----------

function gmailBody(over: Record<string, unknown> = {}) {
  return workerBody({
    envelope_from: "forwarding-noreply@google.com", from: GMAIL.from, subject: GMAIL.subject, text: GMAIL.text,
    message_id: "<gmail-confirm-1@google.com>", ...over,
  });
}

Deno.test("inbound-email: a Gmail confirmation is stored before the Pro gate, also for a free user", async () => {
  for (const [token, user] of [[TOKEN, PRO], ["freeuser22", FREE]] as const) {
    const h = harness();
    const res = await handleInboundEmail(await signed(gmailBody({ to: `trips+${token}@in.airbourne.voylark.com`, token })), h.deps);
    assertEquals(await res.json(), { ok: true, status: "confirmation" });
    assertEquals(h.confirmations, [{ userId: user.userId, c: GMAIL.expect }]);
    assertEquals(h.records.length, 1);
    assertEquals([h.records[0].status, h.records[0].error, h.records[0].flightsAdded, h.records[0].parser], ["no_flights", "gmail_confirmation", 0, null]);
    assertEquals([h.searches.length, h.parsed], [0, 0], "never parsed as a booking");
    // the link, the code and the account are stored for the app, but never logged or put in email_imports
    const stored = JSON.stringify(h.records) + h.logs.join("\n");
    for (const bit of ["482913675", "vf-%5B", "asha.example", "mail-settings"]) assertFalse(stored.includes(bit), `${bit} leaked`);
  }
});

Deno.test("inbound-email: a confirmation whose link is on another host is not stored", async () => {
  const evil = GMAIL.text.replaceAll("https://mail-settings.google.com/", "https://mail-settings.google.com.evil.example/");
  const h = harness();
  const res = await handleInboundEmail(await signed(gmailBody({ text: evil })), h.deps);
  assertEquals(h.confirmations, []);
  // it is then an ordinary email: no flights in it
  assertEquals(await res.json(), { ok: true, status: "no_flights", flights_added: 0 });
  assertEquals(h.records[0].error, null);

  // the right link from the wrong sender is not a confirmation either; a free user gets not_pro
  const f = harness();
  const spoof = await handleInboundEmail(await signed(gmailBody({ from: "Gmail Team <someone@example.com>", to: "trips+freeuser22@in.airbourne.voylark.com", token: "freeuser22" })), f.deps);
  assertEquals((await spoof.json()).status, "not_pro");
  assertEquals(f.confirmations, []);

  // storing fails → an error is recorded, the request still answers 200
  const broken = harness({ storeConfirmation: () => Promise.reject(new Error("db down")) });
  const r = await handleInboundEmail(await signed(gmailBody()), broken.deps);
  assertEquals(await r.json(), { ok: true, status: "error", flights_added: 0 });
  assertEquals(broken.records[0].error, "internal");
});

// ---------- the import path ----------

Deno.test("inbound-email: provider_budget from the search is recorded as search_provider_budget", async () => {
  const h = harness({ search: () => Promise.resolve({ ok: false, error: "provider_budget" }) });
  const round = BOOKING_FIXTURES.find((f) => f.name === "indigo-roundtrip")!;
  const res = await handleInboundEmail(await signed(workerBody({ from: round.from, subject: round.subject, text: round.text })), h.deps);
  assertEquals(await res.json(), { ok: true, status: "error", flights_added: 0 });
  assertEquals([h.records[0].status, h.records[0].error, h.records[0].parser], ["error", "search_provider_budget", "indigo"]);
});

Deno.test("inbound-email: free users are not_pro; with no key and nothing found the email is no_flights", async () => {
  const h = harness();
  const free = await handleInboundEmail(await signed(workerBody({ to: "trips+freeuser22@in.airbourne.voylark.com", token: "freeuser22" })), h.deps);
  assertEquals(await free.json(), { ok: true, status: "not_pro", flights_added: 0 });
  assertEquals(h.searches.length, 0);
  const news = BOOKING_FIXTURES.find((f) => f.name === "newsletter-no-flight")!;
  const res = await handleInboundEmail(await signed(workerBody({ from: news.from, subject: news.subject, text: news.text, message_id: "<n@x>" })), h.deps);
  assertEquals(await res.json(), { ok: true, status: "no_flights", flights_added: 0 });
  assertEquals([h.records[1].status, h.records[1].error, h.records[1].parser], ["no_flights", null, null]);
});

Deno.test("worker body: the additions are optional and ignored when absent", () => {
  assertEquals(parseInboundMeta({}), { envelopeFrom: null, messageId: null, date: null, truncated: false, attachmentsDropped: 0 });
  assertEquals(parseInboundMeta(workerBody({ truncated: true, attachments_dropped: 2 })), {
    envelopeFrom: "asha@example.com", messageId: "<CAF-0001@mail.example.com>", date: "2026-12-02T08:14:00Z", truncated: true, attachmentsDropped: 2,
  });
  assertEquals(parseInboundMeta({ envelope_from: 5, message_id: {}, attachments_dropped: -1, truncated: "yes" }), {
    envelopeFrom: null, messageId: null, date: null, truncated: false, attachmentsDropped: 0,
  });
  const e = parseInboundEmail(workerBody({ attachments: [{ filename: "ticket.pdf", content_type: "application/pdf", content_base64: "AAAA" }] }))!;
  assertEquals([e.to, e.token, e.attachments.length, e.meta?.messageId], [TO, TOKEN, 1, "<CAF-0001@mail.example.com>"]);
});
