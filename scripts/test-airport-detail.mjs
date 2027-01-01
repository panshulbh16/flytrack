// Run with node --test scripts/test-airport-detail.mjs. No network or browser needed.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { runInNewContext } from "node:vm";

const source = name => readFileSync(new URL("../web/airports/" + name, import.meta.url), "utf8");

test("airport statistics lead to a private, flight-specific iPhone link", () => {
  const html = source("airport.html");
  const section = html.match(/<section class="iphone-flight"[^>]* hidden>[\s\S]*?<\/section>/)?.[0];
  assert.ok(section && html.indexOf(section) > html.indexOf('id="meta"'));
  assert.match(section, /your own flight’s status on iPhone/);
  assert.match(section, /href="https:\/\/apps\.apple\.com\/app\/id6845863471"/);
  assert.match(section, /referrerpolicy="no-referrer"/);
  assert.doesNotMatch(section, /onclick|ping=|Android|Google Play/i);
  assert.match(html, /Not an official airport source/);
});

test("late or incomplete airport data cannot reveal the offer", async () => {
  const element = () => ({ hidden: true, dataset: {}, append() {}, setAttribute() {} });
  const nodes = new Map();
  const offer = element();
  const location = { hash: "#LHR" };
  const events = {};
  const document = {
    createElement: element,
    querySelector: selector => selector === ".iphone-flight" ? offer : null,
    getElementById(id) {
      if (id === "metros") return null;
      if (!nodes.has(id)) nodes.set(id, element());
      return nodes.get(id);
    },
  };
  let respond;
  const status = (iata, today) => ({ ok: true, json: async () => ({ airport: { iata, today } }) });
  runInNewContext(source("airports.js").replace(/^export /gm, ""), {
    document, location, setInterval() {},
    addEventListener(name, handler) { events[name] = handler; },
    FLIGHTNUDGE_SHARE_CONFIG: { SUPABASE_URL: "https://fixture.invalid" },
    fetch(url) {
      if (url.startsWith("../share/")) return Promise.reject(new Error("no map"));
      return new Promise(resolve => { respond = resolve; });
    },
  });
  const first = respond;
  location.hash = "#!";
  await events.hashchange();
  first(status("LHR", { departures: 40 }));
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(nodes.get("airport").hidden, true);
  assert.equal(offer.hidden, true);

  location.hash = "#SIN";
  for (const [result, visible] of [
    [status("SIN", { departures: 3, delayed_pct: null }), true],
    [status("SIN", null), false],
    [status("LHR", { departures: 40 }), false],
    [{ status: 404 }, false],
    [{ status: 503 }, false],
  ]) {
    const load = events.hashchange();
    assert.equal(nodes.get("airport").hidden, true);
    respond(result);
    await load;
    assert.equal(!nodes.get("airport").hidden && !offer.hidden, visible);
  }
});
