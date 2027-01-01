import { checkShareBackend } from "./check-share-backend.mjs";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

const page = (name) => readFileSync(new URL(`../staging/share-v2/share/${name}`, import.meta.url), "utf8");
const serverTime = Date.parse("2026-12-28T11:28:00.000Z");
const iso = (ms) => new Date(serverTime + ms).toISOString();

function openShare(hash = "#" + "A".repeat(43)) {
  const elements = new Map();
  for (const [, id] of page("index.html").matchAll(/id="([^"]+)"/g)) {
    elements.set(id, Object.assign(new EventTarget(), {
      dataset: {}, setAttribute(key, value) { this[key] = value; }, append() {},
    }));
  }
  const defaultTitle = "Live flight · FlightNudge";
  const document = Object.assign(new EventTarget(), {
    getElementById: (id) => elements.get(id),
    createElement: () => ({}),
    visibilityState: "visible",
    title: defaultTitle,
  });
  const window = new EventTarget();
  const location = { hash };
  const pending = [];
  let now = 0;
  const timers = new Map();
  const context = {
    document, location, AbortSignal, performance: { now: () => now },
    addEventListener: window.addEventListener.bind(window),
    FLIGHTNUDGE_SHARE_CONFIG: { SUPABASE_URL: "https://qa.invalid" },
    setTimeout(fn, delay) {
      const handle = Symbol();
      timers.set(handle, { fn, at: now + delay });
      return handle;
    },
    setInterval() {},
    clearTimeout(handle) { timers.delete(handle); },
    fetch(url, init) {
      if (url.startsWith("vendor/")) return Promise.reject(new Error("Map unavailable"));
      assert.equal(init.credentials, "omit");
      assert.equal(init.redirect, "error");
      assert.equal(init.referrerPolicy, "no-referrer");
      assert.equal(init.cache, "no-store");
      return new Promise((resolve) => pending.push(resolve));
    },
  };
  vm.runInNewContext(page("share.js").replace(/^export /gm, ""), context);
  function advance(ms) {
    now += ms;
    for (const [handle, timer] of [...timers]) {
      if (timers.has(handle) && timer.at <= now) {
        timers.delete(handle);
        timer.fn();
      }
    }
  }
  async function respond(index, status, number = "101", metadata = {}) {
    pending[index](Response.json({
      expires_at: iso(86_400_000), server_time: iso(now), ...metadata,
      flight: {
        carrier: "QA", number, status: "scheduled",
        dep: { iata: "BLR", city: "Bengaluru", tz: "Asia/Kolkata" },
        arr: { iata: "DEL", city: "Delhi", tz: "Asia/Kolkata" },
      },
    }, { status }));
    await new Promise((resolve) => setImmediate(resolve));
  }
  function assertHidden() {
    assert.equal(elements.get("flight").hidden, true);
    assert.equal(document.title, defaultTitle);
    for (const id of ["title", "arr-code", "dep-city", "route", "meta"]) assert.equal(elements.get(id).textContent, "");
    assert.equal(elements.get("globe").width, 0);
    assert.equal(elements.get("globe")["aria-label"], "Map of the flight route");
  }
  return { pending, respond, advance, assertHidden, document, window, elements, location };
}

test("a late response for the previous link cannot replace the current flight", async () => {
  const { respond, document, window, location, elements, assertHidden } = openShare();
  await respond(0, 200);
  assert.equal(elements.get("flight").hidden, false);
  assert.equal(elements.get("arr-code").textContent, "DEL");
  document.dispatchEvent(new Event("visibilitychange"));
  location.hash = "#" + "B".repeat(43);
  window.dispatchEvent(new Event("hashchange"));
  assertHidden();
  await respond(2, 200, "202");
  await respond(1, 200, "101");
  assert.equal(elements.get("title").textContent, "QA 202");
  document.dispatchEvent(new Event("visibilitychange"));
  await respond(3, 404);
  assertHidden();
});

test("server deadline clears the DOM and canvas even with a refresh in flight", async () => {
  const { respond, advance, elements, assertHidden } = openShare();
  advance(1000); // transport took one second
  await respond(0, 200, "101", { server_time: iso(0), expires_at: iso(62_000) });
  advance(60_999);
  assert.equal(elements.get("flight").hidden, false);
  advance(1);
  assertHidden();
  await respond(1, 200, "101", { expires_at: iso(87_000) });
  assertHidden();
});

test("invalid or old server responses cannot authorize a shared flight", async () => {
  for (const metadata of [
    { expires_at: undefined, server_time: undefined }, { server_time: null }, { expires_at: "bad" },
    { expires_at: iso(0) }, { expires_at: iso(-1) }, { expires_at: iso(86_400_001) },
  ]) {
    const { respond, assertHidden } = openShare();
    await respond(0, 200, "101", metadata);
    assertHidden();
  }
  for (const hash of ["", "#short", "#%20" + "A".repeat(43), "#%E0%A4%A"]) {
    assert.equal(openShare(hash).pending.length, 0);
  }
});

test("offline, hidden and failed refreshes discard private details until a new valid response", async () => {
  const { respond, assertHidden, document, window, elements } = openShare();
  await respond(0, 200);
  window.dispatchEvent(new Event("offline"));
  assertHidden();
  window.dispatchEvent(new Event("online"));
  await respond(1, 200);
  assert.equal(elements.get("flight").hidden, false);
  document.visibilityState = "hidden";
  document.dispatchEvent(new Event("visibilitychange"));
  assertHidden();
  document.visibilityState = "visible";
  document.dispatchEvent(new Event("visibilitychange"));
  assertHidden();
  await respond(2, 200);
  assert.equal(elements.get("flight").hidden, false);
  document.dispatchEvent(new Event("visibilitychange"));
  await respond(3, 503);
  assertHidden();
  assert.equal(elements.get("retry").hidden, false);
});


test("publish requires the expiry-aware handler and never sends a flight token", async () => {
  const config = 'SUPABASE_URL: "https://example.supabase.co"';
  await assert.rejects(checkShareBackend(config, async () => new Response(null, { status: 204 })), /held/);
  await checkShareBackend(config, async (url, options) => {
    assert.equal(url, "https://example.supabase.co/functions/v1/shared-flight");
    assert.equal(options.method, "OPTIONS");
    assert.equal(options.redirect, "error");
    return new Response(null, { status: 204, headers: { "x-flight-share-contract": "expiry-v2" } });
  });
});
