#!/usr/bin/env node
// Build-time generator for terminal maps (P4 contract sections 4 and 4a). The Overpass query, conversion,
// simplification, size cap, the "ok / empty" decision and the ETag live in
// supabase/functions/_shared/terminal-maps.ts (shared with the on-demand `terminal-map` Edge Function); this file
// keeps the airport list, polite pacing, retries, the SQL emitter and the CLI.
//
// Two uses:
//   * the bundled maps (section 4): the 8 airports in BUNDLED are copied into the app asset folders;
//   * the server prebuild (section 4a, .github/workflows/terminal-maps.yml): Overpass times out from Supabase's
//     shared egress IPs, so a GitHub Actions run builds the maps and emits `terminal_maps_upsert.sql`, which
//     stores them in public.terminal_maps exactly as the Edge Function would (terminal_map_save_ok /
//     terminal_map_save_empty, same GeoJSON, same ETag).
//
// Usage:
//   node scripts/build-terminal-maps.mjs                    # every airport in AIRPORTS (top Indian airports)
//   node scripts/build-terminal-maps.mjs DEL BOM            # a subset
//   node scripts/build-terminal-maps.mjs --bundled          # only the 8 bundled airports
//   node scripts/build-terminal-maps.mjs --from-dir DIR     # convert saved Overpass JSON (DIR/{IATA}.json), no network
//   node scripts/build-terminal-maps.mjs --save-raw DIR     # also keep the raw Overpass responses
//   node scripts/build-terminal-maps.mjs --out DIR          # where the GeoJSON files go (default data/terminal-maps)
//   node scripts/build-terminal-maps.mjs --no-copy          # do not copy into the app asset folders
//   node scripts/build-terminal-maps.mjs --emit-sql FILE    # also write the terminal_maps upsert SQL
//   node scripts/build-terminal-maps.mjs --gap S            # seconds between airports (default 10)
//   node scripts/build-terminal-maps.mjs --attempts N       # Overpass attempts per query (default 6)
//   node scripts/build-terminal-maps.mjs --max-minutes M    # start no new airport after M minutes
// Env: OVERPASS_URLS (comma-separated) or OVERPASS_URL override the instance list (default: overpass-api.de,
// overpass.kumi.systems, overpass.private.coffee, tried in turn).
// Behind an HTTPS proxy on Node 22 set NODE_USE_ENV_PROXY=1 (and NODE_EXTRA_CA_CERTS if needed).
//
// No dependencies beyond Node built-ins. Data © OpenStreetMap contributors, ODbL 1.0.

