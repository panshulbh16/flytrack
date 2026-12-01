// Terminal maps from OpenStreetMap (docs/P4_CONTRACTS.md section 4 + 4a): the Overpass query, the
// Overpass JSON -> GeoJSON conversion, Douglas-Peucker simplification, quantization and the size cap.
//
// ONE implementation, two runtimes:
//   * the `terminal-map` Edge Function (Deno) builds maps on demand for any airport;
//   * `scripts/build-terminal-maps.mjs` (Node 22.18+, which strips TypeScript types natively) imports
//     this file for the bundled DEL/BOM/... maps and the GitHub Actions prebuild (terminal_maps_upsert.sql).
// So this file must stay runtime-neutral: no Deno.*, no Buffer, no imports, and only TypeScript syntax
// that type stripping can erase (no enums, namespaces or parameter properties).
//
// Data © OpenStreetMap contributors, ODbL 1.0.

export const ATTRIBUTION = "© OpenStreetMap contributors (ODbL)";
export const LICENSE = "ODbL-1.0";
export const MAX_BYTES = 400 * 1024;
export const OVERPASS_URLS: readonly string[] = Object.freeze([
  "https://overpass-api.de/api/interpreter",
  "https://overpass.kumi.systems/api/interpreter",
  "https://overpass.private.coffee/api/interpreter",
]);
export const DEFAULT_OVERPASS_URL = OVERPASS_URLS[0];
// overpass-api.de answers 406 to clients that do not identify themselves properly, so the User-Agent names the
// app and a contact URL (Overpass usage policy).
export const USER_AGENT = "Airbourne/1.0 (+https://airbourne.voylark.com; flight tracker)";

export type Position = [number, number]; // [lon, lat]

export type Geometry =
  | { type: "Point"; coordinates: Position }
  | { type: "LineString"; coordinates: Position[] }
  | { type: "Polygon"; coordinates: Position[][] }
  | { type: "MultiPolygon"; coordinates: Position[][][] };

export interface FeatureProps {
  kind: string;
  ref: string | null;
  name: string | null;
  level?: string;
}

export interface Feature {
  type: "Feature";
  id: string;
  properties: FeatureProps;
  geometry: Geometry;
}

export interface TerminalMapCollection {
  type: "FeatureCollection";
  airport: string;
  icao: string;
  attribution: string;
  license: string;
  generated_at: string;
  features: Feature[];
}

type Tags = Record<string, string | undefined>;

interface OverpassGeomPoint {
  lat?: number;
  lon?: number;
}

export interface OverpassElement {
  type: string;
  id: number;
  lat?: number;
  lon?: number;
  tags?: Tags;
  geometry?: (OverpassGeomPoint | null)[];
  members?: { type: string; ref?: number; role?: string; geometry?: (OverpassGeomPoint | null)[] }[];
}

export interface OverpassResponse {
  osm3s?: { timestamp_osm_base?: string };
  elements?: OverpassElement[];
  remark?: string;
}

const AEROWAY_KINDS = ["terminal", "gate", "apron", "parking_position", "taxiway", "runway", "jet_bridge"];

/** Kinds drawn as areas when the way is closed. */
const AREA_KINDS = new Set(["terminal", "apron", "baggage_claim"]);
/** Kinds that only make sense as areas: a node or unclosed way with these tags is dropped (it cannot be drawn). */
const AREA_ONLY_KINDS = new Set(["terminal", "apron"]);
/** Every kind a file may contain (the apps' parsers know exactly these). */
export const KINDS: readonly string[] = Object.freeze([
  ...AEROWAY_KINDS,
  "baggage_claim",
  "toilets",
  "food",
  "atm",
  "lounge",
  "prayer_room",
  "pharmacy",
  "charging",
  "shop",
]);
/** Kinds the apps show as points (POIs and gates); areas collapse to a representative point. */
const POINT_KINDS = new Set([
  "gate",
  "parking_position",
  "toilets",
  "food",
  "atm",
  "lounge",
  "prayer_room",
  "pharmacy",
  "charging",
  "shop",
]);
/** The kinds counted as POIs in `feature_counts.pois`. */
export const POI_KINDS: readonly string[] = Object.freeze([
  "toilets",
  "food",
  "atm",
  "lounge",
  "prayer_room",
  "pharmacy",
  "charging",
  "shop",
  "baggage_claim",
]);

