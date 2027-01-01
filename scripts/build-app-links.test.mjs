import assert from "node:assert/strict";
import test from "node:test";
import { associations } from "./build-app-links.mjs";

test("signed app identifiers, with both supported share paths and key rotation", () => {
  const a = "ab".repeat(32), b = Array(32).fill("0E").join(":");
  const files = associations({ DEVELOPMENT_TEAM: "TEST123456", ANDROID_PLAY_SHA256: [a, b, a].join(",") });
  const details = files["apple-app-site-association"].applinks.details[0];
  assert.deepEqual(details.appIDs, ["TEST123456.com.flightnudge.ios"]);
  assert.deepEqual(details.components.map(c => c["/"]), ["/f/", "/share/"]);
  assert.equal(files["assetlinks.json"][0].target.package_name, "com.flightnudge.app");
  assert.deepEqual(files["assetlinks.json"][0].target.sha256_cert_fingerprints, [Array(32).fill("AB").join(":"), b]);
});

test("absent identities preserve web fallback and invalid fingerprints fail", () => {
  assert.deepEqual(associations({}), {});
  assert.throws(() => associations({ ANDROID_PLAY_SHA256: "ab".repeat(20) }));
  assert.throws(() => associations({ DEVELOPMENT_TEAM: "TEAMID" }));
});
