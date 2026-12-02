import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "indigo-oneway",
  from: "IndiGo <reservations@customer.goindigo.in>",
  subject: "Your IndiGo Itinerary - T6QW3N",
  text: `Dear Asha Example,

Thank you for choosing IndiGo. Your booking is confirmed.

PNR/Booking Reference: T6QW3N
Booking Status: Confirmed
Date of Booking: 28 Nov 2026 19:42 hrs

IndiGo Flight(s)

Date            From (Terminal)     Departs   Flight Number     To (Terminal)       Arrives
12 Dec 2026     Delhi (DEL) T1      05:45     6E 2341           Mumbai (BOM) T2     08:00

Passenger(s)
1. Ms Asha Example      Seat 14C      Add-ons: 6E Eats, Fast Forward

Fare Summary
Airfare Charges        INR 4,512
Taxes and Fees         INR 1,130
Total Fare             INR 5,642

Web check-in opens 48 hours and closes 60 minutes before departure.
This is a system generated email. Please do not reply.
`,
  expect: {
    parser: "indigo",
    pnr: "T6QW3N",
    flights: [{ flight: "6E 2341", date: "2026-12-12", from: "DEL", to: "BOM" }],
  },
};
export default fixture;