/** Simplification tolerance (degrees; 1e-5 deg is about 1.1 m) per kind at size step 0. */
const BASE_TOLERANCE: Record<string, number> = {
  terminal: 0.000004,
  baggage_claim: 0.000004,
  apron: 0.00001,
  taxiway: 0.00001,
  runway: 0.00001,
  jet_bridge: 0.000004,
};

/** Kinds dropped, in order, if the file is still over the cap after max simplification. */
const DROP_ORDER = ["parking_position", "jet_bridge", "shop", "taxiway"];

/** UTF-8 byte length (Buffer.byteLength without Node). */
export function byteLength(s: string): number {
  return new TextEncoder().encode(s).length;
}

// ---------------------------------------------------------------------------
// Overpass query

/**
 * Overpass QL for one airport, identified by its ICAO code. `timeoutS` is the server-side query
 * timeout: 180 for the build script, 30 for the Edge Function (Overpass etiquette: ask for what you need; a
 * smaller [timeout:] also gets the query a slot sooner on a busy instance).
 *
 * `lite: true` is the fallback when the full query times out: only the aerodrome, terminal outlines, gates and
 * baggage claim. It skips aprons, taxiways, runways and the expensive second pass over every amenity/shop
 * inside the terminals, so it is far cheaper; the result is still a usable map (terminals + gates).
 */
export function buildQuery(
  icao: string,
  { timeoutS = 180, lite = false }: { timeoutS?: number; lite?: boolean } = {},
): string {
  // Letters and digits only (some ICAO location indicators contain digits), so nothing can break out of the QL string.
  if (!/^[A-Z0-9]{4}$/.test(icao)) throw new Error(`bad ICAO code: ${icao}`);
  if (!Number.isInteger(timeoutS) || timeoutS < 10 || timeoutS > 900) throw new Error(`bad timeout: ${timeoutS}`);
  const head = `[out:json][timeout:${timeoutS}];
(
  way["aeroway"="aerodrome"]["icao"="${icao}"];
  relation["aeroway"="aerodrome"]["icao"="${icao}"];
)->.ap;
.ap out tags;
.ap map_to_area->.a;
`;
  if (lite) {
    return head + `(
  nwr(area.a)["aeroway"~"^(${LITE_AEROWAYS.join("|")})$"];
  nwr(area.a)["building"="terminal"];
  nwr(area.a)["amenity"="baggage_claim"];
);
out geom;`;
  }
  const aeroways = AEROWAY_KINDS.join("|");
  return head + `(
  nwr(area.a)["aeroway"~"^(${aeroways}|baggage_claim)$"];
  nwr(area.a)["building"="terminal"];
)->.aw;
(
  way.aw["aeroway"="terminal"];
  relation.aw["aeroway"="terminal"];
  way.aw["building"="terminal"];
  relation.aw["building"="terminal"];
)->.terms;
.terms map_to_area->.ta;
(
  nwr(area.ta)["amenity"];
  nwr(area.ta)["shop"];
)->.pois;
(.aw; .pois;);
out geom;`;
}

/** The aeroway values the lite query asks for. */
export const LITE_AEROWAYS: readonly string[] = Object.freeze(["terminal", "gate", "baggage_claim"]);

// ---------------------------------------------------------------------------
// Tag -> {kind, ref, name, level}

const FOOD = new Set(["restaurant", "cafe", "fast_food", "food_court", "bar", "pub", "ice_cream", "biergarten"]);
const MONEY = new Set(["atm", "bank", "bureau_de_change"]);
const CHARGING = new Set(["charging_station", "device_charging_station", "mobile_charging"]);

