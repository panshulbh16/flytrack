import { isDeepStrictEqual } from "node:util";
import { pathToFileURL } from "node:url";
import { associations } from "./build-app-links.mjs";

export async function verifyLinks(env, request = fetch) {
  const expected = associations(env);
  if (Object.keys(expected).length !== 2 ||
      expected["apple-app-site-association"].applinks.details[0].appIDs[0] !== "P88G9WA3XB.com.flightnudge.ios") {
    throw new Error("Both FlightNudge release identities are required");
  }
  await Promise.all(Object.entries(expected).map(async ([name, body]) => {
    const response = await request("https://flightnudge.com/.well-known/" + name, {
      cache: "no-store", redirect: "error", signal: AbortSignal.timeout(15000),
    });
    if (response.status !== 200 || !/^application\/json(?:;|$)/i.test(response.headers.get("content-type") || "") ||
        !isDeepStrictEqual(await response.json(), body)) {
      throw new Error("Incorrect public association: " + name + " HTTP " + response.status);
    }
  }));
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  await verifyLinks(process.env);
  console.log("Both verified-link files match the configured signing identities.");
}
