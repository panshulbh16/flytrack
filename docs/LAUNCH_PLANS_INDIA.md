# FlightNudge India launch plans

Final product decision, 19 December 2026. Use this for launch pricing and the Free vs Pro split. Older pricing examples and historical tier tables are superseded.

| Plan | India price | Coverage |
| --- | --- | --- |
| Free | ₹0 | Five distinct live flight legs per calendar month |
| Pro monthly | ₹399 | All Pro features |
| Pro yearly | ₹2,999 | All Pro features. Saves ₹1,789 (37%) over 12 monthly payments |
| Single Flight Pass | ₹99 once | Pro for one selected flight leg. No renewal. Each connection needs its own pass |

## Free

- Five fresh searches per day across flight number, route and imports. Fresh cache hits do not use a search. Daily and monthly user limits reset at midnight IST. Removing a flight does not refund a slot.
- A one-time first-flight Pro trial for eligible flight features. The trial flight counts toward the monthly allowance.
- Departure, arrival, gate, delay, cancellation, diversion, baggage belt, fog and check-in alerts.
- Live Activity and Dynamic Island on compatible iPhones, Android live notifications and widgets.
- Booking imports from PDF, screenshots, boarding passes, calendar and Gmail. Automatic email forwarding after user setup, within the same quotas.
- Optional 24-hour sharing for one flight at a time, friend updates, leave reminders with a travel estimate, full personal flight stats and history.

## Pro

- All Free features, no monthly tracking quota, a 300-active-flight safety cap and 30 daily search units. A route search can use two units.
- Priority polling, inbound aircraft tracking, late aircraft and plane change alerts, delay and arrival forecasts, gate predictions, connection assistance, airport trends, terminal maps, radar and TripIt sync.
- Monthly, yearly and existing lifetime Pro owners can share Pro with up to five family members at no extra cost. Invited members cannot re-share. A single-flight purchase does not include family Pro.

## Release handoff

- Apply the two launch migrations as 60 and 61 after the security and billing migrations. Migration 62 preserves the original price of earlier web checkouts and changes new yearly checkouts to ₹2,999.
- Verify India prices and purchase recovery with StoreKit and Google Play Billing. Razorpay and Dodo handle web payments. Keep sales disabled until verification and approval.
- Redeem flightnudge_single_flight only against the chosen tracked flight. Honor existing legacy access through its original expiry.
- Webhook delivery with 10-minute backup polling in critical windows is a simulation candidate. It has not been rolled out. Live data freshness and operating costs still need production measurement.
