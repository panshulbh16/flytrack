import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "air-india-connection-intl",
  from: "Air India <noreply@airindia.com>",
  subject: "Air India e-Ticket Itinerary / Receipt - PNR 3HVT9C",
  text: `Dear MR SAM SAMPLE,

Thank you for choosing Air India. Please find your e-ticket itinerary below.

Booking Reference (PNR): 3HVT9C
Ticket Number: 098-2400000002
Issued on: 26NOV2026

ITINERARY
---------------------------------------------------------------
Flight   Date        From                    To                      Dep    Arr
AI 804   20DEC2026   Bengaluru (BLR) T2      Delhi (DEL) T3          06:10  09:00
AI 111   20DEC2026   Delhi (DEL) T3          London (LHR) T2         13:15  17:45
---------------------------------------------------------------
Class: Economy (T)   Baggage: 2PC   Status: Confirmed

Please report at the check-in counter at least 3 hours before an international departure.
`,
  expect: {
    parser: "air-india",
    pnr: "3HVT9C",
    flights: [
      { flight: "AI 804", date: "2026-12-20", from: "BLR", to: "DEL" },
      { flight: "AI 111", date: "2026-12-20", from: "DEL", to: "LHR" },
    ],
  },
};
export default fixture;
