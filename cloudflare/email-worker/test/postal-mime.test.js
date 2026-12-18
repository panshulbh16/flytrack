// End-to-end through the real parser (installed by `npm ci`; no network): a synthetic forwarded booking
// email with a PDF and an image becomes the C.4 body the inbound-email function expects.
import { test } from "node:test";
import assert from "node:assert/strict";
import PostalMime from "postal-mime";
import { handleEmail, sign } from "../src/lib.js";

const PDF_BYTES = Buffer.from("%PDF-1.4\n% synthetic test file\n%%EOF\n");

const RAW = [
  "Authentication-Results: mx.cloudflare.net; dmarc=pass header.from=example.com",
  "From: Sam Sample <sam.sample@example.com>",
  "To: trips+abcdefghjk@in.flightnudge.com",
  "Subject: Fwd: Your booking is confirmed",
  "Message-ID: <synthetic-1@mail.example.com>",
  "Date: Sat, 05 Dec 2026 08:14:00 +0000",
  "MIME-Version: 1.0",
  'Content-Type: multipart/mixed; boundary="XYZ"',
  "",
  "--XYZ",
  "Content-Type: text/plain; charset=utf-8",
  "",
  "---------- Forwarded message ---------",
  "Booking reference: QX7RTP",
  "Flight XY 123, 12 Dec 2026, LHR to JFK",
  "--XYZ",
  'Content-Type: application/pdf; name="e-ticket.pdf"',
  'Content-Disposition: attachment; filename="e-ticket.pdf"',
  "Content-Transfer-Encoding: base64",
  "",
  PDF_BYTES.toString("base64"),
  "--XYZ",
  'Content-Type: image/png; name="logo.png"',
  'Content-Disposition: attachment; filename="logo.png"',
  "Content-Transfer-Encoding: base64",
  "",
  Buffer.from("not really a png").toString("base64"),
  "--XYZ--",
  "",
].join("\r\n");

test("a raw MIME message becomes the signed C.4 body", async () => {
  const calls = [];
  let rejected = null;
  const message = {
    from: "sam.sample@example.com",
    to: "trips+abcdefghjk@in.flightnudge.com",
    rawSize: RAW.length,
    raw: new Blob([RAW]).stream(),
    setReject(reason) { rejected = reason; },
  };
  const out = await handleEmail(message, {
    INBOUND_DOMAIN: "in.flightnudge.com",
    INBOUND_URL: "https://example.supabase.co/functions/v1/inbound-email",
    MAX_RAW_BYTES: "5242880",
    INBOUND_EMAIL_WORKER_SIGNING_SECRET: "ab".repeat(32),
  }, {
    parse: (raw) => PostalMime.parse(raw, { attachmentEncoding: "arraybuffer" }),
    fetch: async (url, init) => { calls.push({ url, init }); return new Response("{}", { status: 200 }); },
    log: () => {},
    now: () => 1796212800_000,
  });
  assert.equal(out, "delivered");
  assert.equal(rejected, null);
  assert.equal(calls.length, 1);
  const { init } = calls[0];
  assert.equal(init.headers["x-inbound-signature"], await sign("ab".repeat(32), "1796212800", init.body));
  const body = JSON.parse(init.body);
  assert.equal(body.from, "Sam Sample <sam.sample@example.com>");
  assert.equal(body.subject, "Fwd: Your booking is confirmed");
  assert.equal(body.message_id, "<synthetic-1@mail.example.com>");
  assert.equal(body.date, "2026-12-05T08:14:00Z");
  assert.match(body.text, /Flight XY 123, 12 Dec 2026, LHR to JFK/);
  assert.equal(body.attachments.length, 1);
  assert.equal(body.attachments[0].filename, "e-ticket.pdf");
  assert.equal(Buffer.from(body.attachments[0].content_base64, "base64").toString(), PDF_BYTES.toString());
  assert.equal(body.attachments_dropped, 1);
  assert.deepEqual(body.sender_auth, { v: 1, authserv_id: "mx.cloudflare.net", from_domain: "example.com", dmarc: "pass" });
});

