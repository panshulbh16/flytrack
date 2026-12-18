import { assert, assertEquals, assertRejects } from "@std/assert";
import { verifyNative } from "../_shared/infrastructure/native-stores.ts";

const user = "f822bbec-de00-43ea-9376-4ac9e047ec25";
const other = "a11f9541-a284-438e-b998-e80208ed4725";
const single = "flightnudge_single_flight";
const monthly = "flightnudge_pro_monthly";
const yearly = "flightnudge_pro_yearly";
const start = "2026-01-01T00:00:00.000Z";
const end = "2100-01-01T00:00:00.000Z";
const bundleId = "com.flightnudge.ios";

async function privateKey(apple: boolean) {
  const pair = await crypto.subtle.generateKey(
    apple ? { name: "ECDSA", namedCurve: "P-256" } : {
      name: "RSASSA-PKCS1-v1_5",
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: "SHA-256",
    },
    true,
    ["sign", "verify"],
  ) as CryptoKeyPair;
  const bytes = new Uint8Array(
    await crypto.subtle.exportKey("pkcs8", pair.privateKey),
  );
  return "-----BEGIN PRIVATE KEY-----\n" + btoa(String.fromCharCode(...bytes)) +
    "\n-----END PRIVATE KEY-----";
}

async function runtime(apple: boolean) {
  const key = await privateKey(apple);
  const secrets: Record<string, string> = apple
    ? {
      APPLE_IAP_PRIVATE_KEY: key,
      APPLE_IAP_ISSUER_ID: "issuer",
      APPLE_IAP_KEY_ID: "kid",
    }
    : {
      GOOGLE_PLAY_SERVICE_ACCOUNT_JSON: JSON.stringify({
        client_email: "service@example.org",
        private_key: key,
      }),
    };
  const replies = new Map<string, unknown>();
  return {
    secrets,
    replies,
    env: (name: string) => secrets[name],
    request(url: string, init: RequestInit) {
      assertEquals(init.redirect, "error");
      if (url === "https://oauth2.googleapis.com/token") {
        assert(
          init.body instanceof URLSearchParams && init.body.has("assertion"),
        );
        return Promise.resolve(Response.json({ access_token: "oauth-token" }));
      }
      const header = new Headers(init.headers).get("authorization");
      if (apple) assert(header?.startsWith("Bearer ey"));
      else assertEquals(header, "Bearer oauth-token");
      if (!replies.has(url)) throw new Error("unexpected URL " + url);
      return Promise.resolve(Response.json(replies.get(url)));
    },
  };
}

// The fake transport represents Apple's authenticated TLS endpoint.
function encoded(payload: unknown) {
  return "header." +
    btoa(JSON.stringify(payload)).replaceAll("/", "_").replaceAll("+", "-")
      .replace(/=+$/, "") +
    ".sig";
}

Deno.test("Apple restores only the authenticated owner's latest matching subscription chain", async () => {
  const rt = await runtime(true);
  const request = {
    platform: "apple",
    transactionId: "123",
    productId: single,
    expiresAt: end,
  };
  const url = "https://api.storekit.apple.com/inApps/v1/";
  const first = {
    bundleId,
    environment: "Production",
    transactionId: "123",
    originalTransactionId: "123",
    appAccountToken: user.toUpperCase(),
    quantity: 1,
    type: "Auto-Renewable Subscription",
    inAppOwnershipType: "PURCHASED",
    productId: monthly,
    purchaseDate: Date.parse(start),
    expiresDate: Date.parse(start),
  };
  const renewed = {
    ...first,
    transactionId: "124",
    productId: yearly,
    expiresDate: Date.parse(end),
  };
  const latest = {
    status: 1,
    originalTransactionId: "123",
    signedTransactionInfo: encoded(renewed),
  };
  rt.replies.set(url + "transactions/123", {
    signedTransactionInfo: encoded(first),
  });
  rt.replies.set(url + "subscriptions/123", {
    bundleId,
    environment: "Production",
    data: [{ lastTransactions: [{ originalTransactionId: "999" }, latest] }],
  });
  assertEquals(await verifyNative(user, request, rt), {
    provider: "apple",
    ref: "123",
    orderId: "124",
    plan: "yearly",
    purchasedAt: start,
    expiresAt: end,
    revoked: false,
  });
  await assertRejects(() => verifyNative(other, request, rt));
  latest.status = 5;
  assert((await verifyNative(user, request, rt)).revoked);
  latest.status = 1;
  for (
    const patch of [{ appAccountToken: other }, { bundleId: "other" }, {
      environment: "Sandbox",
    }]
  ) {
    latest.signedTransactionInfo = encoded({ ...renewed, ...patch });
    await assertRejects(() => verifyNative(user, request, rt));
  }
  rt.replies.clear();
  await assertRejects(() =>
    verifyNative(
      user,
      { ...request, signedTransactionInfo: encoded(first) },
      rt,
    )
  );
});

