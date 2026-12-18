# FlightNudge email worker

A Cloudflare Email Worker that receives booking emails forwarded to
`trips+<token>@in.flightnudge.com` and passes them, signed, to the Supabase Edge Function
`inbound-email`. Contract: `docs/LAUNCH_CORE_SPEC.md`, sections C.2 to C.4.

```
Gmail / Mail app ──forward──▶ Cloudflare Email Routing (in.flightnudge.com, catch-all)
                                   │
                                   ▼
                     Worker "flightnudge-email" (this folder)
                       1. recipient must be trips+<token>@in.flightnudge.com, else reject
                       2. over 5 MB → reject with a friendly reason
                       3. bounces (empty sender, mailer-daemon, postmaster) → dropped silently
                       4. parse once; verify Cloudflare's first raw authentication result + unique From
                       5. cap text / HTML / PDFs; POST sender proof + JSON + HMAC signature → inbound-email (retries after 1 s and 4 s)
                                   │
                                   ▼
                     Supabase inbound-email → rule parsers → search and track
```

The worker stores nothing. It logs only the outcome, the HTTP status, sizes and the first 6 hex characters of
the SHA-256 of the token: never an address, a subject or a body. Cloudflare's own invocation log (which would
record the envelope sender and recipient) is switched off in `wrangler.toml` (`invocation_logs = false`).

## Files

| File | What it is |
|---|---|
| `wrangler.toml` | Worker name `flightnudge-email`, the three plain variables |
| `src/index.js` | The `email()` handler; wires postal-mime and `fetch` into `handleEmail` |
| `src/lib.js` | Everything else, pure and tested: recipient check, caps, payload, signature, retries |
| `test/*.test.js` | Node's built-in test runner, no network |

## Settings

| Name | Kind | Value |
|---|---|---|
| `INBOUND_DOMAIN` | variable (`wrangler.toml`) | `in.flightnudge.com` |
| `INBOUND_URL` | variable (`wrangler.toml`) | `https://<project-ref>.supabase.co/functions/v1/inbound-email`; replace `<project-ref>` |
| `MAX_RAW_BYTES` | variable (`wrangler.toml`) | `5242880` (5 MiB) |
| `INBOUND_EMAIL_WORKER_SIGNING_SECRET` | **secret** (`wrangler secret put`) | the same value as the Supabase secret of the same name |

While `INBOUND_URL` contains the placeholder or the secret is missing, the worker throws a sanitized temporary error. Cloudflare returns a temporary SMTP response so the sending server can retry. `setReject()` is reserved for permanent policy failures.

## Run the tests

```sh
cd cloudflare/email-worker
npm ci
npm test
```

Node 22.12 or newer. CI runs the same two commands (`.github/workflows/backend-tests.yml`, job `email-worker`).

## Deploy (owner, once)

You need the Cloudflare account that holds `flightnudge.com` (Workers Paid is already active) and the Supabase
project.

1. **Choose a fresh dedicated signing secret.** Generate a new 256-bit value, used only by the receiving worker and backend, never a legacy Postmark/shared-secret credential:

   ```sh
   openssl rand -hex 32
   ```

2. **Set it in Supabase** (a new key, even if the legacy INBOUND_EMAIL_SECRET was configured):

   ```sh
   supabase secrets set INBOUND_EMAIL_WORKER_SIGNING_SECRET=<the value>
   ```

   Apply the pending additive migrations, including 51 and 52, before the corresponding new backend code. **For this sender-security upgrade, deploy the new worker first and verify its signed proof in staging; then deploy the enforcing `inbound-email` backend.** During the worker-first rollout, an older backend cannot verify the new dedicated key; 401/403 are deferred for SMTP redelivery until the enforcing backend is ready. An old worker cannot satisfy the enforcing backend. Plan this temporary pause in staging and verify recovery. Production deployment requires owner approval.

3. **Fill in the function URL.** In `wrangler.toml` replace `<project-ref>` in `INBOUND_URL` with the
   project reference (Supabase → Project Settings → General → Reference ID). Example:
   `https://abcdefghijklmnopqrst.supabase.co/functions/v1/inbound-email`.

