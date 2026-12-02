import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "akasa-oneway",
  from: "Akasa Air <noreply@akasaair.com>",
  subject: "Your Akasa Air booking is confirmed | PNR P2NW7H",
  text: `Hi Asha,

It's your sky. Your Akasa Air booking is confirmed.

PNR: P2NW7H
Booked on: 30 Nov 2026

Mumbai to Ahmedabad
Tue, 22 Dec 2026
QP 1107
BOM 07:05  →  AMD 08:20
Terminal 1 · Non-stop · 1h 15m

Travellers
Ms Asha Example · Seat 3C · Cafe Akasa meal

Amount paid: INR 3,240

Check in online from 48 hours until 60 minutes before departure.
`,
  expect: {
    parser: "akasa",
    pnr: "P2NW7H",
    flights: [{ flight: "QP 1107", date: "2026-12-22", from: "BOM", to: "AMD" }],
  },
};
export default fixture;
