import { assert, assertEquals, assertRejects } from "@std/assert";
import {
  type BillingDeps,
  type BillingStore,
    syncEntitlement,
  type SubscriptionProvider,
} from "../_shared/application/billing.ts";
import { RevenueCatSubscriptionProvider, revenueCatApi } from "./legacy/revenuecat.ts";
import { IntegrationError } from "../_shared/domain/integration-error.ts";

const NOW = new Date("2026-12-11T00:00:00Z");
const USER = "11111111-2222-4333-8444-555555555555";
const END = new Date("2027-01-11T00:00:00Z");

// Run identical entitlement behavior against the replacement port and the existing REST adapter.
for (const adapter of ["memory", "revenuecat"] as const) {
  for (const grant of [null, "lifetime", END.getTime()] as const) {
    Deno.test(`${adapter} subscription contract: ${grant}`, async () => {
      let seenUser: string | undefined;
      const provider: SubscriptionProvider = adapter === "memory"
        ? { getGrant: (user) => { seenUser = user; return Promise.resolve(grant); } }
        : new RevenueCatSubscriptionProvider(revenueCatApi("test-key", ((url, init) => {
          seenUser = decodeURIComponent(String(url).split("/").at(-1)!);
          assertEquals(new Headers(init?.headers).get("authorization"), "Bearer test-key");
          const entitlements = grant === null ? {} : { pro: { expires_date: grant === "lifetime" ? null : END.toISOString() } };
          return Promise.resolve(Response.json({ subscriber: { entitlements, non_subscriptions: {} } }));
        }) as typeof fetch));
      let profile = { plan: "free" as "free" | "pro", proUntil: null as Date | null, trialFlightId: "trial" };
      const store = {
        getProfile: () => Promise.resolve(profile),
        writeEntitlement: (_user: string, value: { plan: "free" | "pro"; proUntil: Date | null }) => {
          profile = { ...profile, ...value };
          return Promise.resolve();
        },
      } as unknown as BillingStore;
      const deps: BillingDeps = { store, subscriptions: provider, rc: null, now: () => NOW, log: () => {} };
      const first = await syncEntitlement(deps, USER);
      assertEquals(seenUser, USER, "stable internal user id must reach each provider unchanged");
      assertEquals(first?.plan, grant === null ? "free" : "pro");
      assertEquals(first?.pro_until, typeof grant === "number" ? END.toISOString() : null);
      assertEquals(first?.trial_flight_id, "trial");
      assertEquals(await syncEntitlement(deps, USER), first, "reconciliation is idempotent");
    });
  }
}

Deno.test("subscription outage does not downgrade the existing entitlement", async () => {
  let writes = 0;
  const deps: BillingDeps = {
    store: {
      getProfile: () => Promise.resolve({ plan: "pro", proUntil: END, trialFlightId: null }),
      writeEntitlement: () => { writes++; return Promise.resolve(); },
    } as unknown as BillingStore,
    subscriptions: { getGrant: () => Promise.reject(new IntegrationError("subscriptions", "unavailable", true)) },
    rc: null, now: () => NOW, log: () => {},
  };
  await assertRejects(() => syncEntitlement(deps, USER), IntegrationError);
  assertEquals(writes, 0);
});

Deno.test("RevenueCat maps transport, invalid payload and HTTP failures to stable errors", async () => {
  for (const [status, kind, retryable] of [[401, "unauthorized", false], [404, "not_found", false], [429, "rate_limited", true], [503, "unavailable", true]] as const) {
    const api = revenueCatApi("key", (() => Promise.resolve(new Response("upstream body", { status }))) as typeof fetch);
    const error = await assertRejects(() => api.getSubscriber(USER), IntegrationError);
    assertEquals(error.kind, kind);
    assertEquals(error.retryable, retryable);
    assertEquals(error.status, status);
    assert(!error.message.includes("upstream body"));
  }
  for (const payload of ["broken", "null", '{"subscriber":null}', '{"subscriber":[]}']) {
    const error = await assertRejects(() => revenueCatApi("key", (() => Promise.resolve(new Response(payload))) as typeof fetch).getSubscriber(USER), IntegrationError);
    assertEquals(error.kind, "invalid_response");
  }
  const error = await assertRejects(() => revenueCatApi("key", (() => Promise.reject(new DOMException("expired", "TimeoutError"))) as typeof fetch).getSubscriber(USER), IntegrationError);
  assertEquals(error.kind, "timeout");
  assertEquals(error.retryable, true);
});