/** Maps OSM tags to our feature kind, or null to drop the element. */
export function classify(tags: Tags = {}): string | null {
  const aeroway = tags.aeroway;
  if (aeroway && AEROWAY_KINDS.includes(aeroway)) return aeroway;
  if (aeroway === "baggage_claim" || tags.amenity === "baggage_claim") return "baggage_claim";
  if (tags.building === "terminal") return "terminal";
  const amenity = tags.amenity;
  if (amenity) {
    if (amenity === "toilets") return "toilets";
    if (FOOD.has(amenity)) return "food";
    if (MONEY.has(amenity)) return "atm";
    if (amenity === "lounge" || tags.lounge || /\blounge\b/i.test(tags.name ?? "")) return "lounge";
    if (amenity === "place_of_worship" || amenity === "prayer_room") return "prayer_room";
    if (amenity === "pharmacy" || tags.healthcare === "pharmacy") return "pharmacy";
    if (CHARGING.has(amenity)) return "charging";
  }
  if (tags.shop) {
    if (tags.shop === "chemist") return "pharmacy";
    return "shop";
  }
  return null;
}

/** The kept properties. `ref` and `name` are always present (null when unknown); `level` only when tagged. */
export function properties(kind: string, tags: Tags = {}): FeatureProps {
  const name = clean(tags["name:en"]) ?? clean(tags.name);
  let ref = clean(tags.ref);
  if (!ref && kind === "gate" && name) {
    const m = /^gate\s+([A-Z0-9][A-Z0-9-]*)$/i.exec(name);
    if (m) ref = m[1].toUpperCase();
  }
  const props: FeatureProps = { kind, ref: ref ?? null, name: name ?? null };
  const level = clean(tags.level) ?? clean(tags["level:ref"]);
  if (level) props.level = level;
  return props;
}

function clean(v: unknown): string | undefined {
  if (typeof v !== "string") return undefined;
  const s = v.trim().replace(/\s+/g, " ");
  return s ? s.slice(0, 80) : undefined;
}

// ---------------------------------------------------------------------------
// Geometry helpers. Points are [lon, lat].

export function quantize(n: number): number {
  return Math.round(n * 1e6) / 1e6;
}

function perpDist(p: Position, a: Position, b: Position): number {
  const dx = b[0] - a[0];
  const dy = b[1] - a[1];
  if (dx === 0 && dy === 0) return Math.hypot(p[0] - a[0], p[1] - a[1]);
  const t = Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / (dx * dx + dy * dy)));
  return Math.hypot(p[0] - (a[0] + t * dx), p[1] - (a[1] + t * dy));
}

/** Douglas-Peucker on an open polyline (iterative; keeps both ends). */
export function simplifyLine(points: Position[], tolerance: number): Position[] {
  if (points.length <= 2 || tolerance <= 0) return points.slice();
  const keep = new Uint8Array(points.length);
  keep[0] = 1;
  keep[points.length - 1] = 1;
  const stack: [number, number][] = [[0, points.length - 1]];
  while (stack.length) {
    const [s, e] = stack.pop()!;
    let maxD = 0;
    let idx = -1;
    for (let i = s + 1; i < e; i++) {
      const d = perpDist(points[i], points[s], points[e]);
      if (d > maxD) {
        maxD = d;
        idx = i;
      }
    }
    if (idx !== -1 && maxD > tolerance) {
      keep[idx] = 1;
      stack.push([s, idx], [idx, e]);
    }
  }
  return points.filter((_, i) => keep[i]);
}

/** Simplifies a closed ring; returns null when it collapses below a valid ring (4 positions). */
export function simplifyRing(ring: Position[], tolerance: number): Position[] | null {
  if (ring.length < 4) return null;
  // Split at the vertex farthest from the start so both halves keep their shape.
  const open = ring.slice(0, -1);
  let far = 0;
  let farD = -1;
  for (let i = 1; i < open.length; i++) {
    const d = Math.hypot(open[i][0] - open[0][0], open[i][1] - open[0][1]);
    if (d > farD) {
      farD = d;
      far = i;
    }
  }
  const a = simplifyLine(open.slice(0, far + 1), tolerance);
  const b = simplifyLine([...open.slice(far), open[0]], tolerance);
  const out = [...a, ...b.slice(1)];
  return out.length >= 4 ? out : null;
}

