// Unit tests of the email worker. Node's built-in runner, no network: `npm test`.
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  buildPayload,
  cap,
  deliver,
  fitPayload,
  formatAddress,
  handleEmail,
  isBounceSender,
  isPdf,
  LIMITS,
  maxRawBytes,
  normaliseDate,
  parseRecipient,
  REJECT_TEMPORARY,
  REJECT_TOO_LARGE,
  REJECT_UNKNOWN,
  retryDecision,
  selectAttachments,
  sign,
  signedHeaders,
  toBase64,
  tokenRef,
} from "../src/lib.js";

const DOMAIN = "in.flightnudge.com";
const TO = `trips+abcdefghjk@${DOMAIN}`;
const SECRET = "test-secret-do-not-use";
const WORKER_SECRET = "ab".repeat(32);

// ---- signature ----------------------------------------------------------------------------------------

test("signature reproduces the C.4 test vector", async () => {
  const body = `{"v":1,"to":"trips+abcdefghjk@in.flightnudge.com"}`;
  assert.equal(await sign(SECRET, "1796212800", body), "v1=0cfb196027b6f6912d91eef8519b1887344d9002d0210fc6cd3d4cdc23795f14");
  assert.equal(await sign(SECRET, "1796212800", new TextEncoder().encode(body)), "v1=0cfb196027b6f6912d91eef8519b1887344d9002d0210fc6cd3d4cdc23795f14");
});

test("signed headers carry source, timestamp in seconds and the signature over that timestamp", async () => {
  const body = `{"v":1,"to":"trips+abcdefghjk@in.flightnudge.com"}`;
  const h = await signedHeaders(SECRET, body, 1796212800_999);
  assert.deepEqual(h, {
    "content-type": "application/json",
    "x-inbound-source": "cloudflare",
    "x-inbound-timestamp": "1796212800",
    "x-inbound-signature": "v1=0cfb196027b6f6912d91eef8519b1887344d9002d0210fc6cd3d4cdc23795f14",
  });
});

test("an altered body changes the signature", async () => {
  const a = await sign(SECRET, "1796212800", `{"v":1}`);
  const b = await sign(SECRET, "1796212800", `{"v":2}`);
  assert.notEqual(a, b);
});

// ---- recipient and sender ------------------------------------------------------------------------------

test("recipient: valid address gives the token", () => {
  assert.equal(parseRecipient(TO, DOMAIN), "abcdefghjk");
  assert.equal(parseRecipient(` ${TO} `, DOMAIN), "abcdefghjk");
});

test("recipient: upper case is accepted and lower-cased", () => {
  assert.equal(parseRecipient("TRIPS+ABCDEFGHJK@IN.FLIGHTNUDGE.COM", DOMAIN), "abcdefghjk");
  assert.equal(parseRecipient(TO, "IN.FlightNudge.com"), "abcdefghjk");
});

test("recipient: wrong domain, parent domain or look-alike domain is unknown", () => {
  assert.equal(parseRecipient("trips+abcdefghjk@flightnudge.com", DOMAIN), null);
  assert.equal(parseRecipient("trips+abcdefghjk@out.flightnudge.com", DOMAIN), null);
  assert.equal(parseRecipient("trips+abcdefghjk@evil-in.flightnudge.com", DOMAIN), null);
  assert.equal(parseRecipient("trips+abcdefghjk@in.flightnudge.com.evil.com", DOMAIN), null);
});

test("recipient: no tag, other local part or empty tag is unknown", () => {
  assert.equal(parseRecipient(`trips@${DOMAIN}`, DOMAIN), null);
  assert.equal(parseRecipient(`hello@${DOMAIN}`, DOMAIN), null);
  assert.equal(parseRecipient(`trips+@${DOMAIN}`, DOMAIN), null);
  assert.equal(parseRecipient(`other+abcdefghjk@${DOMAIN}`, DOMAIN), null);
  assert.equal(parseRecipient(`xtrips+abcdefghjk@${DOMAIN}`, DOMAIN), null);
});

test("recipient: bad tokens are unknown", () => {
  for (const t of ["abcdefghj", "abcdefghjkm", "abcdefghi1", "abcdefgh0k", "abcdefghlk", "abcdefghok", "abcde-ghjk", "abcdefghj+"]) {
    assert.equal(parseRecipient(`trips+${t}@${DOMAIN}`, DOMAIN), null, t);
  }
  assert.equal(parseRecipient(undefined, DOMAIN), null);
  assert.equal(parseRecipient(TO, ""), null);
});