test("raw MIME order wins over merged Headers and later forged receiving-MX fields", async () => {
  const pass = "Authentication-Results: mx.cloudflare.net; dmarc=pass header.from=example.com";
  const raw = RAW.replace(pass, "Authentication-Results: mx.cloudflare.net; dmarc=fail header.from=example.com\r\n" + pass);
  const parsed = await PostalMime.parse(raw);
  assert.deepEqual(parsed.headers.filter((h) => h.key === "authentication-results").map((h) => h.value), [
    "mx.cloudflare.net; dmarc=fail header.from=example.com", "mx.cloudflare.net; dmarc=pass header.from=example.com",
  ]);
  let posts = 0; const rejected = [];
  const outcome = await handleEmail({ from: "sam.sample@example.com", to: "trips+abcdefghjk@in.flightnudge.com", rawSize: raw.length,
    headers: new Headers({ "authentication-results": "mx.cloudflare.net; dmarc=pass header.from=example.com" }),
    raw: new Blob([raw]).stream(), setReject: (reason) => rejected.push(reason) }, {
    INBOUND_DOMAIN: "in.flightnudge.com", INBOUND_URL: "https://local.test/inbound-email", INBOUND_EMAIL_WORKER_SIGNING_SECRET: "ab".repeat(32),
  }, { parse: (input) => PostalMime.parse(input), fetch: async () => { posts++; return new Response("{}"); }, log: () => {} });
  assert.equal(outcome, "rejected_sender"); assert.equal(posts, 0); assert.equal(rejected.length, 1);
});

test("duplicate raw From fields cannot be hidden by postal-mime choosing its first address", async () => {
  const raw = RAW.replace("To: trips+", "From: Spoof <spoof@attacker.example>\r\nTo: trips+");
  let posts = 0;
  const outcome = await handleEmail({ from: "sam.sample@example.com", to: "trips+abcdefghjk@in.flightnudge.com", rawSize: raw.length,
    raw: new Blob([raw]).stream(), setReject: () => {} }, {
    INBOUND_DOMAIN: "in.flightnudge.com", INBOUND_URL: "https://local.test/inbound-email", INBOUND_EMAIL_WORKER_SIGNING_SECRET: "ab".repeat(32),
  }, { parse: (input) => PostalMime.parse(input), fetch: async () => { posts++; return new Response("{}"); }, log: () => {} });
  assert.equal(outcome, "rejected_sender"); assert.equal(posts, 0);
});

test("real MIME quoted surname/comma and at-sign display names retain canonical sender identity", async () => {
  for (const display of ['"Sample, Sam"', '"Sam @ Example"']) {
    const raw = RAW.replace("From: Sam Sample <sam.sample@example.com>", `From: ${display} <sam.sample@example.com>`);
    let payload;
    const result = await handleEmail({ from: "sam.sample@example.com", to: "trips+abcdefghjk@in.flightnudge.com", rawSize: raw.length,
      raw: new Blob([raw]).stream(), setReject: () => { throw new Error("must not reject an authenticated sender"); } }, {
      INBOUND_DOMAIN: "in.flightnudge.com", INBOUND_URL: "https://local.test/inbound-email", INBOUND_EMAIL_WORKER_SIGNING_SECRET: "ab".repeat(32),
    }, { parse: (input) => PostalMime.parse(input), fetch: async (_url, init) => { payload = JSON.parse(init.body); return new Response("{}"); }, log: () => {} });
    assert.equal(result, "delivered");
    assert.equal(payload.sender_address, "sam.sample@example.com");
    const { validSenderAttestation } = await import("../../../supabase/functions/_shared/sender-auth.js");
    assert.equal(validSenderAttestation(payload, payload.from), true);
  }
});
