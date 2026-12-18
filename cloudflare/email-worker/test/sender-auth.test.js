import { test } from "node:test";
import assert from "node:assert/strict";
import { attestCloudflareSender, parseAuthenticationResults, senderDomain, validSenderAttestation } from "../../../supabase/functions/_shared/sender-auth.js";
import { handleEmail, REJECT_SENDER } from "../src/lib.js";

const PASS = "mx.cloudflare.net; spf=pass smtp.mailfrom=google.com; dkim=pass header.d=google.com; dmarc=pass header.from=google.com";
const FROM = "Gmail Team <forwarding-noreply@google.com>";
function email(auth = [PASS], from = FROM) {
  return { from: { name: "Gmail Team", address: "forwarding-noreply@google.com" }, headers: [
    ...auth.map((value) => ({ key: "authentication-results", value })), { key: "from", value: from },
  ], subject: "Forwarding confirmation", text: "code 123456" };
}

test("receiving-MX proof authenticates aligned DMARC, including valid comments/quoting/folding", () => {
  for (const header of [PASS, "mx.cloudflare.net; spf=pass; dkim=pass; dmarc=pass", 'mx.cloudflare.net (receiver) 1; dkim/1=pass (signature (one)) header.d="google.com";\r\n\t dmarc=pass reason="aligned; not a separate result" header.from="google.com"']) {
    const result = attestCloudflareSender(email([header]));
    assert.equal(result.status, "verified");
    assert.equal(validSenderAttestation({ sender_auth: result.proof, sender_address: "forwarding-noreply@google.com" }, FROM), true);
  }
});

test("only the first individual raw result field is trusted; later forged passes never win", () => {
  for (const first of ["attacker.example; dmarc=pass header.from=google.com", "mx.cloudflare.net; dmarc=fail header.from=google.com", "mx.cloudflare.net; broken", ""]) {
    assert.notEqual(attestCloudflareSender(email([first, PASS])).status, "verified");
  }
  assert.equal(attestCloudflareSender(email([PASS, "attacker.example; dmarc=fail"])).status, "verified");
});

test("DKIM/SPF pass without aligned DMARC does not authenticate a forged From", () => {
  for (const header of [
    "mx.cloudflare.net; dkim=pass header.d=attacker.example; spf=pass smtp.mailfrom=attacker.example; dmarc=fail header.from=google.com",
    "mx.cloudflare.net; dkim=pass header.d=google.com", "mx.cloudflare.net; dmarc=pass header.from=google.com.attacker.example",
    "mx.cloudflare.net; dmarc=pass header.from=attacker.example",     "mx.cloudflare.net; dmarc=pass header.from=google.com; dmarc=fail header.from=google.com",
  ]) assert.notEqual(attestCloudflareSender(email([header])).status, "verified");
});

test("malformed/ambiguous RFC8601 fields fail closed", () => {
  for (const header of [
    PASS + ', dmarc=pass header.from=google.com', 'mx.cloudflare.net; dmarc="pass" header.from=google.com',
    "mx.cloudflare.net; dmarc=pass header.from=google.com header.from=attacker.example",
    'mx.cloudflare.net; dmarc=pass reason="unfinished header.from=google.com',
    "mx.cloudflare.net (unfinished; dmarc=pass header.from=google.com", PASS + "\nInjected: yes",
    "mx.cloudflare.net; none; dmarc=pass header.from=google.com", "mx.cloudflare.net; dmarc/2=pass header.from=google.com",
    "mx.cloudflare.net; d mar c=pass header.from=google.com", 'mx.cloudflare.net ";" dmarc=pass header.from=google.com',
    'mx.cloudflare.net; dmarc "=" pass header.from=google.com', 'mx.cloudflare.net; dmarc=pass header.from "=" google.com',
  ]) assert.equal(parseAuthenticationResults(header), null, header);
  assert.equal(senderDomain("x@Koogle.com"), null, "Unicode case folding must not create an ASCII authenticated domain");
});

test("missing, duplicate and multiple-mailbox From headers cannot acquire proof", () => {
  const missing = email(); missing.headers = missing.headers.filter((h) => h.key !== "from");
  assert.equal(attestCloudflareSender(missing).status, "failed");
  const duplicate = email(); duplicate.headers.push({ key: "from", value: FROM });
  assert.equal(attestCloudflareSender(duplicate).status, "failed");
  const alias = email(); alias.headers.push({ key: "from ", value: "evil@attacker.example" });
  assert.equal(attestCloudflareSender(alias).status, "failed");
  const obsoleteResult = email(); obsoleteResult.headers.unshift({ key: "authentication-results ", value: PASS });
  assert.equal(attestCloudflareSender(obsoleteResult).status, "unavailable");
  for (const from of [FROM + ", evil@attacker.example", "evil@attacker.example, " + FROM, "x@google.com\r\nFrom: x@google.com"]) {
    assert.equal(attestCloudflareSender(email([PASS], from)).status, "failed");
  }
  const mismatch = email(); mismatch.from.address = "x@attacker.example";
  assert.equal(attestCloudflareSender(mismatch).status, "failed");
});

test("proof schema is explicit, versioned and bound to the actual sender domain", () => {
  const proof = attestCloudflareSender(email()).proof;
  for (const sender_auth of [true, null, {}, { ...proof, v: "1" }, { ...proof, dmarc: "fail" }, { ...proof, from_domain: "attacker.example" }, { ...proof, authserv_id: "attacker.example" }]) {
    assert.equal(validSenderAttestation({ sender_auth, sender_address: "forwarding-noreply@google.com" }, FROM), false);
  }
});

test("worker rejects failed authentication and defers unavailable results without posting", async () => {
  for (const [value, permanent] of [["mx.cloudflare.net; dmarc=fail header.from=google.com", true], ["attacker.example; dmarc=pass header.from=google.com", false]]) {
    let posts = 0; const rejected = [];
    const message = { from: "forwarding-noreply@google.com", to: "trips+abcdefghjk@in.flightnudge.com", raw: "raw", rawSize: 30, setReject: (reason) => rejected.push(reason) };
    const action = () => handleEmail(message, { INBOUND_DOMAIN: "in.flightnudge.com", INBOUND_URL: "https://local.test/inbound-email", INBOUND_EMAIL_WORKER_SIGNING_SECRET: "ab".repeat(32) }, {
      parse: async () => email([value]), fetch: async () => { posts++; return new Response("{}"); }, log: () => {},
    });
    if (permanent) { assert.equal(await action(), "rejected_sender"); assert.deepEqual(rejected, [REJECT_SENDER]); }
    else { await assert.rejects(action, /temporarily unavailable/); assert.deepEqual(rejected, []); }
    assert.equal(posts, 0);
  }
});
