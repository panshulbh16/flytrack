// Authenticate directly to each store. Client input supplies only a lookup key.
// No client JWS, receipt contents, URL, price, dates or entitlement flags are trusted.
type Obj = Record<string, unknown>;
type Plan = "monthly" | "yearly" | "single";
export type NativePurchase = {
  provider: "apple" | "google";
  ref: string;
  orderId: string;
  plan: Plan;
  purchasedAt: string;
  expiresAt: string | null;
  revoked: boolean;
};

type Runtime = {
  env: (name: string) => string | undefined;
  request: (url: string, init: RequestInit) => Promise<Response>;
};
const productionRuntime: Runtime = {
  env: (name) => Deno.env.get(name),
  request: (url, init) => fetch(url, init),
};
const bundle = "com.flightnudge.ios";
const play =
  "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.flightnudge.app/purchases";
const oauth = "https://oauth2.googleapis.com/token";
const utf8 = new TextEncoder();

function check(value: unknown): asserts value {
  if (!value) throw new Error("invalid store purchase");
}

function obj(value: unknown): Obj {
  check(value && typeof value === "object" && !Array.isArray(value));
  return value as Obj;
}

function str(value: unknown): string {
  check(typeof value === "string" && value.length > 0);
  return value;
}

function date(value: unknown): string {
  const ms = typeof value === "number" ? value : Date.parse(str(value));
  check(Number.isFinite(ms) && ms > 0);
  return new Date(ms).toISOString();
}

function planFor(product: unknown): Plan {
  switch (product) {
    case "flightnudge_pro_monthly":
      return "monthly";
    case "flightnudge_pro_yearly":
      return "yearly";
    case "flightnudge_single_flight":
      return "single";
    default:
      throw new Error("unknown store product");
  }
}

function encode(bytes: Uint8Array) {
  return btoa(String.fromCharCode(...bytes)).replaceAll("+", "-").replaceAll(
    "/",
    "_",
  ).replace(/=+$/, "");
}

async function hash(value: string) {
  const digest = new Uint8Array(
    await crypto.subtle.digest("SHA-256", utf8.encode(value)),
  );
  return Array.from(digest, (byte) => byte.toString(16).padStart(2, "0")).join(
    "",
  );
}