test("bounce senders", () => {
  assert.equal(isBounceSender(""), true);
  assert.equal(isBounceSender("<>"), true);
  assert.equal(isBounceSender(undefined), true);
  assert.equal(isBounceSender("MAILER-DAEMON@mx.example.com"), true);
  assert.equal(isBounceSender("postmaster@example.com"), true);
  assert.equal(isBounceSender("someone@example.com"), false);
  assert.equal(isBounceSender("postmaster-team@example.com"), false);
});

test("MAX_RAW_BYTES: only a positive integer overrides the default", () => {
  assert.equal(maxRawBytes("5242880"), 5242880);
  assert.equal(maxRawBytes("1000"), 1000);
  assert.equal(maxRawBytes(undefined), 5242880);
  assert.equal(maxRawBytes("0"), 5242880);
  assert.equal(maxRawBytes("5MB"), 5242880);
});

// ---- caps ----------------------------------------------------------------------------------------------

test("cap: cuts and reports, never splits a surrogate pair", () => {
  assert.deepEqual(cap("hello", 10), { value: "hello", cut: false });
  assert.deepEqual(cap("hello", 3), { value: "hel", cut: true });
  assert.deepEqual(cap("ab\u{1F600}", 3), { value: "ab", cut: true });
  assert.deepEqual(cap(undefined, 3), { value: "", cut: false });
});

test("text, html and subject are cut to their caps and flagged truncated", () => {
  const p = buildPayload({
    to: TO, token: "abcdefghjk", envelopeFrom: "a@example.com",
    email: { subject: "s".repeat(600), text: "t".repeat(LIMITS.textChars + 5), html: "<p>ok</p>", attachments: [] },
  });
  assert.equal(p.subject.length, 500);
  assert.equal(p.text.length, LIMITS.textChars);
  assert.equal(p.html, "<p>ok</p>");
  assert.equal(p.truncated, true);

  const q = buildPayload({ to: TO, token: "abcdefghjk", envelopeFrom: "a@example.com", email: { html: "h".repeat(LIMITS.htmlChars + 1) } });
  assert.equal(q.html.length, LIMITS.htmlChars);
  assert.equal(q.truncated, true);

  const r = buildPayload({ to: TO, token: "abcdefghjk", envelopeFrom: "a@example.com", email: { text: "short" } });
  assert.equal(r.truncated, false);
});

const pdf = (n, name = "ticket.pdf", mimeType = "application/pdf") => ({ filename: name, mimeType, content: new Uint8Array(n).fill(65).buffer });

test("attachments: only PDFs, at most 3, at most 2,000,000 bytes each; the rest counted", () => {
  const { kept, dropped } = selectAttachments([
    pdf(10, "a.pdf"),
    { filename: "logo.png", mimeType: "image/png", content: new Uint8Array(10).buffer },
    pdf(LIMITS.maxAttachmentBytes + 1, "huge.pdf"),
    pdf(10, "B.PDF", "application/octet-stream"),
    pdf(LIMITS.maxAttachmentBytes, "exact.pdf"),
    pdf(10, "fourth.pdf"),
    pdf(0, "empty.pdf"),
  ]);
  assert.deepEqual(kept.map((a) => a.filename), ["a.pdf", "B.PDF", "exact.pdf"]);
  assert.equal(dropped, 4);
  assert.ok(kept.every((a) => a.content_type === "application/pdf"));
  assert.equal(kept[0].content_base64, "QUFBQUFBQUFBQQ==");
});

test("isPdf by type (with parameters) or by name", () => {
  assert.equal(isPdf({ mimeType: "application/pdf; name=x" }), true);
  assert.equal(isPdf({ mimeType: "application/octet-stream", filename: "E-Ticket.Pdf" }), true);
  assert.equal(isPdf({ mimeType: "text/plain", filename: "notes.txt" }), false);
  assert.equal(isPdf(null), false);
});

test("base64 of large buffers matches Node's encoder", () => {
  const bytes = new Uint8Array(100_003);
  for (let i = 0; i < bytes.length; i++) bytes[i] = (i * 31) & 0xff;
  assert.equal(toBase64(bytes), Buffer.from(bytes).toString("base64"));
});

