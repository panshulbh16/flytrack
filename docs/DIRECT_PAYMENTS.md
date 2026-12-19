# FlightNudge direct payments

## Channels

The web page at `/pro/` sells prepaid access to an existing verified FlightNudge email account. The buyer chooses Razorpay Payment Links or Dodo Payments Checkout. Single Flight costs ₹99, one calendar month costs ₹399 and one calendar year costs ₹2,999. Web purchases do not auto-renew. An unassigned credit must be claimed on an eligible tracked flight via `single_flight_pass`.

The App Store and Play builds use StoreKit 2 and Google Play Billing respectively. The two stores manage subscription renewal. Both clients read the same server profile for web purchases. There are no external checkout links in either store build. Gift sales are disabled. Existing gift redemptions are separate.

## Sandbox

1. Use an isolated database and apply migrations through 62. Configure the web deployment's `share/config.js` with its own project URL and publishable key. Use an email template with a numeric OTP. Web sign-in sets `create_user=false`. Keep test and live credentials and databases separate.
2. Use the server-only values in `supabase/functions/.env.example` with `BILLING_ENV=sandbox` and `FLYTRACK_ENV=local` or `staging`. Keep all secrets outside version control. Each provider needs a separate webhook secret. Set `DODO_RETURN_URL` to the sandbox web page. Use fixed one-time, tax-inclusive INR products, with no selectable discounts or custom amount. Use a Razorpay test key. Configure both providers to use the correct merchant account.
3. Route Razorpay `payment_link.paid`, `refund.processed` and `payment.dispute.lost` to `/functions/v1/payment-webhook?provider=razorpay`. Route Dodo `payment.succeeded`, `refund.succeeded` and `dispute.lost` to `/functions/v1/payment-webhook?provider=dodo`. Preserve the raw request bytes and signature headers. Use a dedicated webhook endpoint per environment. Migration 58 keeps access active for partial refunds. Review matching receipts in the service-only pending_refund_reviews view. Record the review by setting reviewed_at on the corresponding payment_refund_reviews row. Only a cumulative full refund or lost dispute revokes the linked web pass.
4. Configure the Apple In-App Purchase issuer, key ID and PKCS8 signing key, and a dedicated Google Play verifier credential. Use a separate, stable 32-byte `PLAY_TOKEN_KEY` per environment to encrypt Google purchase tokens. Do not reuse the old vendor or publisher key. `sync-entitlement` returns store readiness from configuration. This signal alone does not establish valid store permissions.
5. Exercise all three amounts, failed payment, replay, refund before and after settlement, account isolation, restore and switching accounts. Validate both native stores on real test builds. A redirect alone never grants access. Inspect the ledger before retrying payment.

## Production cutover

Keep the release on the FlightNudge branch until approval. A merge to main publishes the website. The backend and the email Worker use separate, manual production workflows.

1. Inventory active subscribers and outstanding refunds before disabling the old endpoint. Migration 59 preserves the remaining profile expiry but cannot infer the original receipt. Preserve lifetime profiles. Review overlapping passes and gifts, legacy renewals and partial refund treatment before sales. Keep the previous backend release and a database backup available. Never export raw Play tokens into the handoff.
2. Check migration history first. Apply migration 59 only with rollout approval. It copies legacy expiries and activates single-flight access. Migration 56 queues pending Razorpay links from the previous 24 hours. Migration 57 records the start of each new timed web pass. A full refund removes unused time from that pass and moves later prepaid periods forward without changing their calendar terms. Historical starts are unknown and require manual review. Native receipts enter the queue on their next successful server verification. An existing Google receipt hash cannot be converted back to a purchase token. Keep the encrypted token key available until every stored token has been re-encrypted or removed.
3. Configure server secrets on the FlightNudge project only. Set `FLYTRACK_ENV=production` and `BILLING_ENV=live`. Keep all four sales switches false. Use live web credentials, three fixed INR product IDs, unique webhook secrets and the provider events above. Use independent Apple and Google verifier credentials. Keep the release signing and upload credentials separate.
4. Deploy the functions after the database. Confirm the live webhook registrations use the production project URL. Set Vault `project_url` and `cron_secret` to match the project and the function's `CRON_SECRET`. Schedule the service-only worker once as the database owner.

```sql
select cron.schedule('flightnudge-payment-checks', '* * * * *', 'select public.invoke_payment_checks()');
```

5. Coordinate the web release with the backend. Set `RAZORPAY_SALES_ENABLED`, `DODO_SALES_ENABLED`, `APPLE_SALES_ENABLED` and `GOOGLE_SALES_ENABLED` individually to `true` only when the corresponding channel is ready and authorized. Native switches control new offers in updated clients. They cannot stop purchases through an older installed app or stop store renewals. Manage those separately in the store consoles.

## Recovery and rollback

The scheduled worker checks up to six jobs per invocation. It leases work for five minutes. A paid web link leaves the queue when a grant is recorded. Missing Razorpay payments can also recover on account sync using the last five unresolved links within 24 hours. Dodo settlement and web refunds still require signed webhooks. Review overdue jobs and provider delivery failures without logging credentials or receipts.

Native polling is a fallback for known receipts. It checks subscriptions at expiry or within 12 hours while active, then every six hours for up to 30 days after expiry. Single-flight receipts are checked daily for up to 180 days. Direct store notifications and first purchases never submitted by a client are outside this coverage.

To pause sales, turn the affected sales switches off. Leave webhook handling, receipt verification and account access running. If the worker must stop, run `select cron.unschedule('flightnudge-payment-checks');` and retain the queue. Preserve payment records and refund tombstones during rollback. Do not restore a database snapshot over newer customer payments.

## India launch upgrade

Keep sales disabled during the change. Review missing 51–53 before 59. Apply 60–62 in order after 59. Version 60 meters searches and monthly tracking. Version 61 updates free features and Pro sharing. Version 62 snapshots the checkout amount so legacy ₹1,999 invoices still reconcile at the original price. Configure a distinct ₹2,999 Dodo product before enabling new annual sales. Preserve the old product for receipt history. Deploy the matching recovery and payment functions only after the schema is in place.

## Outstanding release decisions

On 18 December 2026 the production database contained migrations 54–58. Migrations 51–53 (email admission, push retry and invite attempts) and 59 remained pending. Review the older migrations separately before any general database push.

The three new functions return billing_disabled while BILLING_ENV is unset. FLYTRACK_ENV also remains unset. All four sales switches are off, both provider webhooks are disabled and the reconciliation schedule is pending. The existing sync-entitlement and revenuecat-webhook functions remain unchanged.

Apple verification credentials are configured on FlyTrack. On 18 December 2026 commit 5884635 published an informational /pro/ page only. Keep that page separate from the checkout in this branch until approval. Razorpay requires reviewer access for signed-in checkout. Obtain an approved review path for passwordless email login before enabling payments. Direct Razorpay delivery and iOS restore remain unverified. Signed builds still require distribution approval.
