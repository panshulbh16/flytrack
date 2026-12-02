import type { BookingFixture } from "./types.ts";

// A cancelled booking must never be added: the parser answers with a ticket that has no flights.
const fixture: BookingFixture = {
  name: "indigo-cancellation",
  from: "IndiGo <reservations@customer.goindigo.in>",
  subject: "Your IndiGo booking T6QW3N has been cancelled",
  text: `Dear Asha Example,

Your booking has been cancelled as requested.

PNR/Booking Reference: T6QW3N

Cancelled Flight(s)

Date            From (Terminal)     Departs   Flight Number     To (Terminal)       Arrives
12 Dec 2026     Delhi (DEL) T1      05:45     6E 2341           Mumbai (BOM) T2     08:00

Refund of INR 2,140 will be credited to the original mode of payment within 7 working days.
`,
  expect: { parser: "indigo", pnr: "T6QW3N", flights: [] },
};
export default fixture;
