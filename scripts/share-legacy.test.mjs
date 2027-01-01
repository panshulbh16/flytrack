import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

const page = (name) => readFileSync(new URL(`../web/share/${name}`, import.meta.url), "utf8");

for (const contract of ["legacy", "expiry-v2"]) test(`shipping page supports ${contract} and rejects stale responses`, async () => {
  const elements = new Map();
  for (const [, id] of page("index.html").matchAll(/id="([^"]+)"/g)) {
    elements.set(id, Object.assign(new EventTarget(), { dataset: {}, setAttribute() {}, append() {} }));
  }
  const defaultTitle = "Live flight · FlightNudge";
  const document = Object.assign(new EventTarget(), {
    getElementById: (id) => elements.get(id),
    createElement: () => ({}),
    visibilityState: "visible",
    title: defaultTitle,
  });
  const window = new EventTarget();
  const location = { hash: "#" + "A".repeat(43) };
  const pending = [];
  const context = {
    document, location,
    addEventListener: window.addEventListener.bind(window),
    FLIGHTNUDGE_SHARE_CONFIG: { SUPABASE_URL: "https://qa.invalid" },
    setTimeout() {}, setInterval() {}, clearTimeout() {},
    fetch(url) {
      if (url.startsWith("vendor/")) return Promise.reject(new Error("Map unavailable"));
      return new Promise((resolve) => pending.push(resolve));
    },
  };
  // Execute the page's normal startup with controlled network responses and timers.
  vm.runInNewContext(page("share.js").replace(/^export /gm, ""), context);
  async function respond(index, status, number) {
    const metadata = contract === "legacy" ? {} : {
      server_time: new Date().toISOString(), expires_at: new Date(Date.now() + 3600000).toISOString(),
    };
    pending[index](Response.json({ ...metadata, flight: {
      carrier: "QA", number, status: "scheduled",
      dep: { iata: "BLR", city: "Bengaluru", tz: "Asia/Kolkata" },
      arr: { iata: "DEL", city: "Delhi", tz: "Asia/Kolkata" },
    } }, { status }));
    await new Promise((resolve) => setImmediate(resolve));
  }

  await respond(0, 200, "101");
  assert.equal(elements.get("flight").hidden, false);
  assert.equal(elements.get("arr-code").textContent, "DEL");
  document.dispatchEvent(new Event("visibilitychange"));
  location.hash = "#" + "B".repeat(43);
  window.dispatchEvent(new Event("hashchange"));
  await respond(2, 200, "202");
  await respond(1, 200, "101");
  assert.equal(elements.get("title").textContent, "QA 202");

  document.dispatchEvent(new Event("visibilitychange"));
  await respond(3, 404);
  assert.equal(elements.get("flight").hidden, true);
  assert.equal(document.title, defaultTitle);
});
