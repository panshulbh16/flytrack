import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "yatra-connection",
  from: "Yatra <ticketing@yatra.com>",
  subject: "Yatra Flight E-Ticket - Ref No. 2611260000001",
  text: `Yatra.com Flight E-Ticket

Yatra Reference Number: 2611260000001
Airline PNR: F7KD3X

Guwahati to Bengaluru via Kolkata - Tue, 29 Dec 2026

Flight      From            To              Departure            Arrival
6E 6344     GAU             CCU             29 Dec 2026 07:20    29 Dec 2026 08:35
6E 485      CCU             BLR             29 Dec 2026 10:15    29 Dec 2026 12:50

Layover in Kolkata: 1h 40m

Passenger
Mr Sam Sample - Adult

Total Amount: Rs 8,940
`,
  expect: {
    parser: "yatra",
    pnr: "F7KD3X",
    flights: [
      { flight: "6E 6344", date: "2026-12-29", from: "GAU", to: "CCU" },
      { flight: "6E 485", date: "2026-12-29", from: "CCU", to: "BLR" },
    ],
  },
};
export default fixture;
