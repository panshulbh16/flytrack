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
- Family flight links, friend updates, smart airport cab reminders with fog and rush-hour adjustments, full personal flight stats and history.

## Pro

- All Free features, no monthly tracking quota, a 300-active-flight safety cap and 30 daily search units for signed-in users. A route search can use two units.
- Priority polling, inbound aircraft tracking, late aircraft and plane change alerts, delay and arrival forecasts, gate predictions, connection assistance, airport trends, terminal maps, radar and TripIt sync.
- Monthly, yearly and existing lifetime Pro owners can share Pro with up to five family members at no extra cost. Invited members cannot re-share. A single-flight purchase does not include family Pro.

## Release handoff

- Keep push, merge and production deployment on hold while the security work is in progress. Reconcile migrations 51 and 52 with the security branch before release.
- Website pricing and India reference prices in both apps are updated locally. Live offers use store prices through RevenueCat. Verify the India storefront prices for flightnudge_pro_monthly and flightnudge_pro_yearly and test sandbox receipts. Web checkout is still marked coming soon.
- The existing flightnudge_trip_pass grants seven days of account-wide Pro. It is not the selected-flight entitlement. Keep historical purchases valid and implement a separate single-flight purchase and redemption flow before selling it as such.
- Webhook delivery with 10-minute backup polling in critical windows is a simulation candidate. It has not been rolled out. Live data freshness and operating costs still need production measurement.
