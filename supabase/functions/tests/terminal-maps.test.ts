// deno-lint-ignore-file require-await -- fakes implement async interfaces
// _shared/terminal-maps.ts: the conversion shared with scripts/build-terminal-maps.mjs. The fixture is the same
// file the Node tests use, so both runtimes check the same output.
import { assert, assertEquals, assertRejects, assertThrows } from "@std/assert";
import {
  ATTRIBUTION,
  buildFromOverpass,
  buildQuery,
  byteLength,
  countKinds,
  elementsToFeatures,
  featureCounts,
  type FetchLike,
  finalize,
  type OverpassElement,
  OverpassError,
  postOverpass,
  simplifyLine,
  USER_AGENT,
  validate,
} from "../_shared/terminal-maps.ts";
import { AERODROME, FIXTURE, WITH_AERODROME } from "./fixtures/terminal-maps/fixtures.ts";

const NOW = new Date("2026-12-01T06:00:00Z");

Deno.test("terminal-maps: shared fixture converts exactly like the build script", () => {
  const feats = elementsToFeatures(FIXTURE.elements);
  assertEquals(feats.length, 10);
  const { fc, step, dropped } = finalize("COK", "VOCI", feats, { generatedAt: "t" });
  assertEquals(step, 0);
  assertEquals(dropped, []);
  assertEquals(validate(fc), []);
  assertEquals(countKinds(fc), {
    apron: 1,
    runway: 1,
    taxiway: 1,
    terminal: 2,
    gate: 2,
    toilets: 1,
    food: 1,
    lounge: 1,
  });
  assertEquals(featureCounts(fc), { terminals: 2, gates: 2, pois: 3 });
  assertEquals(fc.attribution, ATTRIBUTION);
  assertEquals(fc.features.find((f) => f.id === "way/40")!.geometry.coordinates.length, 2);
});

Deno.test("terminal-maps: Douglas-Peucker and byteLength", () => {
  assertEquals(simplifyLine([[0, 0], [1, 0.00001], [2, 0], [3, 1]], 0.001), [[0, 0], [2, 0], [3, 1]]);
  assertEquals(byteLength("©"), 2);
});

Deno.test("terminal-maps: the size cap holds (simplify harder, then drop kinds)", () => {
  const wiggly: { lon: number; lat: number }[] = [];
  for (let i = 0; i <= 1500; i++) wiggly.push({ lon: 76 + i * 0.00001, lat: 10 + (i % 2) * 0.00002 });
  const elements: OverpassElement[] = [
    ...FIXTURE.elements!,
    ...Array.from(
      { length: 10 },
      (_, k) => ({ type: "way", id: 900 + k, tags: { aeroway: "taxiway" }, geometry: wiggly }),
    ),
  ];
  const capped = finalize("COK", "VOCI", elementsToFeatures(elements), { maxBytes: 100_000, generatedAt: "t" });
  assert(capped.bytes <= 100_000, `got ${capped.bytes}`);
  assert(capped.step > 0);
  assertEquals(capped.bytes, byteLength(capped.json));
  const tiny = finalize("COK", "VOCI", elementsToFeatures(elements), { maxBytes: 3_000, generatedAt: "t" });
  assert(tiny.dropped.includes("taxiway"));
  assert(tiny.bytes <= 3_000, `got ${tiny.bytes}`);
});

Deno.test("terminal-maps: edge query asks Overpass for 60 s", () => {
  const q = buildQuery("VIDP", { timeoutS: 60 });
  assert(q.startsWith("[out:json][timeout:60];"));
  assert(buildQuery("VIDP").startsWith("[out:json][timeout:180];"));
  assertThrows(() => buildQuery('VIDP"];'), Error, "bad ICAO");
  assertThrows(() => buildQuery("vidp"), Error, "bad ICAO");
  // ICAO location indicators may contain digits; the handler accepts them, so the query builder must too
  assert(buildQuery("K1G4", { timeoutS: 60 }).includes('["icao"="K1G4"]'));
  assertThrows(() => buildQuery("VIDP", { timeoutS: 5 }), Error, "bad timeout");
});