Deno.test("RevenueCat rejects malformed nested state before writing free or paid profiles", async () => {
  const invalid = [
    {}, { entitlements: null }, { entitlements: [] },
    { entitlements: {}, non_subscriptions: undefined },
    { entitlements: { pro: null } }, { entitlements: { pro: [] } },
    { entitlements: { pro: {} } }, { entitlements: { pro: { expires_date: "broken" } } },
    { entitlements: { pro: { expires_date: 123 } } },
    { entitlements: { pro: { expires_date: "2026-02-30T00:00:00Z" } } },
    { entitlements: { pro: { expires_date: "2026" } } },
    { entitlements: { pro: { expires_date: END.toISOString(), grace_period_expires_date: "broken" } } },
    { entitlements: {}, non_subscriptions: [] },
    { entitlements: {}, non_subscriptions: { flightnudge_trip_pass: {} } },
    { entitlements: {}, non_subscriptions: { flightnudge_trip_pass: [{ purchase_date: "broken" }] } },
  ];
  for (const subscriber of invalid) {
    for (const plan of ["free", "pro"] as const) {
      let writes = 0;
      const original = { plan, proUntil: plan === "pro" ? END : null, trialFlightId: null };
      const deps: BillingDeps = {
        store: {
          getProfile: () => Promise.resolve(original),
          writeEntitlement: () => { writes++; return Promise.resolve(); },
        } as unknown as BillingStore,
        subscriptions: new RevenueCatSubscriptionProvider(revenueCatApi("key", (() => Promise.resolve(Response.json({ subscriber: { non_subscriptions: {}, ...subscriber } }))) as typeof fetch)),
        rc: null, now: () => NOW, log: () => {},
      };
      const error = await assertRejects(() => syncEntitlement(deps, USER), IntegrationError);
      assertEquals(error.kind, "invalid_response");
      assertEquals(error.retryable, true);
      assertEquals(writes, 0, JSON.stringify(subscriber));
    }
  }
});

Deno.test("valid empty entitlement map revokes a finite grant; explicit null expiry grants lifetime", async () => {
  for (const entitlements of [{}, { pro: { expires_date: null } }]) {
    let profile = { plan: "pro" as "pro" | "free", proUntil: END as Date | null, trialFlightId: null };
    const deps: BillingDeps = {
      store: {
        getProfile: () => Promise.resolve(profile),
        writeEntitlement: (_user: string, update: { plan: "free" | "pro"; proUntil: Date | null }) => {
          profile = { ...profile, ...update };
          return Promise.resolve();
        },
      } as unknown as BillingStore,
      subscriptions: new RevenueCatSubscriptionProvider(revenueCatApi("key", (() => Promise.resolve(Response.json({ subscriber: { entitlements, non_subscriptions: {} } }))) as typeof fetch)),
      rc: null, now: () => NOW, log: () => {},
    };
    const result = await syncEntitlement(deps, USER);
    assertEquals(result?.plan, "pro" in entitlements ? "pro" : "free");
    assertEquals(result?.pro_until, null);
  }
});

Deno.test("truncated subscriber purchases cannot revoke a known active trip pass", async () => {
  let subscriber: unknown = {
    entitlements: {}, non_subscriptions: { flightnudge_trip_pass: [{ purchase_date: NOW.toISOString() }] },
  };
  let profile = { plan: "free" as "free" | "pro", proUntil: null as Date | null, trialFlightId: null };
  let writes = 0;
  const deps: BillingDeps = {
    store: {
      getProfile: () => Promise.resolve(profile),
      writeEntitlement: (_user: string, update: { plan: "free" | "pro"; proUntil: Date | null }) => {
        writes++;
        profile = { ...profile, ...update };
        return Promise.resolve();
      },
    } as unknown as BillingStore,
    subscriptions: new RevenueCatSubscriptionProvider(revenueCatApi("key", (() => Promise.resolve(Response.json({ subscriber }))) as typeof fetch)),
    rc: null, now: () => NOW, log: () => {},
  };
  const active = await syncEntitlement(deps, USER);
  assertEquals(active?.plan, "pro");
  assertEquals(writes, 1);
  for (const truncated of [
    { entitlements: {} },
    { entitlements: {}, non_subscriptions: null },
    { entitlements: {}, non_subscriptions: { flightnudge_trip_pass: [{}] } },
  ]) {
    subscriber = truncated;
    await assertRejects(() => syncEntitlement(deps, USER), IntegrationError);
    assertEquals(writes, 1, "partial responses must not write an absent grant");
    assertEquals(profile.proUntil?.toISOString(), active?.pro_until);
  }
  subscriber = { entitlements: {}, non_subscriptions: {} };
  assertEquals((await syncEntitlement(deps, USER))?.plan, "free", "complete empty maps may legitimately revoke the grant");
  assertEquals(writes, 2);
});
