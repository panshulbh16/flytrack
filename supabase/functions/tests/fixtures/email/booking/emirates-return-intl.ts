import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "emirates-return-intl",
  from: "Emirates <do-not-reply@emirates.email>",
  subject: "Your e-ticket receipt and itinerary - Booking reference EKQ7M3",
  text: `Thank you for choosing Emirates

Booking reference: EKQ7M3
Passenger: Mr Sam Sample
Ticket number: 176 2400000003
Issued: 25 November 2026

Your itinerary

Flight EK 501
Departure: Mumbai (BOM), Terminal 2 - Saturday, December 19, 2026 04:35
Arrival: Dubai (DXB), Terminal 3 - Saturday, December 19, 2026 06:15
Class: Economy Saver   Baggage: 30kg

Flight EK 500
Departure: Dubai (DXB), Terminal 3 - Monday, January 4, 2027 22:20
Arrival: Mumbai (BOM), Terminal 2 - Tuesday, January 5, 2027 02:50
Class: Economy Saver   Baggage: 30kg

Online check-in opens 48 hours before departure.
`,
  expect: {
    parser: "emirates",
    pnr: "EKQ7M3",
    flights: [
      { flight: "EK 501", date: "2026-12-19", from: "BOM", to: "DXB" },
      { flight: "EK 500", date: "2027-01-04", from: "DXB", to: "BOM" },
    ],
  },
};
export default fixture;