Deno.test("terminal-maps: buildFromOverpass → ok / empty", () => {
  const ok = buildFromOverpass("COK", "VOCI", WITH_AERODROME, NOW);
  assertEquals(ok.status, "ok");
  if (ok.status === "ok") {
    assertEquals(ok.counts, { terminals: 2, gates: 2, pois: 3 });
    assertEquals(ok.osmTimestamp, "2026-11-27T00:00:00Z");
    assertEquals(ok.fc.generated_at, "2026-11-27T00:00:00Z");
    assertEquals(ok.warnings, []);
  }
  // the aerodrome is missing from OSM
  const none = buildFromOverpass("COK", "VOCI", FIXTURE, NOW);
  assertEquals(none.status === "empty" && none.reason, "no_aerodrome");
  // aerodrome mapped, but no terminal building
  const bare = buildFromOverpass("IXX", "VEXX", {
    elements: [AERODROME, {
      type: "way",
      id: 42,
      tags: { aeroway: "runway" },
      geometry: [{ lat: 1, lon: 1 }, { lat: 1, lon: 2 }],
    }],
  }, NOW);
  assertEquals(bare.status === "empty" && bare.reason, "no_terminals");
  // terminals but no gates: still a useful map
  const noGates = buildFromOverpass("COK", "VOCI", {
    elements: WITH_AERODROME.elements!.filter((e) => e.tags?.aeroway !== "gate"),
  }, NOW);
  assertEquals(noGates.status, "ok");
  if (noGates.status === "ok") {
    assertEquals(noGates.warnings, ["no gates"]);
    assertEquals(noGates.fc.generated_at, NOW.toISOString());
  }
});

function jsonResponse(body: unknown, status = 200) {
  return { ok: status >= 200 && status < 300, status, json: async () => body };
}

Deno.test("terminal-maps: postOverpass sends form data with the Airbourne User-Agent", async () => {
  let seen: Parameters<FetchLike>[1] | null = null;
  let seenUrl = "";
  const fetchImpl: FetchLike = async (url, init) => {
    seenUrl = url;
    seen = init;
    return jsonResponse(FIXTURE);
  };
  const r = await postOverpass("https://overpass.example/api/interpreter", "[out:json];", { fetchImpl });
  assertEquals(r.elements!.length, FIXTURE.elements!.length);
  assertEquals(seenUrl, "https://overpass.example/api/interpreter");
  assertEquals(seen!.method, "POST");
  assertEquals(seen!.headers["user-agent"], USER_AGENT);
  assertEquals(USER_AGENT, "Airbourne/1.0 (+https://airbourne.voylark.com; flight tracker)");
  assertEquals(seen!.headers["content-type"], "application/x-www-form-urlencoded");
  assertEquals(seen!.body, "data=" + encodeURIComponent("[out:json];"));
  assert(seen!.signal instanceof AbortSignal);
});

Deno.test("terminal-maps: postOverpass classifies failures", async () => {
  const cases: [FetchLike, boolean, string][] = [
    [async () => jsonResponse({}, 429), true, "HTTP 429"],
    [async () => jsonResponse({}, 504), true, "HTTP 504"],
    [async () => jsonResponse({}, 400), false, "HTTP 400"],
    [async () => jsonResponse({}, 406), true, "HTTP 406"],
    [async () => jsonResponse({}, 403), true, "HTTP 403"],
    [
      async () => {
        throw Object.assign(new TypeError("fetch failed"), { cause: { code: "ECONNRESET" } });
      },
      true,
      "ECONNRESET",
    ],
    [
      async () => jsonResponse({ elements: [], remark: 'runtime error: Query timed out in "query" at line 9' }),
      true,
      "runtime error",
    ],
    [async () => ({ ok: true, status: 200, json: () => Promise.reject(new SyntaxError("bad")) }), true, "invalid JSON"],
  ];
  for (const [fetchImpl, retryable, detail] of cases) {
    const e = await assertRejects(() => postOverpass("https://x", "q", { fetchImpl }), OverpassError);
    assertEquals(e.retryable, retryable, detail);
    assert(e.detail.includes(detail), `${e.detail} ~ ${detail}`);
  }
});
