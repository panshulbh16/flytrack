import type { BookingFixture } from "./types.ts";

// Marketing: prices, dates and a promo code that looks like a flight number. Nothing may be found.
const fixture: BookingFixture = {
  name: "newsletter-no-flight",
  from: "SpiceJet Offers <offers@spicejet.com>",
  subject: "Year-end sale: fares from INR 1,999. Book by 15 Dec 2026",
  text: `Hello Sam,

The year-end sale is here. Fly more, pay less.

Delhi - Jaipur          from INR 1,999
Mumbai - Goa            from INR 2,499
Bengaluru - Kochi       from INR 2,199
Delhi - Dubai           from INR 9,999

Booking period: 01 Dec 2026 to 15 Dec 2026
Travel period: 10 Jan 2027 to 31 Mar 2027

Use code SG500 on flights booked before 15 Dec 2026 and save INR 500.
Earn 2X points on every booking made in the app.

Fares are one way, all inclusive and subject to availability. Cancellation charges apply.
You are receiving this email because you subscribed to offers. Unsubscribe any time.
`,
  expect: { parser: null, pnr: null, flights: [] },
};
export default fixture;