test("total size: attachments go first (largest first), then the HTML", () => {
  const base = buildPayload({
    to: TO, token: "abcdefghjk", envelopeFrom: "a@example.com",
    email: { text: "t", html: "h".repeat(300_000), attachments: [pdf(1_500_000, "big.pdf"), pdf(600_000, "small.pdf"), pdf(1_900_000, "biggest.pdf")] },
  });
  assert.equal(base.attachments.length, 3);

  const fitted = fitPayload(base, 3_200_000);
  assert.deepEqual(fitted.payload.attachments.map((a) => a.filename), ["big.pdf", "small.pdf"]);
  assert.equal(fitted.payload.attachments_dropped, 1);
  assert.equal(fitted.payload.html.length, 300_000);
  assert.ok(fitted.bytes <= 3_200_000);
  assert.equal(new TextEncoder().encode(fitted.body).length, fitted.bytes);

  const tight = fitPayload(base, 100_000);
  assert.equal(tight.payload.attachments.length, 0);
  assert.equal(tight.payload.html, "");
  assert.equal(tight.payload.truncated, true);
  assert.equal(tight.payload.attachments_dropped, 3);
  // the input is not mutated
  assert.equal(base.attachments.length, 3);
  assert.equal(base.html.length, 300_000);
});

test("default caps: three 2 MB PDFs never exceed 6,000,000 JSON bytes", () => {
  const base = buildPayload({
    to: TO, token: "abcdefghjk", envelopeFrom: "a@example.com",
    email: { text: "t".repeat(LIMITS.textChars), html: "h".repeat(LIMITS.htmlChars), attachments: [pdf(2_000_000, "1.pdf"), pdf(2_000_000, "2.pdf"), pdf(2_000_000, "3.pdf")] },
  });
  const fitted = fitPayload(base);
  // 3 × 2,666,668 base64 characters do not fit; two do (with 600,000 characters of text and HTML)
  assert.ok(fitted.bytes <= LIMITS.maxJsonBytes);
  assert.equal(fitted.payload.attachments.length, 2);
  assert.equal(fitted.payload.attachments_dropped, 1);
  assert.equal(fitted.payload.html.length, LIMITS.htmlChars);
});

// ---- payload shape -------------------------------------------------------------------------------------

test("payload has exactly the C.4 keys", () => {
  const p = buildPayload({
    to: "Trips+ABCDEFGHJK@in.flightnudge.com",
    token: "abcdefghjk",
    envelopeFrom: " someone@example.com ",
    email: {
      from: { name: "Asha Example", address: "someone@example.com" },
      subject: "Fwd: Your booking",
      messageId: "<msg-1@mail.example.com>",
      date: "2026-12-05T08:14:00.000Z",
      text: "Flight XY 123",
      html: "<p>Flight XY 123</p>",
      attachments: [pdf(3)],
    },
  });
  assert.deepEqual(Object.keys(p), ["v", "sender_auth", "sender_address", "to", "token", "envelope_from", "from", "subject", "message_id", "date", "text", "html", "truncated", "attachments", "attachments_dropped"]);
  assert.equal(p.v, 1);
  assert.equal(p.to, TO);
  assert.equal(p.envelope_from, "someone@example.com");
  assert.equal(p.from, "Asha Example <someone@example.com>");
  assert.equal(p.message_id, "<msg-1@mail.example.com>");
  assert.equal(p.date, "2026-12-05T08:14:00Z");
  assert.equal(p.truncated, false);
  assert.deepEqual(p.attachments, [{ filename: "ticket.pdf", content_type: "application/pdf", content_base64: "QUFB" }]);
  assert.equal(p.attachments_dropped, 0);
});

test("payload copes with a nearly empty message", () => {
  const p = buildPayload({ to: TO, token: "abcdefghjk", envelopeFrom: "a@example.com", email: {} });
  assert.equal(p.from, "");
  assert.equal(p.subject, "");
  assert.equal(p.message_id, null);
  assert.equal(p.date, null);
  assert.deepEqual(p.attachments, []);
});

test("address and date helpers", () => {
  assert.equal(formatAddress({ name: "", address: "a@example.com" }), "a@example.com");
  assert.equal(formatAddress({ name: "Team", group: [{ name: "Sam <x>", address: "s@example.com" }] }), "Sam x <s@example.com>");
  assert.equal(formatAddress(undefined), "");
  assert.equal(normaliseDate("Sat, 05 Dec 2026 08:14:00 +0000"), "2026-12-05T08:14:00Z");
  assert.equal(normaliseDate("not a date"), null);
});

