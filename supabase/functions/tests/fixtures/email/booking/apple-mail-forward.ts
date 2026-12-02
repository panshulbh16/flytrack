import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "apple-mail-forward",
  from: "Sam Sample <sam@example.com>",
  subject: "Fwd: Your Akasa Air booking is confirmed | PNR N6TQ4J",
  text: `

Sent from my iPhone

Begin forwarded message:

From: Akasa Air <noreply@akasaair.com>
Subject: Your Akasa Air booking is confirmed | PNR N6TQ4J
Date: 1 December 2026 at 6:42:10 PM IST
To: sam@example.com

Hi Sam,

It's your sky. Your Akasa Air booking is confirmed.

PNR: N6TQ4J
Booked on: 01 Dec 2026

Bengaluru to Pune
Thu, 24 Dec 2026
QP 1312
BLR 18:30  →  PNQ 20:05
Terminal 1 · Non-stop · 1h 35m

Travellers
Mr Sam Sample · Seat 11F

Amount paid: INR 4,115
`,
  expect: {
    parser: "akasa",
    pnr: "N6TQ4J",
    flights: [{ flight: "QP 1312", date: "2026-12-24", from: "BLR", to: "PNQ" }],
  },
};
export default fixture;
