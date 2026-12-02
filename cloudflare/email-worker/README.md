# Airbourne email worker

A Cloudflare Email Worker that receives booking emails forwarded to
`trips+<token>@in.airbourne.voylark.com` and passes them, signed, to the Supabase Edge Function
`inbound-email`. Contract: `docs/LAUNCH_CORE_SPEC.md`, sections C.2 to C.4.

```
Gmail / Mail app ──forward──▶ Cloudflare Email Routing (in.airbourne.voylark.com, catch-all)
                                   │
                                   ▼
                     Worker "airbourne-email" (this folder)
                       1. recipient must be trips+<token>@in.airbourne.voylark.com, else reject
                       2. over 5 MB → reject with a friendly reason
                       3. bounces (empty sender, mailer-daemon, postmaster) → dropped silently
                       4. parse with postal-mime, cap text / HTML / PDFs
                       5. POST JSON + HMAC signature → inbound-email (retries after 1 s and 4 s)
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
| `wrangler.toml` | Worker name `airbourne-email`, the three plain variables |
| `src/index.js` | The `email()` handler; wires postal-mime and `fetch` into `handleEmail` |
| `src/lib.js` | Everything else, pure and tested: recipient check, caps, payload, signature, retries |
| `test/*.test.js` | Node's built-in test runner, no network |

## Settings

| Name | Kind | Value |
|---|---|---|
| `INBOUND_DOMAIN` | variable (`wrangler.toml`) | `in.airbourne.voylark.com` |
| `INBOUND_URL` | variable (`wrangler.toml`) | `https://<project-ref>.supabase.co/functions/v1/inbound-email`; replace `<project-ref>` |
| `MAX_RAW_BYTES` | variable (`wrangler.toml`) | `5242880` (5 MiB) |
| `INBOUND_EMAIL_SECRET` | **secret** (`wrangler secret put`) | the same value as the Supabase secret of the same name |

While `INBOUND_URL` still contains the placeholder, or the secret is missing, the worker refuses every
email with "Temporary problem. Please forward the email again in a few minutes." so nothing is lost
silently.

## Run the tests

```sh
cd cloudflare/email-worker
npm ci
npm test
```

Node 22.12 or newer. CI runs the same two commands (`.github/workflows/backend-tests.yml`, job `email-worker`).

## Deploy (owner, once)

You need the Cloudflare account that holds `voylark.com` (Workers Paid is already active) and the Supabase
project.

1. **Choose the shared secret.** One long random value, used in both places:

   ```sh
   openssl rand -hex 32
   ```

2. **Set it in Supabase** (if it is not set already; Postmark used the same name):

   ```sh
   supabase secrets set INBOUND_EMAIL_SECRET=<the value>
   ```

   Then apply migration 45 and deploy `inbound-email` and `parse-ticket` (see `docs/DEPLOYMENT.md`).

3. **Fill in the function URL.** In `wrangler.toml` replace `<project-ref>` in `INBOUND_URL` with the
   project reference (Supabase → Project Settings → General → Reference ID). Example:
   `https://abcdefghijklmnopqrst.supabase.co/functions/v1/inbound-email`.

4. **Log in and deploy the worker:**

   ```sh
   cd cloudflare/email-worker
   npm ci
   npx wrangler login
   npx wrangler deploy
   npx wrangler secret put INBOUND_EMAIL_SECRET     # paste the value from step 1
   ```

   `wrangler deploy --dry-run --outdir dist` (`npm run dry-run`) builds without uploading, if you want to
   check first.

5. **Turn on Email Routing for the subdomain only.** Cloudflare dashboard → `voylark.com` → **Email** →
   **Email Routing**.
   - If Email Routing has never been enabled on the zone, the wizard offers to add MX records for
     `voylark.com` itself. **Do not accept that** if `hello@voylark.com` is hosted somewhere else: it would
     move that mailbox. Skip/cancel the wizard and go to **Settings**.
   - **Settings → Subdomains → Add subdomain**: `in.airbourne` (so the full name is
     `in.airbourne.voylark.com`). Let Cloudflare add **its** records for that name only. They should be:

     | Type | Name | Content | Priority | Proxy |
     |---|---|---|---|---|
     | MX | `in.airbourne` | `route1.mx.cloudflare.net` | as proposed | DNS only |
     | MX | `in.airbourne` | `route2.mx.cloudflare.net` | as proposed | DNS only |
     | MX | `in.airbourne` | `route3.mx.cloudflare.net` | as proposed | DNS only |
     | TXT | `in.airbourne` | `v=spf1 include:_spf.mx.cloudflare.net ~all` | | |

     Use exactly what the dashboard proposes if it differs from this table.
   - **Do not change the MX records of `voylark.com` itself.** Afterwards, check them under DNS → Records:
     they must be the same as before.

6. **Route the subdomain to the worker.** First write down what **Routing rules → Catch-all address** does
   today (action and destination). Then:
   - **If the catch-all is disabled, or already drops / rejects mail:** Catch-all address → Edit → Action
     **Send to a Worker** → Destination `airbourne-email` → Save, and make sure it is **enabled**.
   - **If the catch-all forwards mail somewhere today (for example every `*@voylark.com` to your own
     inbox): do not repoint it.** The catch-all covers the whole zone, and the worker refuses every address
     that is not `trips+<token>@in.airbourne.voylark.com` with "Unknown address", so that mail would start
     bouncing. Instead, if Email Routing → **Settings** offers **Subaddressing**, turn it on and add a
     **custom address** `trips@in.airbourne.voylark.com` → **Send to a Worker** → `airbourne-email`
     (with subaddressing on, `trips+<token>@…` matches that rule). If subaddressing is not offered, stop and
     decide first: moving the catch-all to the worker ends the old catch-all forwarding.
   - Keep existing custom address rules (for example `hello@`) as they are; specific rules win over the
     catch-all.

7. **Check.**
   - `dig MX in.airbourne.voylark.com +short` shows the three `route*.mx.cloudflare.net` hosts.
   - `dig MX voylark.com +short` shows the same hosts as before step 5.
   - Send a test mail to `hello@voylark.com` and check it still arrives.
   - In the app (a Pro test account), open the forwarding screen, copy the address and forward a booking
     email to it. It appears under "Recent imports" within a minute.
   - Send a mail to `nobody@in.airbourne.voylark.com`: it bounces with "Unknown address".
   - `npx wrangler tail airbourne-email` shows one JSON line per email (`event`, `status`, sizes, a 6-character
     token reference). Tail is live only (nothing is stored), but Cloudflare adds the event itself to what it
     shows, including the envelope sender and recipient, so do not paste tail output into tickets or chats.
     The stored Workers Logs keep only our own line: `wrangler.toml` turns Cloudflare's invocation log off.
   - Add the address in Gmail → Settings → Forwarding and POP/IMAP → Add a forwarding address, then check
     that the "Gmail is waiting for you to confirm" card appears on the app's forwarding screen.

## Changing the secret later

Set the new value in both places, Supabase first, then the worker, within a few minutes of each other.
Emails that arrive in between are refused by the backend with 401, which the worker logs and drops (a retry
cannot help); ask the user to forward again if that matters.

```sh
supabase secrets set INBOUND_EMAIL_SECRET=<new>
npx wrangler secret put INBOUND_EMAIL_SECRET
```

## What the worker sends

`POST INBOUND_URL`, `content-type: application/json`, headers `x-inbound-source: cloudflare`,
`x-inbound-timestamp: <unix seconds>`, `x-inbound-signature: v1=<hex HMAC-SHA256(secret, timestamp + "." + body)>`.
Body (C.4):

```json
{ "v": 1, "to": "trips+abcdefghjk@in.airbourne.voylark.com", "token": "abcdefghjk",
  "envelope_from": "someone@example.com", "from": "Asha Example <someone@example.com>",
  "subject": "Fwd: Your booking", "message_id": "<…@mail.example.com>", "date": "2026-12-05T08:14:00Z",
  "text": "…", "html": "…", "truncated": false,
  "attachments": [ { "filename": "ticket.pdf", "content_type": "application/pdf", "content_base64": "…" } ],
  "attachments_dropped": 0 }
```

Caps: subject 500 characters, text 200,000, HTML 400,000 (`truncated: true` when cut); only PDFs, at most
3, at most 2,000,000 bytes each (the rest counted in `attachments_dropped`); if the JSON is still over
6,000,000 bytes, attachments are dropped largest first, then the HTML.

Answers from `inbound-email`: 2xx done; 429, 408, 5xx or a network error / 10 s timeout → retried after 1 s
and 4 s, and after the third failure the email is refused with "Temporary problem…" so the sender's mail
server tells the user; any other 4xx (400, 401, …) is logged with its status and dropped.