Deno.test("Apple sandbox is isolated and a revoked consumable cannot be replayed", async () => {
  const rt = await runtime(true);
  const request = { platform: "apple", transactionId: "12" };
  const url =
    "https://api.storekit-sandbox.apple.com/inApps/v1/transactions/12";
  const tx = {
    bundleId,
    environment: "Sandbox",
    transactionId: "12",
    originalTransactionId: "12",
    appAccountToken: user,
    quantity: 1,
    type: "Consumable",
    inAppOwnershipType: "PURCHASED",
    productId: single,
    purchaseDate: Date.parse(start),
  };
  rt.replies.set(url, { signedTransactionInfo: encoded(tx) });
  rt.secrets.BILLING_ENV = "sandbox";
  rt.secrets.FLYTRACK_ENV = "production";
  await assertRejects(() => verifyNative(user, request, rt));
  rt.secrets.FLYTRACK_ENV = "staging";
  assertEquals((await verifyNative(user, request, rt)).plan, "single");
  rt.replies.set(url, {
    signedTransactionInfo: encoded({ ...tx, revocationDate: Date.now() }),
  });
  assert((await verifyNative(user, request, rt)).revoked);
});

Deno.test("Play subscription owner, product, base plan, environment, lifecycle and one-flight refund", async () => {
  const rt = await runtime(false);
  const url =
    "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.flightnudge.app/purchases/";
  const request = {
    platform: "google",
    productId: monthly,
    purchaseToken: "token",
  };
  const digest = new Uint8Array(
    await crypto.subtle.digest("SHA-256", new TextEncoder().encode(user)),
  );
  const obfuscatedExternalAccountId = Array.from(
    digest,
    (n) => n.toString(16).padStart(2, "0"),
  ).join("");
  const item = {
    productId: monthly,
    expiryTime: end,
    latestSuccessfulOrderId: "GPA.123",
    offerDetails: { basePlanId: "monthly" },
  };
  const sub = {
    externalAccountIdentifiers: { obfuscatedExternalAccountId },
    subscriptionState: "SUBSCRIPTION_STATE_CANCELED",
    startTime: start,
    lineItems: [item],
  };
  const subURL = url + "subscriptionsv2/tokens/token";
  rt.replies.set(subURL, sub);
  const purchase = await verifyNative(user, request, rt);
  assertEquals(purchase.orderId, "GPA.123");
  assertEquals(purchase.revoked, false);
  assert(/^[a-f0-9]{64}$/.test(purchase.ref));
  await assertRejects(() => verifyNative(other, request, rt));
  await assertRejects(() =>
    verifyNative(user, { ...request, productId: yearly }, rt)
  );
  item.offerDetails.basePlanId = "wrong";
  await assertRejects(() => verifyNative(user, request, rt));
  item.offerDetails.basePlanId = "monthly";
  item.expiryTime = start;
  assert((await verifyNative(user, request, rt)).revoked);
  item.expiryTime = end;
  sub.subscriptionState = "SUBSCRIPTION_STATE_ON_HOLD";
  assert((await verifyNative(user, request, rt)).revoked);
  sub.subscriptionState = "SUBSCRIPTION_STATE_ACTIVE";
  rt.replies.set(subURL, { ...sub, testPurchase: {} });
  await assertRejects(() => verifyNative(user, request, rt));
  const product = {
    obfuscatedExternalAccountId,
    purchaseStateContext: { purchaseState: "PURCHASED" },
    orderId: "GPA.234",
    purchaseCompletionTime: start,
    productLineItem: [{
      productId: single,
      productOfferDetails: { quantity: 1, refundableQuantity: 1 },
    }],
  };
  const pass = {
    ...request,
    productId: single,
    purchaseToken: "another-token",
  };
  rt.replies.set(url + "productsv2/tokens/another-token", product);
  assertEquals((await verifyNative(user, pass, rt)).revoked, false);
  await assertRejects(() => verifyNative(other, pass, rt));
  product.productLineItem[0].productOfferDetails.refundableQuantity = 0;
  assert((await verifyNative(user, pass, rt)).revoked);
  product.purchaseStateContext.purchaseState = "PENDING";
  await assertRejects(() => verifyNative(user, pass, rt));
});