test("token reference is 6 hex characters and not the token", async () => {
  const ref = await tokenRef("abcdefghjk");
  assert.match(ref, /^[0-9a-f]{6}$/);
  assert.equal(ref, (await tokenRef("abcdefghjk")));
  assert.notEqual(ref, await tokenRef("abcdefghjm"));
});

// ---- retry ---------------------------------------------------------------------------------------------

test("retry decision table", () => {
  assert.equal(retryDecision(200), "done");
  assert.equal(retryDecision(202), "done");
  assert.equal(retryDecision(400), "drop");
  assert.equal(retryDecision(401), "retry");
  assert.equal(retryDecision(404), "drop");
  assert.equal(retryDecision(413), "drop");
  assert.equal(retryDecision(408), "retry");
  assert.equal(retryDecision(429), "retry");
  assert.equal(retryDecision(500), "retry");
  assert.equal(retryDecision(503), "retry");
  assert.equal(retryDecision(null), "retry");
});

/** A fetch that answers the given statuses in turn (`null` = network error) and records the calls. */
function fakeFetch(statuses) {
  const calls = [];
  const fn = async (url, init) => {
    calls.push({ url, init });
    const s = statuses[Math.min(calls.length - 1, statuses.length - 1)];
    if (s === null) throw new TypeError("network down");
    return new Response("{}", { status: s });
  };
  return { fn, calls };
}

for (const [name, statuses, outcome, attempts, waits] of [
  ["2xx delivers at once", [200], "delivered", 1, []],
  ["400 drops at once", [400], "dropped", 1, []],
  ["401 retries rather than dropping rotation traffic", [401, 401, 401], "failed", 3, [1000, 4000]],
  ["429 then 200 delivers on the second attempt", [429, 200], "delivered", 2, [1000]],
  ["500 three times fails after 1 s and 4 s", [500, 500, 500], "failed", 3, [1000, 4000]],
  ["network error then 500 then 200 delivers", [null, 500, 200], "delivered", 3, [1000, 4000]],
  ["network error three times fails", [null, null, null], "failed", 3, [1000, 4000]],
]) {
  test(`deliver: ${name}`, async () => {
    const f = fakeFetch(statuses);
    const slept = [];
    const r = await deliver({ url: "https://example.supabase.co/functions/v1/inbound-email", secret: SECRET, body: "{}", fetch: f.fn, sleep: async (ms) => { slept.push(ms); }, now: () => 1796212800_000 });
    assert.equal(r.outcome, outcome);
    assert.equal(r.attempts, attempts);
    assert.equal(f.calls.length, attempts);
    assert.deepEqual(slept, waits);
    for (const c of f.calls) {
      assert.equal(c.init.method, "POST");
      assert.equal(c.init.body, "{}");
      assert.equal(c.init.headers["x-inbound-source"], "cloudflare");
      assert.equal(c.init.headers["x-inbound-signature"], await sign(SECRET, "1796212800", "{}"));
      assert.ok(c.init.signal instanceof AbortSignal);
    }
  });
}

// ---- the whole handler ---------------------------------------------------------------------------------

const ENV = {
  INBOUND_DOMAIN: DOMAIN,
  INBOUND_URL: "https://example.supabase.co/functions/v1/inbound-email",
  MAX_RAW_BYTES: "5242880",
  INBOUND_EMAIL_WORKER_SIGNING_SECRET: WORKER_SECRET,
};

function fakeMessage(over = {}) {
  const m = { from: "someone@example.com", to: TO, rawSize: 2048, raw: "RAW", rejected: null, setReject(reason) { this.rejected = reason; }, ...over };
  return m;
}

const parsed = {
  headers: [{ key: "authentication-results", value: "mx.cloudflare.net; dmarc=pass header.from=example.com" }, { key: "from", value: "Asha Example <someone@example.com>" }],
  from: { name: "Asha Example", address: "someone@example.com" },
  subject: "Fwd: Your booking ABC123",
  messageId: "<msg-1@mail.example.com>",
  date: "2026-12-05T08:14:00.000Z",
  text: "Booking ABC123, flight XY 123 on 12 Dec 2026",
  html: "",
  attachments: [],
};