import { appendFile, mkdir, readFile, writeFile, copyFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
// The conversion logic is shared with the on-demand `terminal-map` Edge Function (Node 22.18+ strips the
// TypeScript types natively; on older Node 22 run with --experimental-strip-types).
import {
  ATTRIBUTION, MAX_BYTES, DEFAULT_OVERPASS_URL, OVERPASS_URLS, KINDS, USER_AGENT, OverpassError, postOverpass, buildQuery,
  classify, properties, quantize, simplifyLine, simplifyRing, centroid, assembleRings, elementsToFeatures, finalize,
  countKinds, featureCounts, validate, hasAerodrome, buildFromOverpass, etagOf,
} from "../supabase/functions/_shared/terminal-maps.ts";

/**
 * The busiest Indian airports by passenger traffic (IATA -> ICAO), roughly in AAI ranking order. The ICAO codes
 * match supabase/seed.sql (checked by the tests), because public.terminal_maps.iata references public.airports.
 */
export const AIRPORTS = Object.freeze({
  // the 8 bundled airports (section 4)
  DEL: "VIDP", // Delhi
  BOM: "VABB", // Mumbai
  BLR: "VOBL", // Bengaluru
  HYD: "VOHS", // Hyderabad
  MAA: "VOMM", // Chennai
  CCU: "VECC", // Kolkata
  COK: "VOCI", // Kochi
  AMD: "VAAH", // Ahmedabad
  // the rest of the top ~40
  PNQ: "VAPO", // Pune
  GOI: "VOGO", // Goa Dabolim
  GOX: "VOGA", // Goa Mopa
  LKO: "VILK", // Lucknow
  GAU: "VEGT", // Guwahati
  JAI: "VIJP", // Jaipur
  TRV: "VOTV", // Thiruvananthapuram
  PAT: "VEPT", // Patna
  BBI: "VEBS", // Bhubaneswar
  IXB: "VEBD", // Bagdogra
  CCJ: "VOCL", // Kozhikode
  SXR: "VISR", // Srinagar
  IXC: "VICG", // Chandigarh
  VNS: "VEBN", // Varanasi
  IDR: "VAID", // Indore
  NAG: "VANP", // Nagpur
  CJB: "VOCB", // Coimbatore
  IXE: "VOML", // Mangaluru
  VTZ: "VOVZ", // Visakhapatnam
  IXR: "VERC", // Ranchi
  RPR: "VARP", // Raipur
  ATQ: "VIAR", // Amritsar
  BHO: "VABP", // Bhopal
  IXM: "VOMD", // Madurai
  TRZ: "VOTR", // Tiruchirappalli
  IXZ: "VOPB", // Port Blair
  BDQ: "VABO", // Vadodara
  DED: "VIDN", // Dehradun
  IXJ: "VIJU", // Jammu
  UDR: "VAUD", // Udaipur
  STV: "VASU", // Surat
  IMF: "VEIM", // Imphal
  VGA: "VOBZ", // Vijayawada
  IXL: "VILH", // Leh
  CNN: "VOKN", // Kannur
  NMI: "VANM", // Navi Mumbai
});

/** Airports whose maps ship inside the apps (copied into the asset folders unless --no-copy). */
export const BUNDLED = Object.freeze(["DEL", "BOM", "BLR", "HYD", "MAA", "CCU", "COK", "AMD"]);

export {
  ATTRIBUTION, MAX_BYTES, DEFAULT_OVERPASS_URL, OVERPASS_URLS, KINDS, buildQuery, classify, properties, quantize,
  simplifyLine, simplifyRing, centroid, assembleRings, elementsToFeatures, finalize, countKinds, featureCounts,
  validate, hasAerodrome, buildFromOverpass, etagOf,
};

// ---------------------------------------------------------------------------
// Network

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/** The Overpass instances to use: OVERPASS_URLS (comma-separated), else OVERPASS_URL, else the shared default list. */
export function overpassUrls(env = process.env) {
  const list = (env.OVERPASS_URLS ?? "").split(",").map((s) => s.trim()).filter((s) => /^https:\/\/\S+$/.test(s));
  if (list.length) return list;
  if (env.OVERPASS_URL && /^https:\/\/\S+$/.test(env.OVERPASS_URL.trim())) return [env.OVERPASS_URL.trim()];
  return [...OVERPASS_URLS];
}

/**
 * POSTs the query with retries (exponential backoff with jitter) on network errors, 403/406/429, 5xx and Overpass
 * runtime errors; any other HTTP error is fatal. Attempt i goes to urls[i % urls.length], so a refusing or busy
 * instance is not hammered. `fetchImpl` and `sleepImpl` are injectable for tests. The thrown error after the
 * last attempt has `unreachable: true` and `timedOut` (the last failure was a timeout).
 */
export async function fetchOverpass(query, {
  url,
  urls = url ? [url] : overpassUrls(),
  attempts = 6,
  baseDelayMs = 5000,
  timeoutMs = 240_000,
  fetchImpl = globalThis.fetch,
  sleepImpl = sleep,
  log = () => {},
} = {}) {
  let lastError;
  for (let i = 0; i < attempts; i++) {
    const target = urls[i % urls.length];
    try {
      return await postOverpass(target, query, { fetchImpl, timeoutMs, userAgent: `${USER_AGENT} (terminal maps build script)` });
    } catch (e) {
      if (!(e instanceof OverpassError) || !e.retryable) throw e;
      lastError = e;
    }
    if (i < attempts - 1) {
      const wait = baseDelayMs * 2 ** i + Math.floor(Math.random() * 1000);
      log(`  attempt ${i + 1} (${new URL(target).host}) failed (${lastError.detail}); retrying in ${Math.round(wait / 1000)} s`);
      await sleepImpl(wait);
    }
  }
  throw Object.assign(new Error(`Overpass unreachable after ${attempts} attempts: ${lastError?.detail}`), {
    unreachable: true,
    timedOut: !!lastError?.timedOut,
  });
}

/**
 * The full query (all instances, with retries); when every attempt failed and the last one timed out, the lite
 * query (terminals + gates + baggage claim) once per instance. Returns `{ raw, lite }`.
 */
export async function fetchAirport(icao, opts = {}) {
  const { attempts = 6, urls = overpassUrls(), log = () => {} } = opts;
  try {
    return { raw: await fetchOverpass(buildQuery(icao, { timeoutS: 180 }), { ...opts, urls, attempts }), lite: false };
  } catch (e) {
    if (!e.unreachable || !e.timedOut) throw e;
    log(`  full query timed out everywhere; trying the lite query (terminals, gates, baggage claim)`);
  }
  return {
    raw: await fetchOverpass(buildQuery(icao, { timeoutS: 120, lite: true }), { ...opts, urls, attempts: urls.length }),
    lite: true,
  };
}

// ---------------------------------------------------------------------------
// SQL for public.terminal_maps (migration 20261201000036_terminal_maps.sql)

/** A standard-conforming SQL string literal (or null). */
export function sqlString(v) {
  if (v === null || v === undefined) return "null";
  const s = String(v);
  if (s.includes("\u0000")) throw new Error("NUL in SQL literal");
  return `'${s.replaceAll("'", "''")}'`;
}

/**
 * One statement storing one airport's build outcome, through the same RPCs the Edge Function calls, so the
 * row semantics (status, fetched_at = now(), attempts reset, an 'ok' map kept on a later 'no_aerodrome', ...)
 * stay defined in one place. A random token releases no lease (a live build keeps its own). The guard skips
 * airports missing from public.airports (terminal_maps.iata references it) instead of failing the file.
 * `entry`: `{ iata, icao, outcome, lite }` with `outcome` from buildFromOverpass, plus `etag` for an 'ok' outcome.
 */
export function sqlForEntry({ iata, icao, outcome, etag, lite = false }) {
  if (!/^[A-Z0-9]{3}$/.test(iata) || !/^[A-Z0-9]{4}$/.test(icao)) throw new Error(`bad airport ${iata}/${icao}`);
  let guard = `where exists (select 1 from public.airports where iata = ${sqlString(iata)})`;
  // A lite map has no POIs: like the Edge Function, never let it replace a stored map that has them.
  if (lite && outcome.status === "ok") {
    guard += `\n  and not exists (select 1 from public.terminal_maps where iata = ${sqlString(iata)} and status = 'ok'` +
      ` and coalesce((feature_counts->>'pois')::int, 0) > 0)`;
  }
  const ts = outcome.osmTimestamp ? `${sqlString(outcome.osmTimestamp)}::timestamptz` : "null::timestamptz";
  if (outcome.status === "ok") {
    if (!/^[0-9a-f]{32}$/.test(etag ?? "")) throw new Error(`bad etag for ${iata}`);
    const counts = JSON.stringify({ terminals: outcome.counts.terminals, gates: outcome.counts.gates, pois: outcome.counts.pois });
    return `select public.terminal_map_save_ok(${sqlString(iata)}, ${sqlString(icao)}, gen_random_uuid(),\n` +
      `  ${sqlString(outcome.json)}::jsonb,\n` +
      `  ${sqlString(etag)}, ${Number(outcome.bytes)}, ${sqlString(counts)}::jsonb, ${ts})\n${guard};`;
  }
  if (outcome.status === "empty") {
    if (!["no_aerodrome", "no_terminals"].includes(outcome.reason)) throw new Error(`bad empty reason for ${iata}`);
    return `select public.terminal_map_save_empty(${sqlString(iata)}, ${sqlString(icao)}, gen_random_uuid(), ` +
      `${sqlString(outcome.reason)}, ${ts})\n${guard};`;
  }
  throw new Error(`unknown outcome for ${iata}`);
}

/** The whole upsert file: one transaction, one statement per built airport. */
export function buildSql(entries, { generatedAt = new Date().toISOString(), failed = [] } = {}) {
  const lines = [
    `-- Generated by scripts/build-terminal-maps.mjs --emit-sql at ${generatedAt}.`,
    `-- Terminal maps for public.terminal_maps (docs/P4_CONTRACTS.md section 4a, migration 20261201000036).`,
    `-- Data ${ATTRIBUTION}.`,
    `-- Apply: psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f terminal_maps_upsert.sql`,
    `-- Each row goes through terminal_map_save_ok / terminal_map_save_empty, exactly like the terminal-map Edge`,
    `-- Function (same GeoJSON, same ETag = first 32 hex chars of SHA-256 of the GeoJSON text, fetched_at = now()).`,
    `-- ${entries.length} airport(s)` + (failed.length ? `; not built (left untouched): ${failed.join(", ")}` : "") + ".",
    "set standard_conforming_strings = on;",
    "begin;",
  ];
  for (const e of entries) {
    const o = e.outcome;
    lines.push("", o.status === "ok"
      ? `-- ${e.iata} (${e.icao}): ok${e.lite ? " (lite query)" : ""}, ${o.bytes} bytes, ` +
        `${o.counts.terminals} terminals, ${o.counts.gates} gates, ${o.counts.pois} POIs`
      : `-- ${e.iata} (${e.icao}): empty (${o.reason})`);
    lines.push(sqlForEntry(e));
  }
  lines.push("", "commit;", "");
  return lines.join("\n");
}

// ---------------------------------------------------------------------------
// CLI

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const OUT_DIR = join(ROOT, "data/terminal-maps");
const COPY_DIRS = [join(ROOT, "android/app/src/main/assets/terminal-maps"), join(ROOT, "ios/FlyTrack/Resources/TerminalMaps")];

function parseArgs(argv) {
  const opts = {
    airports: [], fromDir: null, saveRaw: null, copy: true, gapMs: 10_000, outDir: OUT_DIR, emitSql: null,
    attempts: 6, maxMinutes: null,
  };
  const value = (i, name) => {
    if (i >= argv.length || argv[i].startsWith("--")) throw new Error(`${name} needs a value`);
    return argv[i];
  };
  const positive = (s, name) => {
    const n = Number(s);
    if (!Number.isFinite(n) || n < 0) throw new Error(`${name}: not a number: ${s}`);
    return n;
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--from-dir") opts.fromDir = value(++i, a);
    else if (a === "--save-raw") opts.saveRaw = value(++i, a);
    else if (a === "--no-copy") opts.copy = false;
    else if (a === "--out") opts.outDir = resolve(value(++i, a));
    else if (a === "--emit-sql") opts.emitSql = resolve(value(++i, a));
    else if (a === "--gap") opts.gapMs = positive(value(++i, a), a) * 1000;
    else if (a === "--attempts") opts.attempts = Math.max(1, Math.floor(positive(value(++i, a), a)));
    else if (a === "--max-minutes") opts.maxMinutes = positive(value(++i, a), a);
    else if (a === "--bundled") opts.airports.push(...BUNDLED);
    else if (/^[A-Z0-9]{3}$/.test(a.toUpperCase())) opts.airports.push(a.toUpperCase());
    else throw new Error(`unknown argument: ${a}`);
  }
  if (!opts.airports.length) opts.airports = Object.keys(AIRPORTS);
  opts.airports = [...new Set(opts.airports)];
  for (const a of opts.airports) if (!AIRPORTS[a]) throw new Error(`unsupported airport: ${a}`);
  return opts;
}

/** Stop calling Overpass after this many airports in a row were unreachable (it is down or refusing us). */
const MAX_CONSECUTIVE_UNREACHABLE = 3;

async function main(argv) {
  const opts = parseArgs(argv);
  const started = Date.now();
  await mkdir(opts.outDir, { recursive: true });
  if (opts.saveRaw) await mkdir(opts.saveRaw, { recursive: true });
  const urls = overpassUrls();
  if (!opts.fromDir) console.log(`Overpass: ${urls.map((u) => new URL(u).host).join(", ")}; ${opts.airports.length} airport(s)`);
  const failures = [];
  const entries = [];
  const report = [];
  let first = true;
  let unreachableRun = 0;
  for (const iata of opts.airports) {
    const icao = AIRPORTS[iata];
    if (!opts.fromDir && opts.maxMinutes !== null && Date.now() - started > opts.maxMinutes * 60_000) {
      failures.push({ iata, reason: "skipped: --max-minutes reached", unreachable: true });
      continue;
    }
    if (unreachableRun >= MAX_CONSECUTIVE_UNREACHABLE) {
      failures.push({ iata, reason: `skipped: Overpass unreachable for ${unreachableRun} airports in a row`, unreachable: true });
      continue;
    }
    console.log(`${iata} (${icao})`);
    let raw;
    let lite = false;
    try {
      if (opts.fromDir) {
        raw = JSON.parse(await readFile(join(opts.fromDir, `${iata}.json`), "utf8"));
      } else {
        if (!first) await sleep(opts.gapMs); // be polite: one airport at a time
        first = false;
        ({ raw, lite } = await fetchAirport(icao, { urls, attempts: opts.attempts, log: console.log }));
        if (opts.saveRaw) await writeFile(join(opts.saveRaw, `${iata}.json`), JSON.stringify(raw));
      }
      unreachableRun = 0;
    } catch (e) {
      console.error(`  FAILED: ${e.message}`);
      failures.push({ iata, reason: e.message, unreachable: !!e.unreachable });
      if (e.unreachable) unreachableRun++;
      continue;
    }
    let outcome;
    try {
      outcome = buildFromOverpass(iata, icao, raw, new Date());
    } catch (e) {
      console.error(`  NOT WRITTEN: ${e.message}`);
      failures.push({ iata, reason: e.message });
      continue;
    }
    if (outcome.status === "empty") {
      const why = outcome.reason === "no_aerodrome"
        ? `no aeroway=aerodrome with icao=${icao} in OSM (or its area is not built yet)`
        : "the aerodrome has no terminal polygon in OSM";
      console.log(`  EMPTY: ${why}`);
      entries.push({ iata, icao, outcome, lite });
      report.push({ iata, status: `empty (${outcome.reason})` });
      continue;
    }
    const etag = await etagOf(outcome.json);
    const counts = countKinds(outcome.fc);
    console.log(`  ${outcome.fc.features.length} features, ${(outcome.bytes / 1024).toFixed(1)} KB${lite ? ", lite query" : ""}, etag ${etag}`);
    console.log(`  ${Object.entries(counts).map(([k, v]) => `${k}=${v}`).join(" ")}`);
    for (const w of outcome.warnings) console.log(`  warning: ${w}`);
    const file = join(opts.outDir, `${iata}.geojson`);
    await writeFile(file, outcome.json + "\n");
    entries.push({ iata, icao, outcome, etag, lite });
    report.push({ iata, status: lite ? "ok (lite)" : "ok", ...outcome.counts, kb: (outcome.bytes / 1024).toFixed(1) });
    if (opts.copy && BUNDLED.includes(iata)) {
      // The apps' bundled files keep the stricter section 4 rules (gates required).
      const problems = validate(outcome.fc);
      if (problems.length) {
        console.error(`  NOT COPIED to the app bundles: ${problems.join("; ")}`);
      } else {
        for (const dir of COPY_DIRS) {
          await mkdir(dir, { recursive: true });
          await copyFile(file, join(dir, `${iata}.geojson`));
        }
      }
    }
  }
  if (opts.emitSql) {
    await mkdir(dirname(opts.emitSql), { recursive: true });
    await writeFile(opts.emitSql, buildSql(entries, { failed: failures.map((f) => f.iata) }));
    console.log(`\nSQL for ${entries.length} airport(s) written to ${opts.emitSql}`);
  }
  for (const f of failures) report.push({ iata: f.iata, status: `failed: ${f.reason}` });
  if (process.env.GITHUB_STEP_SUMMARY) {
    const rows = report.map((r) => `| ${r.iata} | ${r.status} | ${r.terminals ?? ""} | ${r.gates ?? ""} | ${r.pois ?? ""} | ${r.kb ?? ""} |`);
    await appendFile(process.env.GITHUB_STEP_SUMMARY,
      ["## Terminal maps", "", "| Airport | Status | Terminals | Gates | POIs | KB |", "|---|---|---|---|---|---|", ...rows, ""].join("\n"))
      .catch(() => {});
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