function quantizeCoords(points: Position[]): Position[] {
  const out: Position[] = [];
  for (const p of points) {
    const q: Position = [quantize(p[0]), quantize(p[1])];
    const last = out[out.length - 1];
    if (!last || last[0] !== q[0] || last[1] !== q[1]) out.push(q);
  }
  return out;
}

function ringArea(ring: Position[]): number {
  let a = 0;
  for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    a += (ring[j][0] - ring[i][0]) * (ring[j][1] + ring[i][1]);
  }
  return a / 2; // > 0 for counter-clockwise in lon/lat with this formula
}

/** RFC 7946: exterior rings counter-clockwise, holes clockwise. */
function orient(ring: Position[], ccw: boolean): Position[] {
  const isCcw = ringArea(ring) > 0;
  return isCcw === ccw ? ring : ring.slice().reverse();
}

function pointInRing(pt: Position, ring: Position[]): boolean {
  let inside = false;
  for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    const [xi, yi] = ring[i];
    const [xj, yj] = ring[j];
    if (yi > pt[1] !== yj > pt[1] && pt[0] < ((xj - xi) * (pt[1] - yi)) / (yj - yi) + xi) inside = !inside;
  }
  return inside;
}

/** Representative point of a ring/line: area centroid, falling back to the vertex mean. */
export function centroid(points: Position[]): Position {
  const pts = points.length > 1 && samePos(points[0], points[points.length - 1]) ? points.slice(0, -1) : points;
  let a = 0;
  let cx = 0;
  let cy = 0;
  for (let i = 0, j = pts.length - 1; i < pts.length; j = i++) {
    const f = pts[j][0] * pts[i][1] - pts[i][0] * pts[j][1];
    a += f;
    cx += (pts[j][0] + pts[i][0]) * f;
    cy += (pts[j][1] + pts[i][1]) * f;
  }
  if (Math.abs(a) > 1e-14) return [cx / (3 * a), cy / (3 * a)];
  const n = pts.length || 1;
  return [pts.reduce((s, p) => s + p[0], 0) / n, pts.reduce((s, p) => s + p[1], 0) / n];
}

function samePos(a: Position, b: Position): boolean {
  return a[0] === b[0] && a[1] === b[1];
}

function wayCoords(geometry: (OverpassGeomPoint | null)[] | undefined): Position[] {
  const out: Position[] = [];
  for (const g of geometry ?? []) {
    if (g && typeof g.lat === "number" && typeof g.lon === "number") out.push([g.lon, g.lat]);
  }
  return out;
}

/** Joins way segments end-to-end into closed rings (multipolygon assembly). Unclosable chains are dropped. */
export function assembleRings(segments: Position[][]): Position[][] {
  const pool = segments.filter((s) => s.length >= 2).map((s) => s.slice());
  const rings: Position[][] = [];
  while (pool.length) {
    let ring = pool.shift()!;
    let progress = true;
    while (!samePos(ring[0], ring[ring.length - 1]) && progress) {
      progress = false;
      for (let i = 0; i < pool.length; i++) {
        const s = pool[i];
        const end = ring[ring.length - 1];
        if (samePos(s[0], end)) ring = ring.concat(s.slice(1));
        else if (samePos(s[s.length - 1], end)) ring = ring.concat(s.slice().reverse().slice(1));
        else if (samePos(s[s.length - 1], ring[0])) ring = s.concat(ring.slice(1));
        else if (samePos(s[0], ring[0])) ring = s.slice().reverse().concat(ring.slice(1));
        else continue;
        pool.splice(i, 1);
        progress = true;
        break;
      }
    }
    if (ring.length >= 4 && samePos(ring[0], ring[ring.length - 1])) rings.push(ring);
  }
  return rings;
}

