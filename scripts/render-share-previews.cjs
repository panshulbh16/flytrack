// Run from the repository root with Playwright and Chromium installed.
// Only synthetic flight data and files in web/ are used.
const { chromium } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");

const root = path.resolve("web");
const output = process.env.PREVIEW_OUTPUT || "docs/screenshots/preview";
const layouts = [
  ["share-desktop", 1280, 900, "light", 1],
  ["share-phone", 390, 844, "light", 2],
  ["share-phone-dark", 390, 844, "dark", 2],
];
const flight = {
  carrier: "QA", number: "101", airline: "Sample flight", status: "scheduled",
  sched_dep: "2026-12-12T10:10:00+05:30", sched_arr: "2026-12-12T11:40:00+05:30",
  dep: { iata: "BLR", city: "Bengaluru", tz: "Asia/Kolkata", lat: 13.20, lon: 77.71, terminal: "1" },
  arr: { iata: "PNQ", city: "Pune", tz: "Asia/Kolkata", lat: 18.58, lon: 73.92 },
};

async function run() {
  fs.mkdirSync(output, { recursive: true });
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM_PATH || undefined });
  try {
    for (const [name, width, height, colorScheme, deviceScaleFactor] of layouts) {
      const page = await browser.newPage({ viewport: { width, height }, colorScheme, deviceScaleFactor, timezoneId: "Asia/Kolkata" });
      await page.clock.setFixedTime(new Date("2026-12-12T08:30:00+05:30"));
      let mode = "valid";
      const errors = [];
      page.on("pageerror", error => errors.push(error.message));
      await page.route("**/*", route => {
        const url = new URL(route.request().url());
        if (url.pathname === "/functions/v1/shared-flight") {
          const headers = { "access-control-allow-origin": "*", "access-control-allow-headers": "apikey" };
          if (route.request().method() === "OPTIONS") return route.fulfill({ status: 204, headers });
          if (mode === "revoked") return route.fulfill({ status: 404, json: { error: "not_found" }, headers });
          if (mode === "legacy") return route.fulfill({ json: { flight }, headers });
          const ttl = mode === "short" ? 2000 : 86_400_000;
          const now = Date.parse("2026-12-12T08:30:00+05:30");
          return route.fulfill({ json: {
            flight, server_time: new Date(now).toISOString(), expires_at: new Date(now + ttl).toISOString(),
          }, headers });
        }
        if (url.hostname !== "flightnudge.com") return route.abort();
        const resource = url.pathname.endsWith("/") ? url.pathname + "index.html" : url.pathname;
        const preview = path.join("staging/share-v2", resource);
        const file = fs.existsSync(preview) ? preview : path.join(root, resource);
        return fs.existsSync(file) ? route.fulfill({ path: file }) : route.fulfill({ status: 404, body: "" });
      });
      const entry = name === "share-desktop" ? "/share/" : "/f/";
      await page.goto("https://flightnudge.com" + entry + "#" + "A".repeat(43), { waitUntil: "networkidle" });
      await page.waitForURL("https://flightnudge.com/share/#" + "A".repeat(43));
      await page.locator("#flight").waitFor({ state: "visible" });
      if (await page.title() !== "QA 101 BLR→PNQ · FlightNudge") throw new Error("Unexpected flight or branding");
      await page.screenshot({ path: path.join(output, name + ".png"), fullPage: true, animations: "disabled" });
      const assertCleared = async () => {
        await page.locator("#state-error").waitFor({ state: "visible", timeout: 8000 });
        if (await page.locator("#flight").isVisible() || await page.locator("#title").textContent() ||
            await page.locator("#globe").evaluate(canvas => canvas.width) || await page.title() !== "Live flight · FlightNudge") {
          throw new Error("Stale private flight after access ended");
        }
      };
      if (name === "share-desktop") {
        mode = "short";
        await Promise.all([
          page.waitForResponse(res => res.url().includes("shared-flight?t=" + "B".repeat(43))),
          page.evaluate(() => { location.hash = "B".repeat(43); }),
        ]);
        await page.locator("#flight").waitFor({ state: "visible", timeout: 4000 });
      } else {
        mode = name === "share-phone-dark" ? "legacy" : "revoked";
        await page.evaluate(() => window.dispatchEvent(new Event("online")));
      }
      await assertCleared();
      if (errors.length) throw new Error(errors.join(", "));
      await page.close();
    }
  } finally {
    await browser.close();
  }
}
run().catch(error => { console.error(error); process.exitCode = 1; });
