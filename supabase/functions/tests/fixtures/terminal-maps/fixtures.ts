// The recorded-shape Overpass response shared with scripts/build-terminal-maps.test.mjs (same JSON file).
import type { OverpassElement, OverpassResponse } from "../../../_shared/terminal-maps.ts";
import raw from "./overpass-cok-small.json" with { type: "json" };

export const FIXTURE: OverpassResponse = raw as OverpassResponse;
/** `.ap out tags` output: the aerodrome itself (the shared fixture leaves it out). */
export const AERODROME: OverpassElement = { type: "way", id: 1, tags: { aeroway: "aerodrome", icao: "VOCI" } };
export const WITH_AERODROME: OverpassResponse = { ...FIXTURE, elements: [AERODROME, ...FIXTURE.elements!] };
