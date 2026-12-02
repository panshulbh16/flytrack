import type { BookingFixture } from "./types.ts";

// An old Vistara e-ticket (sender domain from before the merger), kept in an inbox and forwarded later.
const fixture: BookingFixture = {
  name: "vistara-oneway",
  from: "Vistara <no-reply@airvistara.com>",
  subject: "Your Vistara e-ticket | Booking Reference V5JN2T",
  text: `Dear Ms. Asha Example,

Greetings from Vistara. Your e-ticket is attached and your itinerary is below.

Booking Reference: V5JN2T
Date of Issue: 20 Nov 2026

Flight        Date           Departure                 Arrival
UK 955        15 Dec 2026    Delhi (DEL) 20:20 T3      Mumbai (BOM) 22:35 T2

Cabin: Premium Economy     Fare type: Standard     Baggage: 20 kg

We look forward to welcoming you on board.
`,
  expect: {
    parser: "vistara",
    pnr: "V5JN2T",
    flights: [{ flight: "UK 955", date: "2026-12-15", from: "DEL", to: "BOM" }],
  },
};
export default fixture;
