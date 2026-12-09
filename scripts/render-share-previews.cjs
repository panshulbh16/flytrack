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
  const browser = await chromium.launch();
  try {
    for (const [name, width, height, colorScheme, deviceScaleFactor] of layouts) {
      const page = await browser.newPage({ viewport: { width, height }, colorScheme, deviceScaleFactor, timezoneId: "Asia/Kolkata" });
      await page.clock.setFixedTime(new Date("2026-12-12T08:30:00+05:30"));
      await page.route("**/*", route => {
        const url = new URL(route.request().url());
        if (url.pathname === "/functions/v1/shared-flight") {
          return route.fulfill({ json: { flight }, headers: { "access-control-allow-origin": "*" } });
        }
        if (url.hostname !== "flightnudge.com") return route.abort();
        const file = path.join(root, url.pathname.endsWith("/") ? url.pathname + "index.html" : url.pathname);
        return fs.existsSync(file) ? route.fulfill({ path: file }) : route.fulfill({ status: 404, body: "" });
      });
      await page.goto("https://flightnudge.com/share/#" + "A".repeat(43), { waitUntil: "networkidle" });
      await page.locator("#flight").waitFor({ state: "visible" });
      if (await page.title() !== "QA 101 BLR→PNQ · FlightNudge") throw new Error("Unexpected flight or branding");
      await page.screenshot({ path: path.join(output, name + ".png"), fullPage: true, animations: "disabled" });
      await page.close();
    }
  } finally {
    await browser.close();
  }
}
run().catch(error => { console.error(error); process.exitCode = 1; });
