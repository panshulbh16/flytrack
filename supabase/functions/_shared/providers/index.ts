import { AeroDataBoxProvider } from "./aerodatabox.ts";
import { MockProvider } from "./mock.ts";
import { type FlightDataProvider, ProviderError } from "./provider.ts";

/** Message every app shows when live flight data is not switched on. */
export const NOT_CONFIGURED_MESSAGE =
  "Live flight data isn't switched on yet. Please try again later.";

/**
 * A provider that refuses every call. Used on a hosted project (*.supabase.co) that would otherwise
 * fall back to the mock, so real users never see invented flights (bug report 28 Nov 2026:
 * 6E 1248 showed a made-up DEL→BOM 12:00 flight because live still ran FLIGHT_PROVIDER=mock).
 */
export class UnconfiguredProvider implements FlightDataProvider {
  readonly name = "unconfigured";
  readonly supportsWebhooks = false;
  private fail(): never {
    throw new ProviderError("flight_data_not_configured", 503, false);
  }
  getFlight(): Promise<never> {
    return Promise.resolve().then(() => this.fail());
  }
  getFlightsByRegistration(): Promise<never> {
    return Promise.resolve().then(() => this.fail());
  }
  getAirportDepartures(): Promise<never> {
    return Promise.resolve().then(() => this.fail());
  }
}

/** True for a hosted Supabase project, false for `supabase start` (127.0.0.1 / localhost). */
export function isHostedProject(supabaseUrl: string | undefined): boolean {
  if (!supabaseUrl) return false;
  try {
    return new URL(supabaseUrl).hostname.endsWith(".supabase.co");
  } catch {
    return false;
  }
}

/** Which provider to use. Pure, so it can be tested without Deno.env. */
export function chooseProvider(env: (k: string) => string | undefined): "mock" | "aerodatabox" | "unconfigured" {
  const name = env("FLIGHT_PROVIDER") ?? "mock";
  if (name === "aerodatabox") return "aerodatabox";
  if (name !== "mock") throw new Error(`Unknown FLIGHT_PROVIDER "${name}"`);
  // The mock invents flights. On a hosted project it is only allowed with an explicit opt-in.
  if (isHostedProject(env("SUPABASE_URL")) && env("ALLOW_MOCK_FLIGHTS") !== "true") return "unconfigured";
  return "mock";
}

/** FLIGHT_PROVIDER = "aerodatabox" | "mock" (local dev and tests; refused on hosted projects). */
export function providerFromEnv(): FlightDataProvider {
  switch (chooseProvider((k) => Deno.env.get(k))) {
    case "aerodatabox":
      return AeroDataBoxProvider.fromEnv();
    case "mock":
      return new MockProvider();
    case "unconfigured":
      return new UnconfiguredProvider();
  }
}
