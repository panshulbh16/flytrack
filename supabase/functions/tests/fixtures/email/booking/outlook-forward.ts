import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "outlook-forward",
  from: "Asha Example <asha@example.com>",
  subject: "FW: Air India e-Ticket Itinerary / Receipt - PNR 6RWC2P",
  text: `FYI, please add this to the travel sheet.

________________________________
From: Air India <noreply@airindia.com>
Sent: Monday, November 30, 2026 4:18 PM
To: Asha Example <asha@example.com>
Subject: Air India e-Ticket Itinerary / Receipt - PNR 6RWC2P

Dear MS ASHA EXAMPLE,

Thank you for choosing Air India. Please find your e-ticket itinerary below.

Booking Reference (PNR): 6RWC2P
Ticket Number: 098-2400000004

ITINERARY
---------------------------------------------------------------
Flight   Date        From                To                    Dep    Arr
AI 2422  08JAN2027   Mumbai (BOM) T2     Hyderabad (HYD)       15:40  17:10
---------------------------------------------------------------
Class: Economy (S)   Baggage: 15K   Status: Confirmed
`,
  expect: {
    parser: "air-india",
    pnr: "6RWC2P",
    flights: [{ flight: "AI 2422", date: "2027-01-08", from: "BOM", to: "HYD" }],
  },
};
export default fixture;