4. **Log in and deploy the worker:**

   ```sh
   cd cloudflare/email-worker
   npm ci
   npx wrangler login
   npx wrangler deploy
   npx wrangler secret put INBOUND_EMAIL_WORKER_SIGNING_SECRET     # paste the value from step 1
   ```

   `wrangler deploy --dry-run --outdir dist` (`npm run dry-run`) builds without uploading, if you want to
   check first.

5. **Turn on Email Routing for the subdomain only.** Cloudflare dashboard → `flightnudge.com` → **Email** →
   **Email Routing**.
   - If Email Routing has never been enabled on the zone, the wizard offers to add MX records for
     `flightnudge.com` itself. **Do not accept that** if `hello@flightnudge.com` is hosted somewhere else: it would
     move that mailbox. Skip/cancel the wizard and go to **Settings**.
   - **Settings → Subdomains → Add subdomain**: `in` (so the full name is
     `in.flightnudge.com`). Let Cloudflare add **its** records for that name only. They should be:

     | Type | Name | Content | Priority | Proxy |
     |---|---|---|---|---|
     | MX | `in` | `route1.mx.cloudflare.net` | as proposed | DNS only |
     | MX | `in` | `route2.mx.cloudflare.net` | as proposed | DNS only |
     | MX | `in` | `route3.mx.cloudflare.net` | as proposed | DNS only |
     | TXT | `in` | `v=spf1 include:_spf.mx.cloudflare.net ~all` | | |

     Use exactly what the dashboard proposes if it differs from this table.
   - **Do not change the MX records of `flightnudge.com` itself.** Afterwards, check them under DNS → Records:
     they must be the same as before.

6. **Route the subdomain to the worker.** First write down what **Routing rules → Catch-all address** does
   today (action and destination). Then:
   - **If the catch-all is disabled, or already drops / rejects mail:** Catch-all address → Edit → Action
     **Send to a Worker** → Destination `flightnudge-email` → Save, and make sure it is **enabled**.
   - **If the catch-all forwards mail somewhere today (for example every `*@flightnudge.com` to your own
     inbox): do not repoint it.** The catch-all covers the whole zone, and the worker refuses every address
     that is not `trips+<token>@in.flightnudge.com` with "Unknown address", so that mail would start
     bouncing. Instead, if Email Routing → **Settings** offers **Subaddressing**, turn it on and add a
     **custom address** `trips@in.flightnudge.com` → **Send to a Worker** → `flightnudge-email`
     (with subaddressing on, `trips+<token>@…` matches that rule). If subaddressing is not offered, stop and
     decide first: moving the catch-all to the worker ends the old catch-all forwarding.
   - Keep existing custom address rules (for example `hello@`) as they are; specific rules win over the
     catch-all.

7. **Check.**
   - `dig MX in.flightnudge.com +short` shows the three `route*.mx.cloudflare.net` hosts.
   - `dig MX flightnudge.com +short` shows the same hosts as before step 5.
   - Send a test mail to `hello@flightnudge.com` and check it still arrives.
   - In the app (a Pro test account), open the forwarding screen, copy the address and forward a booking
     email to it. It appears under "Recent imports" within a minute.
   - Send a mail to `nobody@in.flightnudge.com`: it bounces with "Unknown address".
   - `npx wrangler tail flightnudge-email` shows one JSON line per email (`event`, `status`, sizes, a 6-character
     token reference). Tail is live only (nothing is stored), but Cloudflare adds the event itself to what it
     shows, including the envelope sender and recipient, so do not paste tail output into tickets or chats.
     The stored Workers Logs keep only our own line: `wrangler.toml` turns Cloudflare's invocation log off.
   - Add the address in Gmail → Settings → Forwarding and POP/IMAP → Add a forwarding address, then check
     that the "Gmail is waiting for you to confirm" card appears on the app's forwarding screen.

## Changing the secret later

After approval, preconfigure the dedicated key in the backend environment and worker secret store. Deploy the sender-attesting worker first, then the enforcing backend. During a key/receiver mismatch, 401/403 responses are retried and ultimately thrown as temporary SMTP failures instead of acknowledging or permanently rejecting the email. Verify recovery in staging; sender retry timing/retention depends on its mail service. Future key rotation still requires coordinated changes to both endpoints.

```sh
supabase secrets set INBOUND_EMAIL_WORKER_SIGNING_SECRET=<fresh-dedicated-hex-64-value>
npx wrangler secret put INBOUND_EMAIL_WORKER_SIGNING_SECRET
```

