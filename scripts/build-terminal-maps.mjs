#!/usr/bin/env node
// Build-time generator for the bundled terminal maps (P4 contract section 4). The Overpass query, conversion,
// simplification and size cap live in supabase/functions/_shared/terminal-maps.ts (shared with the
// on-demand `terminal-map` Edge Function); this file keeps the airport list, retries and the CLI.
//
// For each airport it asks Overpass for the OpenStreetMap features inside the
// airport's `aeroway=aerodrome` area, converts them to GeoJSON, simplifies
// (Douglas-Peucker), quantizes coordinates to 6 decimals, keeps only the
// properties {kind, ref, name, level?} and caps the file size (~400 KB).
//
// Usage:
//   node scripts/build-terminal-maps.mjs                 # all airports
//   node scripts/build-terminal-maps.mjs DEL BOM         # a subset
//   node scripts/build-terminal-maps.mjs --from-dir DIR  # convert saved Overpass JSON (DIR/{IATA}.json), no network
//   node scripts/build-terminal-maps.mjs --save-raw DIR  # also keep the raw Overpass responses
//   node scripts/build-terminal-maps.mjs --no-copy       # do not copy into the app asset folders
// Env: OVERPASS_URL (default https://overpass-api.de/api/interpreter).
// Behind an HTTPS proxy on Node 22 set NODE_USE_ENV_PROXY=1 (and NODE_EXTRA_CA_CERTS if needed).
//
// No dependencies beyond Node built-ins. Data © OpenStreetMap contributors, ODbL 1.0.

import { mkdir, readFile, writeFile, copyFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
// The conversion logic is shared with the on-demand `terminal-map` Edge Function (Node 22.18+ strips the
// TypeScript types natively; on older Node 22 run with --experimental-strip-types).
import {
  ATTRIBUTION, MAX_BYTES, DEFAULT_OVERPASS_URL, KINDS, USER_AGENT, OverpassError, postOverpass, buildQuery, classify,
  properties, quantize, simplifyLine, simplifyRing, centroid, assembleRings, elementsToFeatures, finalize, countKinds,
  featureCounts, validate, hasAerodrome,
} from "../supabase/functions/_shared/terminal-maps.ts";

export const AIRPORTS = Object.freeze({
  DEL: "VIDP",
  BOM: "VABB",
  BLR: "VOBL",
  HYD: "VOHS",
  MAA: "VOMM",
  CCU: "VECC",
  COK: "VOCI",
  AMD: "VAAH",
});

export {
  ATTRIBUTION, MAX_BYTES, DEFAULT_OVERPASS_URL, KINDS, buildQuery, classify, properties, quantize, simplifyLine,
  simplifyRing, centroid, assembleRings, elementsToFeatures, finalize, countKinds, featureCounts, validate, hasAerodrome,
};

// ---------------------------------------------------------------------------
// Network

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/**
 * POSTs the query with retries (exponential backoff with jitter) on network errors, 429, 5xx and Overpass
 * runtime errors; any other HTTP error is fatal. `fetchImpl` and `sleepImpl` are injectable for tests.
 */
export async function fetchOverpass(query, {
  url = process.env.OVERPASS_URL || DEFAULT_OVERPASS_URL,
  attempts = 6,
  baseDelayMs = 5000,
  fetchImpl = globalThis.fetch,
  sleepImpl = sleep,
  log = () => {},
} = {}) {
  let lastError;
  for (let i = 0; i < attempts; i++) {
    try {
      return await postOverpass(url, query, { fetchImpl, timeoutMs: 240_000, userAgent: `${USER_AGENT} (terminal maps build script)` });
    } catch (e) {
      if (!(e instanceof OverpassError) || !e.retryable) throw e;
      lastError = e;
    }
    if (i < attempts - 1) {
      const wait = baseDelayMs * 2 ** i + Math.floor(Math.random() * 1000);
      log(`  attempt ${i + 1} failed (${lastError.detail}); retrying in ${Math.round(wait / 1000)} s`);
      await sleepImpl(wait);
    }
  }
  throw Object.assign(new Error(`Overpass unreachable after ${attempts} attempts: ${lastError?.detail}`), { unreachable: true });
}

// ---------------------------------------------------------------------------
// CLI

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const OUT_DIR = join(ROOT, "data/terminal-maps");
const COPY_DIRS = [join(ROOT, "android/app/src/main/assets/terminal-maps"), join(ROOT, "ios/FlyTrack/Resources/TerminalMaps")];

function parseArgs(argv) {
  const opts = { airports: [], fromDir: null, saveRaw: null, copy: true, gapMs: 10_000 };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--from-dir") opts.fromDir = argv[++i];
    else if (a === "--save-raw") opts.saveRaw = argv[++i];
    else if (a === "--no-copy") opts.copy = false;
    else if (a === "--gap") opts.gapMs = Number(argv[++i]) * 1000;
    else if (/^[A-Z]{3}$/.test(a.toUpperCase())) opts.airports.push(a.toUpperCase());
    else throw new Error(`unknown argument: ${a}`);
  }
  if (!opts.airports.length) opts.airports = Object.keys(AIRPORTS);
  for (const a of opts.airports) if (!AIRPORTS[a]) throw new Error(`unsupported airport: ${a}`);
  return opts;
}

