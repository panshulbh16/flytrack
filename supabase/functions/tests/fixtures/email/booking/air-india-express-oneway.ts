import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "air-india-express-oneway",
  from: "Air India Express <no-reply@airindiaexpress.com>",
  subject: "Air India Express - Itinerary for PNR K8PZ4D",
  text: `Air India Express
Booking Confirmation

PNR: K8PZ4D
Booking Date: 27-Nov-2026
Booking Status: CONFIRMED

Guest Details
1. SAM SAMPLE (Adult)

Flight Details
Flight No   Sector                                   Departure              Arrival
IX 1132     Kochi (COK) - Dubai (DXB) T2             18-Dec-2026 09:40      18-Dec-2026 12:35

Baggage Allowance: Check-in 30 kg, Hand baggage 7 kg
Meal: Gourmair pre-booked

Payment Details
Base Fare   INR 9,800
Taxes       INR 3,145
Total       INR 12,945
`,
  expect: {
    parser: "air-india-express",
    pnr: "K8PZ4D",
    flights: [{ flight: "IX 1132", date: "2026-12-18", from: "COK", to: "DXB" }],
  },
};
export default fixture;
