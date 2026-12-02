import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "indigo-roundtrip",
  from: "IndiGo <reservations@customer.goindigo.in>",
  subject: "Your IndiGo Itinerary - M4RD8K",
  text: `Dear Sam Sample,

Your IndiGo booking is confirmed. Please find your itinerary below.

PNR/Booking Reference: M4RD8K
Date of Booking: 30 Nov 2026 08:15 hrs

IndiGo Flight(s)

Date            From (Terminal)        Departs   Flight Number   To (Terminal)          Arrives
19 Dec 2026     Bengaluru (BLR) T1     06:20     6E 532          Kolkata (CCU)          08:55
27 Dec 2026     Kolkata (CCU)          21:10     6E 6117         Bengaluru (BLR) T1     23:50

Passenger(s)
1. Mr Sam Sample        Seat 7A / 9F
2. Ms Asha Example      Seat 7B / 9E

Total Fare             INR 21,884

Baggage: 15 kg check-in, 7 kg cabin per passenger.
`,
  expect: {
    parser: "indigo",
    pnr: "M4RD8K",
    flights: [
      { flight: "6E 532", date: "2026-12-19", from: "BLR", to: "CCU" },
      { flight: "6E 6117", date: "2026-12-27", from: "CCU", to: "BLR" },
    ],
  },
};
export default fixture;