async function main(argv) {
  const opts = parseArgs(argv);
  await mkdir(OUT_DIR, { recursive: true });
  if (opts.saveRaw) await mkdir(opts.saveRaw, { recursive: true });
  const failures = [];
  let first = true;
  for (const iata of opts.airports) {
    const icao = AIRPORTS[iata];
    console.log(`${iata} (${icao})`);
    let raw;
    try {
      if (opts.fromDir) {
        raw = JSON.parse(await readFile(join(opts.fromDir, `${iata}.json`), "utf8"));
      } else {
        if (!first) await sleep(opts.gapMs); // be polite: one airport at a time
        first = false;
        raw = await fetchOverpass(buildQuery(icao), { log: console.log });
        if (opts.saveRaw) await writeFile(join(opts.saveRaw, `${iata}.json`), JSON.stringify(raw));
      }
    } catch (e) {
      console.error(`  FAILED: ${e.message}`);
      failures.push({ iata, reason: e.message, unreachable: !!e.unreachable });
      continue;
    }
    if (!hasAerodrome(raw.elements)) {
      const reason = `no aeroway=aerodrome with icao=${icao} in OSM (or its area is not built yet)`;
      console.error(`  NOT WRITTEN: ${reason}`);
      failures.push({ iata, reason });
      continue;
    }
    const features = elementsToFeatures(raw.elements);
    const result = finalize(iata, icao, features, { generatedAt: raw.osm3s?.timestamp_osm_base ?? new Date().toISOString() });
    const problems = validate(result.fc);
    const counts = countKinds(result.fc);
    console.log(`  ${result.fc.features.length} features, ${(result.bytes / 1024).toFixed(1)} KB, simplify step ${result.step}` +
      (result.dropped.length ? `, dropped ${result.dropped.join(",")}` : ""));
    console.log(`  ${Object.entries(counts).map(([k, v]) => `${k}=${v}`).join(" ")}`);
    if (problems.length) {
      console.error(`  NOT WRITTEN: ${problems.join("; ")}`);
      failures.push({ iata, reason: problems.join("; ") });
      continue;
    }
    const file = join(OUT_DIR, `${iata}.geojson`);
    await writeFile(file, result.json + "\n");
    if (opts.copy) {
      for (const dir of COPY_DIRS) {
        await mkdir(dir, { recursive: true });
        await copyFile(file, join(dir, `${iata}.geojson`));
      }
    }
  }
  if (failures.length) {
    const allUnreachable = failures.every((f) => f.unreachable);
    console.error(`\n${failures.length} airport(s) not built: ${failures.map((f) => f.iata).join(", ")}`);
    if (allUnreachable) console.error("Overpass was unreachable. Existing files were left untouched; the apps show \"Terminal map not available yet\" for airports without a file.");
    process.exit(2);
  }
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  main(process.argv.slice(2)).catch((e) => {
    console.error(e.message);
    process.exit(1);
  });
}

export { parseArgs };
