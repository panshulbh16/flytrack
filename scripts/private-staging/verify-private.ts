const credentials = JSON.parse(await new Response(Deno.stdin.readable).text());
if (!/^[A-Z0-9]{10}$/.test(credentials.APPLE_IAP_KEY_ID)) {
  throw Error("unexpected key");
}
const now = Math.floor(Date.now() / 1000);
function b64(a: Uint8Array) {
  return btoa(String.fromCharCode(...a)).replaceAll("+", "-").replaceAll(
    "/",
    "_",
  ).replace(/=+$/, "");
}
const enc = new TextEncoder();
const body = [{ alg: "ES256", typ: "JWT", kid: credentials.APPLE_IAP_KEY_ID }, {
  iss: credentials.APPLE_IAP_ISSUER_ID,
  iat: now,
  exp: now + 180,
  aud: "appstoreconnect-v1",
  bid: "com.flightnudge.ios",
}].map((o) => b64(enc.encode(JSON.stringify(o)))).join(".");
const pk = await crypto.subtle.importKey(
  "pkcs8",
  Uint8Array.from(
    atob(
      credentials.APPLE_IAP_PRIVATE_KEY.replace(
        /-----(BEGIN|END) PRIVATE KEY-----|\s/g,
        "",
      ),
    ),
    (c) => c.charCodeAt(0),
  ),
  { name: "ECDSA", namedCurve: "P-256" },
  false,
  ["sign"],
);
const sig = await crypto.subtle.sign(
  { name: "ECDSA", hash: "SHA-256" },
  pk,
  enc.encode(body),
);
const r = await fetch(
  "https://api.storekit-sandbox.apple.com/inApps/v1/transactions/2999999999999999",
  {
    redirect: "error",
    headers: {
      Authorization: "Bearer " + body + "." + b64(new Uint8Array(sig)),
    },
  },
);
const code = (await r.json().catch(() => ({}))).errorCode;
console.log("Sandbox lookup of nonexistent transaction", r.status, code);
if (r.status !== 404 || code !== 4040010) Deno.exit(1);
