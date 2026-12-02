import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "cleartrip-oneway",
  from: "Cleartrip <no-reply@cleartrip.com>",
  subject: "Your flight ticket for Chennai to Delhi (Trip ID 26113000001)",
  text: `Hi Asha, your booking is confirmed.

Trip ID: 26113000001
Booked on: Mon, 30 Nov 2026

Chennai → New Delhi
Fri, 18 Dec 2026 · Non-stop · 2h 55m

Air India  AI 2832  Economy
MAA 06:00   Chennai International Airport, Terminal 1
DEL 08:55   Indira Gandhi International Airport, Terminal 3
Airline PNR: 9WJQ4F

Travellers
1. Ms Asha Example

You paid INR 7,104
`,
  expect: {
    parser: "cleartrip",
    pnr: "9WJQ4F",
    flights: [{ flight: "AI 2832", date: "2026-12-18", from: "MAA", to: "DEL" }],
  },
};
export default fixture;
