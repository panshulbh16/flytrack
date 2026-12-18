import { assertEquals, assertRejects } from "@std/assert";
import { AeroDataBoxProvider } from "../_shared/providers/aerodatabox.ts";
import { MockProvider } from "../_shared/providers/mock.ts";
import type { FlightDataProvider } from "../_shared/providers/provider.ts";

const key = { carrier: "6E", number: "6", date: "2026-11-25" };
const row = {
  number: "6E 0006",
  departure: { airport: { iata: "DEL" }, scheduledTime: { local: key.date + " 12:00+05:30" } },
  arrival: { airport: { iata: "BOM" } },
};
const adapters: Record<string, () => FlightDataProvider> = {
  mock: () => new MockProvider(() => new Date(key.date)),
  aerodatabox: () => new AeroDataBoxProvider(
    { apiKey: "fixture", baseUrl: "https://fixture.invalid", keyHeader: "key", hostHeader: null, webhooks: false },
    (url) => Promise.resolve(Response.json(String(url).includes("6E6/") ? [row] : [])),
  ),
};
for (const [name, create] of Object.entries(adapters)) {
  Deno.test(name + " preserves lookup identity, departure filtering and empty results", async () => {
    const provider = create();
    const legs = await provider.getFlight({ ...key, depIata: "DEL" });
    assertEquals(legs.map(({ carrier, number, date, depIata, arrIata }) => ({ carrier, number, date, depIata, arrIata })),
      [{ ...key, depIata: "DEL", arrIata: "BOM" }]);
    assertEquals(await provider.getFlight({ ...key, depIata: "MAA" }), []);
    assertEquals(await provider.getFlight({ ...key, number: "9999" }), []);
  });

  Deno.test(name + " cancels an expired route search before spending quota", async () => {
    const provider = create();
    let reservations = 0;
    provider.beforeCall = async () => { reservations++; };
    const controller = new AbortController();
    controller.abort();
    await assertRejects(() => provider.getAirportDepartures("DEL", key.date + "T12:00",
      key.date + "T13:00", { signal: controller.signal }));
    assertEquals(reservations, 0);
  });

  Deno.test(name + " propagates a refused reservation without reporting a provider call", async () => {
    const provider = create();
    let reports = 0;
    provider.beforeCall = () => Promise.reject(new Error("reservation denied"));
    provider.onCall = () => { reports++; };
    await assertRejects(() => provider.getFlight(key), Error, "reservation denied");
    assertEquals(reports, 0);
  });
}