// ---------------------------------------------------------------------------
// Overpass JSON -> raw features (unsimplified)

function isClosed(c: Position[]): boolean {
  return c.length >= 4 && samePos(c[0], c[c.length - 1]);
}

const DRAW_ORDER = [
  "apron",
  "runway",
  "taxiway",
  "terminal",
  "baggage_claim",
  "jet_bridge",
  "parking_position",
  "gate",
];

/** Converts Overpass `out geom` elements to unsimplified GeoJSON features (deduplicated, deterministic order). */
export function elementsToFeatures(elements: OverpassElement[] | undefined | null): Feature[] {
  const features: Feature[] = [];
  const seen = new Set<string>();
  for (const el of elements ?? []) {
    const id = `${el.type}/${el.id}`;
    if (seen.has(id)) continue;
    seen.add(id);
    const kind = classify(el.tags);
    if (!kind) continue;
    const props = properties(kind, el.tags);
    let geometry: Geometry | null = null;
    if (el.type === "node") {
      if (typeof el.lat === "number" && typeof el.lon === "number") {
        geometry = { type: "Point", coordinates: [el.lon, el.lat] };
      }
    } else if (el.type === "way") {
      const c = wayCoords(el.geometry);
      if (c.length < 2) continue;
      if (POINT_KINDS.has(kind)) geometry = { type: "Point", coordinates: centroid(c) };
      else if (isClosed(c) && (AREA_KINDS.has(kind) || el.tags?.area === "yes")) {
        geometry = { type: "Polygon", coordinates: [c] };
      } else geometry = { type: "LineString", coordinates: c };
    } else if (el.type === "relation") {
      const members = (el.members ?? []).filter((m) => m.type === "way");
      // type=building relations: the `outline` member is the footprint; `part` members are building parts.
      const isOuter = el.tags?.type === "building"
        ? (m: { role?: string }) => m.role === "outline"
        : (m: { role?: string }) => m.role !== "inner";
      const outers = assembleRings(members.filter(isOuter).map((m) => wayCoords(m.geometry)));
      const inners = assembleRings(members.filter((m) => m.role === "inner").map((m) => wayCoords(m.geometry)));
      if (!outers.length) continue;
      if (POINT_KINDS.has(kind)) {
        geometry = { type: "Point", coordinates: centroid(outers[0]) };
      } else {
        const polys: Position[][][] = outers.map((o) => [o]);
        for (const inner of inners) {
          const host = polys.find((p) => pointInRing(inner[0], p[0]));
          if (host) host.push(inner);
        }
        geometry = polys.length === 1
          ? { type: "Polygon", coordinates: polys[0] }
          : { type: "MultiPolygon", coordinates: polys };
      }
    }
    if (geometry && AREA_ONLY_KINDS.has(kind) && !/Polygon$/.test(geometry.type)) geometry = null;
    if (geometry) features.push({ type: "Feature", id, properties: props, geometry });
  }
  const order = (k: string) => {
    const i = DRAW_ORDER.indexOf(k);
    return i === -1 ? 99 : i;
  };
  features.sort((a, b) =>
    order(a.properties.kind) - order(b.properties.kind) || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0)
  );
  return features;
}

// ---------------------------------------------------------------------------
// Simplify + quantize + cap

function simplifyGeometry(geometry: Geometry, tol: number): Geometry | null {
  switch (geometry.type) {
    case "Point":
      return { type: "Point", coordinates: [quantize(geometry.coordinates[0]), quantize(geometry.coordinates[1])] };
    case "LineString": {
      const c = quantizeCoords(simplifyLine(geometry.coordinates, tol));
      return c.length >= 2 ? { type: "LineString", coordinates: c } : null;
    }
    case "Polygon": {
      const rings = simplifyPolygon(geometry.coordinates, tol);
      return rings ? { type: "Polygon", coordinates: rings } : null;
    }
    case "MultiPolygon": {
      const polys = geometry.coordinates.map((p) => simplifyPolygon(p, tol)).filter((p): p is Position[][] => !!p);
      if (!polys.length) return null;
      return polys.length === 1
        ? { type: "Polygon", coordinates: polys[0] }
        : { type: "MultiPolygon", coordinates: polys };
    }
    default:
      return null;
  }
}