async function run(message, env = ENV, statuses = [200]) {
  const f = fakeFetch(statuses);
  const logs = [];
  let parses = 0;
  const outcome = await handleEmail(message, env, {
    parse: async () => { parses++; return parsed; },
    fetch: f.fn,
    sleep: async () => {},
    log: (e) => logs.push(JSON.stringify(e)),
    now: () => 1796212800_000,
  });
  return { outcome, calls: f.calls, logs, parses };
}

test("handler: a valid email is signed and posted, nothing personal is logged", async () => {
  const m = fakeMessage();
  const r = await run(m);
  assert.equal(r.outcome, "delivered");
  assert.equal(m.rejected, null);
  assert.equal(r.calls.length, 1);
  const { url, init } = r.calls[0];
  assert.equal(url, ENV.INBOUND_URL);
  assert.equal(init.headers["x-inbound-signature"], await sign(WORKER_SECRET, "1796212800", init.body));
  const body = JSON.parse(init.body);
  assert.equal(body.token, "abcdefghjk");
  assert.equal(body.envelope_from, "someone@example.com");
  const logText = r.logs.join("\n");
  for (const secretish of ["abcdefghjk", "someone@example.com", "Asha", "ABC123", "booking", SECRET]) {
    assert.ok(!logText.toLowerCase().includes(secretish.toLowerCase()), `log leaks ${secretish}`);
  }
  assert.match(logText, /"token":"[0-9a-f]{6}"/);
});

test("handler: unknown address is rejected without parsing or posting", async () => {
  const m = fakeMessage({ to: `hello@${DOMAIN}` });
  const r = await run(m);
  assert.equal(r.outcome, "rejected_unknown");
  assert.equal(m.rejected, REJECT_UNKNOWN);
  assert.equal(r.calls.length, 0);
  assert.equal(r.parses, 0);
});

test("handler: too large is rejected with the friendly reason", async () => {
  const m = fakeMessage({ rawSize: 5242881 });
  const r = await run(m);
  assert.equal(m.rejected, REJECT_TOO_LARGE);
  assert.equal(r.calls.length, 0);
});

test("handler: bounces are dropped silently", async () => {
  for (const from of ["", "MAILER-DAEMON@mx.example.com", "postmaster@example.com"]) {
    const m = fakeMessage({ from });
    const r = await run(m);
    assert.equal(r.outcome, "dropped_bounce");
    assert.equal(m.rejected, null);
    assert.equal(r.calls.length, 0);
  }
});

test("handler: backend down throws a temporary SMTP failure after three attempts", async () => {
  const m = fakeMessage();
  const f = fakeFetch([503, 503, 503]);
  await assert.rejects(() => handleEmail(m, ENV, { parse: async () => parsed, fetch: f.fn, sleep: async () => {}, log: () => {} }), /temporarily unavailable/);
  assert.equal(m.rejected, null, "setReject is permanent and must not suppress SMTP redelivery");
  assert.equal(f.calls.length, 3);
});

test("handler: credential or sender-proof rollout mismatch defers rather than dropping mail", async () => {
  for (const status of [401, 403]) {
    const m = fakeMessage(); const f = fakeFetch([status, status, status]);
    await assert.rejects(() => handleEmail(m, ENV, { parse: async () => parsed, fetch: f.fn, sleep: async () => {}, log: () => {} }), /temporarily unavailable/);
    assert.equal(m.rejected, null); assert.equal(f.calls.length, 3);
  }
});

test("handler: placeholder URL or missing secret refuses mail instead of losing it", async () => {
  for (const env of [{ ...ENV, INBOUND_URL: "https://<project-ref>.supabase.co/functions/v1/inbound-email" }, { ...ENV, INBOUND_EMAIL_WORKER_SIGNING_SECRET: "" }, { ...ENV, INBOUND_URL: "http://example.com" }]) {
    const m = fakeMessage();
    await assert.rejects(() => run(m, env), /temporarily unavailable/);
    assert.equal(m.rejected, null);
  }
});

test("handler: an unparseable message is dropped without a call", async () => {
  const m = fakeMessage();
  const f = fakeFetch([200]);
  const out = await handleEmail(m, ENV, { parse: async () => { throw new Error("bad mime"); }, fetch: f.fn, log: () => {} });
  assert.equal(out, "dropped_unparseable");
  assert.equal(f.calls.length, 0);
});