async function jwt(issuer: string, pem: string, keyId?: string) {
  const apple = !!keyId;
  const now = Math.floor(Date.now() / 1000);
  const header = { alg: apple ? "ES256" : "RS256", typ: "JWT", kid: keyId };
  const audience = apple
    ? { aud: "appstoreconnect-v1", bid: bundle }
    : { aud: oauth, scope: "https://www.googleapis.com/auth/androidpublisher" };
  const claims = { iss: issuer, iat: now, exp: now + 300, ...audience };
  const input = [header, claims].map((part) =>
    encode(utf8.encode(JSON.stringify(part)))
  ).join(".");
  const bytes = pem.replaceAll("\\n", "\n").replace(
    /-----(BEGIN|END) PRIVATE KEY-----|\s/g,
    "",
  );
  const key = await crypto.subtle.importKey(
    "pkcs8",
    Uint8Array.from(atob(bytes), (c) => c.charCodeAt(0)),
    apple
      ? { name: "ECDSA", namedCurve: "P-256" }
      : { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    apple ? { name: "ECDSA", hash: "SHA-256" } : "RSASSA-PKCS1-v1_5",
    key,
    utf8.encode(input),
  );
  return input + "." + encode(new Uint8Array(signature));
}

async function lookup(
  rt: Runtime,
  url: string,
  init: RequestInit,
): Promise<Obj> {
  // Never propagate a failed request URL (Google purchase tokens are in the path).
  try {
    const r = await rt.request(url, {
      ...init,
      redirect: "error",
      signal: AbortSignal.timeout(8000),
    });
    if (!r.ok) throw new Error();
    return obj(await r.json());
  } catch {
    throw new Error("store verification unavailable");
  }
}

async function google(
  rt: Runtime,
  user: string,
  body: Obj,
  sandbox: boolean,
): Promise<NativePurchase> {
  const token = str(body.purchaseToken);
  check(token.length <= 4096 && token !== "." && token !== "..");
  const plan = planFor(body.productId);
  const account = obj(
    JSON.parse(str(rt.env("GOOGLE_PLAY_SERVICE_ACCOUNT_JSON"))),
  );
  const assertion = await jwt(
    str(account.client_email),
    str(account.private_key),
  );
  const auth = await lookup(rt, oauth, {
    method: "POST",
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
  });
  const path = plan === "single"
    ? "productsv2/tokens/"
    : "subscriptionsv2/tokens/";
  const purchase = await lookup(
    rt,
    play + "/" + path + encodeURIComponent(token),
    {
      headers: { Authorization: "Bearer " + str(auth.access_token) },
    },
  );
  const owner = await hash(user);
  const ref = await hash(token);
  const common = { provider: "google" as const, ref, plan };
  if (plan === "single") {
    check((purchase.testPurchaseContext != null) === sandbox);
    check(purchase.obfuscatedExternalAccountId === owner);
    check(
      Array.isArray(purchase.productLineItem) &&
        purchase.productLineItem.length === 1,
    );
    const item = obj(purchase.productLineItem[0]);
    check(item.productId === body.productId);
    const state = obj(purchase.purchaseStateContext).purchaseState;
    check(state === "PURCHASED" || state === "CANCELLED");
    const details = obj(item.productOfferDetails);
    check(details.quantity === 1);
    return {
      ...common,
      orderId: str(purchase.orderId),
      purchasedAt: date(purchase.purchaseCompletionTime),
      expiresAt: null,
      revoked: state === "CANCELLED" || details.refundableQuantity !== 1,
    };
  }
  check((purchase.testPurchase != null) === sandbox);
  check(
    obj(purchase.externalAccountIdentifiers).obfuscatedExternalAccountId ===
      owner,
  );
  check(Array.isArray(purchase.lineItems) && purchase.lineItems.length === 1);
  const item = obj(purchase.lineItems[0]);
  check(
    item.productId === body.productId &&
      obj(item.offerDetails).basePlanId === plan,
  );
  const state = str(purchase.subscriptionState);
  const usable = ["ACTIVE", "IN_GRACE_PERIOD", "CANCELED"].map((s) =>
    "SUBSCRIPTION_STATE_" + s
  );
  const inactive = ["PAUSED", "EXPIRED", "ON_HOLD"].map((s) =>
    "SUBSCRIPTION_STATE_" + s
  );
  check(usable.includes(state) || inactive.includes(state));
  const expiresAt = date(item.expiryTime);
  return {
    ...common,
    orderId: str(item.latestSuccessfulOrderId),
    purchasedAt: date(purchase.startTime),
    expiresAt,
    revoked: inactive.includes(state) || Date.parse(expiresAt) <= Date.now(),
  };
}

// This decoder is private to the authenticated App Store Server API path below.
// Authenticity comes from the fixed Apple TLS origin, not decoding the JWS.
// Never use this for notifications, uploaded receipts or any client-provided JWS.
function applePayload(value: unknown): Obj {
  const parts = str(value).split(".");
  check(parts.length === 3 && parts.every((s) => /^[A-Za-z0-9_-]+$/.test(s)));
  const bytes = Uint8Array.from(
    atob(parts[1].replaceAll("-", "+").replaceAll("_", "/")),
    (c) => c.charCodeAt(0),
  );
  return obj(JSON.parse(new TextDecoder().decode(bytes)));
}

async function apple(
  rt: Runtime,
  user: string,
  body: Obj,
  sandbox: boolean,
): Promise<NativePurchase> {
  const id = str(body.transactionId);
  check(/^[0-9]{1,32}$/.test(id));
  const origin = sandbox
    ? "https://api.storekit-sandbox.apple.com"
    : "https://api.storekit.apple.com";
  const environment = sandbox ? "Sandbox" : "Production";
  const bearer = await jwt(
    str(rt.env("APPLE_IAP_ISSUER_ID")),
    str(rt.env("APPLE_IAP_PRIVATE_KEY")),
    str(rt.env("APPLE_IAP_KEY_ID")),
  );
  const get = (kind: string) =>
    lookup(rt, origin + "/inApps/v1/" + kind + "/" + id, {
      headers: { Authorization: "Bearer " + bearer },
    });
  function transaction(value: unknown) {
    const tx = applePayload(value);
    check(tx.environment === environment && tx.bundleId === bundle);
    check(
      str(tx.appAccountToken).toLowerCase() === user &&
        tx.inAppOwnershipType === "PURCHASED",
    );
    check(tx.quantity === 1);
    return tx;
  }
  const initial = transaction(
    (await get("transactions")).signedTransactionInfo,
  );
  check(initial.transactionId === id);
  const ref = str(initial.originalTransactionId);
  if (planFor(initial.productId) === "single") {
    check(initial.type === "Consumable" && ref === id);
    return {
      provider: "apple",
      ref,
      orderId: id,
      plan: "single",
      purchasedAt: date(initial.purchaseDate),
      expiresAt: null,
      revoked: initial.revocationDate != null,
    };
  }
  check(initial.type === "Auto-Renewable Subscription");
  // A restored transaction can predate renewals or plan changes. Resolve only
  // its own subscription chain and recheck ownership on the latest transaction.
  const status = await get("subscriptions");
  check(
    status.environment === environment && status.bundleId === bundle &&
      Array.isArray(status.data),
  );
  const matches = status.data.flatMap((group) => {
    const last = obj(group).lastTransactions;
    check(Array.isArray(last));
    return last.map(obj).filter((t) => t.originalTransactionId === ref);
  });
  check(matches.length === 1);
  const latest = matches[0];
  const tx = transaction(latest.signedTransactionInfo);
  check(
    tx.originalTransactionId === ref &&
      tx.type === "Auto-Renewable Subscription",
  );
  const plan = planFor(tx.productId);
  check(plan !== "single");
  const state = latest.status;
  check(
    state === 1 || state === 2 || state === 3 || state === 4 || state === 5,
  );
  let expiresAt = date(tx.expiresDate);
  if (state === 4) {
    const renewal = applePayload(latest.signedRenewalInfo);
    check(
      renewal.originalTransactionId === ref &&
        renewal.environment === environment,
    );
    expiresAt = date(renewal.gracePeriodExpiresDate);
  }
  return {
    provider: "apple",
    ref,
    orderId: str(tx.transactionId),
    plan,
    purchasedAt: date(tx.purchaseDate),
    expiresAt,
    revoked: tx.revocationDate != null || tx.isUpgraded === true ||
      (state !== 1 && state !== 4) ||
      Date.parse(expiresAt) <= Date.now(),
  };
}

export async function verifyNative(
  userId: string,
  body: Obj,
  rt: Runtime = productionRuntime,
): Promise<NativePurchase> {
  const user = userId.toLowerCase();
  check(/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(user));
  const sandbox = rt.env("BILLING_ENV") === "sandbox";
  if (sandbox) {
    check(["local", "staging"].includes(rt.env("FLYTRACK_ENV") ?? ""));
  }
  switch (body.platform) {
    case "apple":
      return await apple(rt, user, body, sandbox);
    case "google":
      return await google(rt, user, body, sandbox);
    default:
      throw new Error("unsupported store");
  }
}