function simplifyPolygon(rings: Position[][], tol: number): Position[][] | null {
  const out: Position[][] = [];
  rings.forEach((ring, i) => {
    let r = simplifyRing(ring, tol) ?? (i === 0 ? ring : null); // never lose an outer ring to simplification
    if (!r) return;
    r = quantizeCoords(r);
    if (!samePos(r[0], r[r.length - 1])) r.push(r[0]);
    if (r.length < 4) return;
    out.push(orient(r, i === 0));
  });
  return out.length && out[0] ? out : null;
}

function collection(iata: string, icao: string, features: Feature[], generatedAt: string): TerminalMapCollection {
  return {
    type: "FeatureCollection",
    airport: iata,
    icao,
    attribution: ATTRIBUTION,
    license: LICENSE,
    generated_at: generatedAt,
    features,
  };
}

export interface FinalizeResult {
  fc: TerminalMapCollection;
  json: string;
  bytes: number;
  step: number;
  dropped: string[];
}

/**
 * Simplifies the features and returns the smallest-effort FeatureCollection under `maxBytes`.
 * Tolerance doubles per step; after that, low-priority kinds are dropped in DROP_ORDER.
 */
export function finalize(
  iata: string,
  icao: string,
  rawFeatures: Feature[],
  { maxBytes = MAX_BYTES, generatedAt = new Date().toISOString() }: { maxBytes?: number; generatedAt?: string } = {},
): FinalizeResult {
  const build = (step: number, dropped: Set<string>) => {
    const factor = 2 ** step;
    const feats: Feature[] = [];
    for (const f of rawFeatures) {
      if (dropped.has(f.properties.kind)) continue;
      const tol = (BASE_TOLERANCE[f.properties.kind] ?? 0.000004) * factor;
      const g = simplifyGeometry(f.geometry, tol);
      if (g) feats.push({ type: "Feature", id: f.id, properties: f.properties, geometry: g });
    }
    const fc = collection(iata, icao, feats, generatedAt);
    const json = JSON.stringify(fc);
    return { fc, json, bytes: byteLength(json) };
  };
  const dropped = new Set<string>();
  let step = 0;
  let out = build(step, dropped);
  while (out.bytes > maxBytes && step < 4) out = build(++step, dropped);
  for (const kind of DROP_ORDER) {
    if (out.bytes <= maxBytes) break;
    dropped.add(kind);
    out = build(step, dropped);
  }
  return { ...out, step, dropped: [...dropped] };
}

/** Feature counts by kind, for the build report and verification. */
export function countKinds(fc: { features?: { properties?: { kind?: string } }[] }): Record<string, number> {
  const counts: Record<string, number> = {};
  for (const f of fc.features ?? []) {
    const k = String(f.properties?.kind);
    counts[k] = (counts[k] ?? 0) + 1;
  }
  return counts;
}

/** The summary stored with each server-side map: `{terminals, gates, pois}`. */
export function featureCounts(fc: { features?: { properties?: { kind?: string } }[] }): {
  terminals: number;
  gates: number;
  pois: number;
} {
  const c = countKinds(fc);
  return {
    terminals: c.terminal ?? 0,
    gates: c.gate ?? 0,
    pois: POI_KINDS.reduce((s, k) => s + (c[k] ?? 0), 0),
  };
}

// deno-lint-ignore no-explicit-any
type Loose = any;

