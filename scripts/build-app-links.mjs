// Generate the association files from release identities. Never publish an upload or debug key.
import { mkdirSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";

export function associations(env) {
  const team = env.DEVELOPMENT_TEAM?.trim();
  const bundle = env.FLYTRACK_BUNDLE_ID?.trim() || "com.flightnudge.ios";
  const certs = (env.ANDROID_PLAY_SHA256 || "").split(/[,\s]+/).filter(Boolean).map(raw =>
    raw.replaceAll(":", "").toUpperCase().match(/.{1,2}/g)?.join(":")
  );
  if (team && (!/^[A-Z0-9]{10}$/.test(team) || !/^[\w-]+(?:\.[\w-]+)+$/.test(bundle))) {
    throw new Error("Invalid Apple release identifier");
  }
  if (certs.some(cert => !cert || !/^(?:[A-F0-9]{2}:){31}[A-F0-9]{2}$/.test(cert))) {
    throw new Error("Invalid Play app signing SHA-256 fingerprint");
  }
  const files = {};
  if (team) files["apple-app-site-association"] = {
    applinks: { details: [{ appIDs: [team + "." + bundle], components: [{ "/": "/f/" }, { "/": "/share/" }] }] },
  };
  if (certs.length) files["assetlinks.json"] = [{
    relation: ["delegate_permission/common.handle_all_urls"],
    target: { namespace: "android_app", package_name: "com.flightnudge.app", sha256_cert_fingerprints: [...new Set(certs)] },
  }];
  return files;
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const files = associations(process.env);
  const dest = resolve("web/.well-known");
  mkdirSync(dest, { recursive: true });
  for (const name of ["apple-app-site-association", "assetlinks.json"]) {
    if (files[name]) writeFileSync(resolve(dest, name), JSON.stringify(files[name]) + "\n");
    else console.warn("::warning::" + name + " omitted. Configure " +
      (name === "assetlinks.json" ? "ANDROID_PLAY_SHA256" : "DEVELOPMENT_TEAM") + " to enable verified flight links.");
  }
}
