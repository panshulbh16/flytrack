import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "singapore-airlines-multi",
  from: "Singapore Airlines <booking@singaporeair.com.sg>",
  subject: "Singapore Airlines Booking Confirmation - Booking reference 5XZQ8R",
  text: `Dear Ms Asha Example,

Thank you for booking with Singapore Airlines.

Booking reference: 5XZQ8R

FLIGHT DETAILS

Flight 1
SQ 423
Thu, 17 Dec 2026
Mumbai (BOM) 23:35 - Singapore (SIN) 07:35 +1
Economy Class (Q) - Airbus A350-900

Flight 2
SQ 231
Fri, 18 Dec 2026
Singapore (SIN) 09:25 - Sydney (SYD) 20:15
Economy Class (Q) - Airbus A380-800

Flight 3
SQ 232
Sat, 02 Jan 2027
Sydney (SYD) 11:00 - Singapore (SIN) 16:20
Economy Class (Q) - Boeing 777-300ER

PASSENGER
Ms Asha Example - KrisFlyer 0000000000

Manage your booking on singaporeair.com.
`,
  expect: {
    parser: "singapore-airlines",
    pnr: "5XZQ8R",
    flights: [
      { flight: "SQ 423", date: "2026-12-17", from: "BOM", to: "SIN" },
      { flight: "SQ 231", date: "2026-12-18", from: "SIN", to: "SYD" },
      { flight: "SQ 232", date: "2027-01-02", from: "SYD", to: "SIN" },
    ],
  },
};
export default fixture;