/** Validation used by the build and by tests: returns a list of problems (empty when OK). */
export function validate(fc: Loose, { maxBytes = MAX_BYTES }: { maxBytes?: number } = {}): string[] {
  const problems: string[] = [];
  if (fc?.type !== "FeatureCollection" || !Array.isArray(fc.features)) return ["not a FeatureCollection"];
  if (fc.attribution !== ATTRIBUTION) problems.push("missing attribution");
  const bytes = byteLength(JSON.stringify(fc));
  if (bytes > maxBytes) problems.push(`too large: ${bytes} bytes`);
  const counts = countKinds(fc);
  if (!counts.terminal) problems.push("no terminal polygons");
  if (!counts.gate) problems.push("no gates");
  for (const f of fc.features as Loose[]) {
    const p = f.properties ?? {};
    if (typeof p.kind !== "string" || !("ref" in p) || !("name" in p)) problems.push(`bad properties on ${f.id}`);
    const keys = Object.keys(p).filter((k) => !["kind", "ref", "name", "level"].includes(k));
    if (keys.length) problems.push(`extra properties on ${f.id}: ${keys.join(",")}`);
    if (typeof p.kind === "string" && !KINDS.includes(p.kind)) problems.push(`unknown kind on ${f.id}: ${p.kind}`);
    if (!validGeometry(f.geometry)) problems.push(`bad geometry on ${f.id}`);
    if (AREA_ONLY_KINDS.has(p.kind) && !/Polygon$/.test(f.geometry?.type ?? "")) {
      problems.push(`${p.kind} ${f.id} is not a polygon`);
    }
  }
  return problems;
}

function validPosition(p: Loose): boolean {
  return Array.isArray(p) && p.length === 2 && Number.isFinite(p[0]) && Number.isFinite(p[1]) &&
    Math.abs(p[0]) <= 180 && Math.abs(p[1]) <= 90;
}

function validRing(r: Loose): boolean {
  return Array.isArray(r) && r.length >= 4 && r.every(validPosition) && samePos(r[0], r[r.length - 1]);
}

function validGeometry(g: Loose): boolean {
  const c = g?.coordinates;
  switch (g?.type) {
    case "Point":
      return validPosition(c);
    case "LineString":
      return Array.isArray(c) && c.length >= 2 && c.every(validPosition);
    case "Polygon":
      return Array.isArray(c) && c.length >= 1 && c.every(validRing);
    case "MultiPolygon":
      return Array.isArray(c) && c.length >= 1 &&
        c.every((p: Loose) => Array.isArray(p) && p.length >= 1 && p.every(validRing));
    default:
      return false;
  }
}

/** True when the Overpass response contains the aerodrome itself (from `.ap out tags`). */
export function hasAerodrome(elements: OverpassElement[] | undefined | null): boolean {
  return (elements ?? []).some((el) => el?.tags?.aeroway === "aerodrome");
}

// ---------------------------------------------------------------------------
// Overpass response -> stored map (used by the Edge Function)

export type BuildOutcome =
  | {
    status: "ok";
    fc: TerminalMapCollection;
    json: string;
    bytes: number;
    counts: { terminals: number; gates: number; pois: number };
    osmTimestamp: string | null;
    warnings: string[];
  }
  | {
    status: "empty";
    reason: "no_aerodrome" | "no_terminals";
    counts: { terminals: number; gates: number; pois: number };
    osmTimestamp: string | null;
  };

/**
 * Turns one Overpass response into what the server stores. A map needs at least one terminal polygon to be
 * worth drawing; without one the airport is cached as `empty` (OSM has no terminal data yet). Missing gates
 * are only a warning: a terminal outline with its POIs is still useful.
 */
export function buildFromOverpass(iata: string, icao: string, raw: OverpassResponse, now: Date): BuildOutcome {
  const osmTimestamp = typeof raw?.osm3s?.timestamp_osm_base === "string" ? raw.osm3s.timestamp_osm_base : null;
  const zero = { terminals: 0, gates: 0, pois: 0 };
  if (!hasAerodrome(raw?.elements)) return { status: "empty", reason: "no_aerodrome", counts: zero, osmTimestamp };
  const result = finalize(iata, icao, elementsToFeatures(raw.elements), {
    generatedAt: osmTimestamp ?? now.toISOString(),
  });
  const counts = featureCounts(result.fc);
  if (!counts.terminals) return { status: "empty", reason: "no_terminals", counts, osmTimestamp };
  const problems = validate(result.fc).filter((p) => p !== "no gates");
  if (problems.length) throw new Error(`invalid map: ${problems.slice(0, 3).join("; ")}`);
  return {
    status: "ok",
    fc: result.fc,
    json: result.json,
    bytes: result.bytes,
    counts,
    osmTimestamp,
    warnings: counts.gates ? [] : ["no gates"],
  };
}

