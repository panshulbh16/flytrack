// End-to-end through the real parser (installed by `npm ci`; no network): a synthetic forwarded booking
// email with a PDF and an image becomes the C.4 body the inbound-email function expects.
import { test } from "node:test";
import assert from "node:assert/strict";
import PostalMime from "postal-mime";
import { handleEmail, sign } from "../src/lib.js";

const PDF_BYTES = Buffer.from("%PDF-1.4\n% synthetic test file\n%%EOF\n");

const RAW = [
  "From: Sam Sample <sam.sample@example.com>",
  "To: trips+abcdefghjk@in.airbourne.voylark.com",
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
    to: "trips+abcdefghjk@in.airbourne.voylark.com",
    rawSize: RAW.length,
    raw: new Blob([RAW]).stream(),
    setReject(reason) { rejected = reason; },
  };
  const out = await handleEmail(message, {
    INBOUND_DOMAIN: "in.airbourne.voylark.com",
    INBOUND_URL: "https://example.supabase.co/functions/v1/inbound-email",
    MAX_RAW_BYTES: "5242880",
    INBOUND_EMAIL_SECRET: "test-secret-do-not-use",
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
  assert.equal(init.headers["x-inbound-signature"], await sign("test-secret-do-not-use", "1796212800", init.body));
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
});
