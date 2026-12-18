/** Stable failure vocabulary shared by external-service adapters. Never includes response bodies/secrets. */
export type IntegrationFailure = "unauthorized" | "not_found" | "rate_limited" | "timeout" | "unavailable" | "invalid_response";

export class IntegrationError extends Error {
  constructor(
    public readonly integration: string,
    public readonly kind: IntegrationFailure,
    public readonly retryable: boolean,
    public readonly status: number | null = null,
  ) {
    super(`${integration}: ${kind}`);
    this.name = "IntegrationError";
  }
}