## What the worker sends

`POST INBOUND_URL`, `content-type: application/json`, headers `x-inbound-source: cloudflare`,
`x-inbound-timestamp: <unix seconds>`, `x-inbound-signature: v1=<hex HMAC-SHA256(secret, timestamp + "." + body)>`.
Body (C.4 plus sender-security amendment):

```json
{ "v": 1, "sender_auth": { "v": 1, "authserv_id": "mx.cloudflare.net", "from_domain": "example.com", "dmarc": "pass" },
  "sender_address": "someone@example.com", "to": "trips+abcdefghjk@in.flightnudge.com", "token": "abcdefghjk",
  "envelope_from": "someone@example.com", "from": "Asha Example <someone@example.com>",
  "subject": "Fwd: Your booking", "message_id": "<…@mail.example.com>", "date": "2026-12-05T08:14:00Z",
  "text": "…", "html": "…", "truncated": false,
  "attachments": [ { "filename": "ticket.pdf", "content_type": "application/pdf", "content_base64": "…" } ],
  "attachments_dropped": 0 }
```

Caps: subject 500 characters, text 200,000, HTML 400,000 (`truncated: true` when cut); only PDFs, at most
3, at most 2,000,000 bytes each (the rest counted in `attachments_dropped`); if the JSON is still over
6,000,000 bytes, attachments are dropped largest first, then the HTML.

Answers from `inbound-email`: 2xx done; 401/403 (credential/proof rollout mismatch), 429, 408, 5xx or a network error / 10 s timeout → retried after 1 s
and 4 s. After the third failure the handler throws, which preserves temporary SMTP redelivery instead of issuing a permanent rejection; any other 4xx (400, 404, …) is logged with its status and dropped.

## Sender-authentication trust boundary

Cloudflare must be the **receiving MX** for this worker's inbound domain. The shared `supabase/functions/_shared/sender-auth.js` helper consumes the ordered individual headers from `PostalMime.parse(message.raw)`. It reads only the first `Authentication-Results`, requires the exact receiving service `mx.cloudflare.net`, parses its RFC 8601 structure conservatively, and requires a single passing DMARC result for the unique actual From domain. If `header.from` is included it must match; the documented receiver-issued DMARC pass may omit that optional property. It never reads `message.headers.get("authentication-results")`, never searches later fields for a pass and never treats an unaligned SPF/DKIM pass as proof. Duplicate/ambiguous From fields, malformed proofs and wrong domains fail closed.

The worker derives `sender_auth`; it does not copy a client-supplied boolean or header. The proof and canonical mailbox `sender_address` are part of the HMAC-covered JSON body. The dedicated key must be 64 hex characters and must not equal the legacy adapter key. Canonical identity survives quoted comma/at-sign display names without treating display text as a mailbox. The backend requires both the valid worker signature/source and matching proof before any confirmation, quota claim or ticket import. Gmail confirmation still requires the exact `forwarding-noreply@google.com` address and an allowed Google URL. An authenticated forwarding user's outer From is checked; quoted airline text inside their forwarded booking is not treated as sender identity.

A failed DMARC policy result receives a permanent sender-authentication rejection. Missing/unparseable receiving-MX results, a mismatched receiver identifier or a temporary authentication error are deferred with an exception for SMTP retry. Unsupported or unusual mailbox/header syntax also fails closed: manually forward it from a normal authenticated mailbox rather than disabling verification.

**Legacy migration:** a shared-secret/Basic-auth Postmark or provider-neutral request authenticates the HTTP adapter but cannot attest the original SMTP sender. Such requests now return `403 sender_unverified` with no import/confirmation side effects. Postmark body decoding remains available behind a genuinely sender-attested receiving-MX adapter; raw legacy webhooks do not bypass the new boundary. Retain the existing default Cloudflare route. Do not restore unsafe legacy auto-imports as a rollback shortcut. Manual/on-device ticket import is unchanged.

Sources: [Cloudflare Workers email handler: Authentication results and SMTP errors](https://developers.cloudflare.com/email-service/api/route-emails/email-handler/) and [RFC 8601](https://www.rfc-editor.org/rfc/rfc8601.html). Verification relies on Cloudflare's documented receiving-MX boundary; this code does not independently verify DKIM signatures or trust arbitrary upstream Authentication-Results/ARC fields.
