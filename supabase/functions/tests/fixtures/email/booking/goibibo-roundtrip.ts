import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "goibibo-roundtrip",
  from: "Goibibo <noreply@goibibo.com>",
  subject: "Flight e-ticket - Booking ID GOFLD00000ABCDE",
  text: `Goibibo Flight E-Ticket

Booking ID: GOFLD00000ABCDE
Booking Date: 26 Nov 2026

Onward: Lucknow - Mumbai, 23 Dec 2026
Akasa Air QP 1525
LKO 16:40 | BOM 19:05
PNR: Z8HR5C

Return: Mumbai - Lucknow, 30 Dec 2026
Akasa Air QP 1526
BOM 13:10 | LKO 15:25
PNR: Z8HR5C

Passenger Details
1. Asha Example, Adult
2. Sam Sample, Adult

Total Paid: INR 18,960
`,
  expect: {
    parser: "goibibo",
    pnr: "Z8HR5C",
    flights: [
      { flight: "QP 1525", date: "2026-12-23", from: "LKO", to: "BOM" },
      { flight: "QP 1526", date: "2026-12-30", from: "BOM", to: "LKO" },
    ],
  },
};
export default fixture;
