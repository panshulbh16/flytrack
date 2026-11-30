import { assertEquals, assertRejects, assertThrows } from "@std/assert";
import { chooseProvider, isHostedProject, UnconfiguredProvider } from "../_shared/providers/index.ts";
import { type FlightDataProvider, ProviderError } from "../_shared/providers/provider.ts";

const env = (vars: Record<string, string>) => (k: string) => vars[k];

Deno.test("hosted project never falls back to the mock (it invents flights)", () => {
  const hosted = { SUPABASE_URL: "https://ovilmvrxgqdaapafqqix.supabase.co" };
  assertEquals(chooseProvider(env(hosted)), "unconfigured");
  assertEquals(chooseProvider(env({ ...hosted, FLIGHT_PROVIDER: "mock" })), "unconfigured");
  assertEquals(chooseProvider(env({ ...hosted, FLIGHT_PROVIDER: "mock", ALLOW_MOCK_FLIGHTS: "true" })), "mock");
  assertEquals(chooseProvider(env({ ...hosted, FLIGHT_PROVIDER: "aerodatabox" })), "aerodatabox");
});

Deno.test("local dev and tests keep the mock", () => {
  assertEquals(chooseProvider(env({ SUPABASE_URL: "http://127.0.0.1:54321" })), "mock");
  assertEquals(chooseProvider(env({})), "mock");
  assertEquals(isHostedProject("http://localhost:54321"), false);
  assertEquals(isHostedProject("not a url"), false);
  assertThrows(() => chooseProvider(env({ FLIGHT_PROVIDER: "nope" })));
});

Deno.test("unconfigured provider refuses every call with a non-retryable 503", async () => {
  const p: FlightDataProvider = new UnconfiguredProvider();
  const e = await assertRejects(() => p.getFlight({ carrier: "6E", number: "1248", date: "2026-11-29" }), ProviderError);
  assertEquals([e.status, e.retryable], [503, false]);
  await assertRejects(() => p.getFlightsByRegistration("VT-ABC", "2026-11-29"), ProviderError);
  await assertRejects(() => p.getAirportDepartures("DEL", "2026-11-29T00:00", "2026-11-29T12:00"), ProviderError);
});
