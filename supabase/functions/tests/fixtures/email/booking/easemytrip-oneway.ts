import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "easemytrip-oneway",
  from: "EaseMyTrip <noreply@easemytrip.com>",
  subject: "E-Ticket for Booking ID EMT100000001",
  text: `EaseMyTrip E-Ticket

Booking ID : EMT100000001
Booking Date : 27/11/2026
Airline PNR : Q4ZT6N

Flight Details
Air India Express | IX-2749 | 21/12/2026
Bengaluru (BLR) 05:30 | Varanasi (VNS) 08:05

Passenger Details
Ms Asha Example | Adult | Ticket No. Q4ZT6N

Fare Details
Base Fare 5,200 | Taxes 1,080 | Total 6,280
`,
  expect: {
    parser: "easemytrip",
    pnr: "Q4ZT6N",
    flights: [{ flight: "IX 2749", date: "2026-12-21", from: "BLR", to: "VNS" }],
  },
};
export default fixture;