// ---------------------------------------------------------------------------
// Network: one POST to one Overpass instance. Retry policy is the caller's (the build script retries with
// backoff across the instances; the Edge Function walks the instances, switching to the lite query after a
// timeout, within its time budget).

export class OverpassError extends Error {
  /** Worth trying again (network error, 429, 5xx, Overpass runtime error in a 200). */
  retryable: boolean;
  status: number | null;
  /** Short reason for logs: "ECONNRESET", "HTTP 504", "runtime error: ...". */
  detail: string;
  constructor(message: string, retryable: boolean, status: number | null, detail: string, cause?: unknown) {
    super(message, cause === undefined ? undefined : { cause });
    this.name = "OverpassError";
    this.retryable = retryable;
    this.status = status;
    this.detail = detail;
  }

  /**
   * The query ran out of time (client abort, gateway 504, or Overpass's own "timed out" / "out of memory"
   * remark). Worth retrying with the lite query rather than the same heavy one.
   */
  get timedOut(): boolean {
    return this.status === 504 || /^(TimeoutError|AbortError)$/.test(this.detail) ||
      /timed out|out of memory/i.test(this.detail);
  }
}

export type FetchLike = (url: string, init: {
  method: string;
  headers: Record<string, string>;
  body: string;
  signal?: AbortSignal;
}) => Promise<{ ok: boolean; status: number; json(): Promise<unknown> }>;

/**
 * POSTs the query (form-encoded, as Overpass documents) and returns the parsed JSON.
 * Overpass reports timeouts and memory exhaustion as HTTP 200 with a `remark` and partial data: that is an error.
 */
export async function postOverpass(url: string, query: string, {
  fetchImpl,
  timeoutMs = 60_000,
  userAgent = USER_AGENT,
}: { fetchImpl: FetchLike; timeoutMs?: number; userAgent?: string }): Promise<OverpassResponse> {
  let res;
  try {
    res = await fetchImpl(url, {
      method: "POST",
      headers: {
        "content-type": "application/x-www-form-urlencoded",
        "accept": "application/json",
        "user-agent": userAgent,
      },
      body: "data=" + encodeURIComponent(query),
      signal: AbortSignal.timeout(timeoutMs),
    });
  } catch (e) {
    const code = (e as { cause?: { code?: string } })?.cause?.code ?? (e as Error)?.name ?? String(e);
    throw new OverpassError(`Overpass network error: ${code}`, true, null, code, e);
  }
  if (!res.ok) {
    // 403/406 are one instance refusing this client (policy), not a bad query: let the next instance try.
    const retryable = res.status === 429 || res.status >= 500 || res.status === 403 || res.status === 406;
    throw new OverpassError(`Overpass HTTP ${res.status}`, retryable, res.status, `HTTP ${res.status}`);
  }
  let body: OverpassResponse;
  try {
    body = await res.json() as OverpassResponse;
  } catch (e) {
    throw new OverpassError("Overpass returned invalid JSON", true, res.status, "invalid JSON", e);
  }
  if (typeof body?.remark === "string" && /runtime error|timed out|out of memory/i.test(body.remark)) {
    const remark = body.remark.trim().slice(0, 120);
    throw new OverpassError(`Overpass ${remark}`, true, res.status, remark);
  }
  return body;
}

/** Strong ETag of a stored map: the first 32 hex chars of the SHA-256 of its JSON (Web Crypto: Deno and Node). */
export async function etagOf(json: string): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(json)));
  return Array.from(digest.slice(0, 16), (b) => b.toString(16).padStart(2, "0")).join("");
}
