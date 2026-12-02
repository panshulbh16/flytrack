import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "air-india-oneway",
  from: "Air India <noreply@airindia.com>",
  subject: "Air India e-Ticket Itinerary / Receipt - PNR 7LMQ2Z",
  text: `Dear MS ASHA EXAMPLE,

Thank you for choosing Air India. Please find your e-ticket itinerary below.

Booking Reference (PNR): 7LMQ2Z
Ticket Number: 098-2400000001
Issued on: 29NOV2026

ITINERARY
---------------------------------------------------------------
Flight   Date        From                To                  Dep    Arr
AI 2927  14DEC2026   Delhi (DEL) T3      Mumbai (BOM) T2     10:00  12:15
---------------------------------------------------------------
Class: Economy (U)   Baggage: 15K   Status: Confirmed

Please report at the check-in counter at least 2 hours before a domestic departure.
`,
  expect: {
    parser: "air-india",
    pnr: "7LMQ2Z",
    flights: [{ flight: "AI 2927", date: "2026-12-14", from: "DEL", to: "BOM" }],
  },
};
export default fixture;
