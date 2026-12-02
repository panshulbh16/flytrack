import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "makemytrip-oneway",
  from: "MakeMyTrip <noreply@makemytrip.com>",
  subject: "Booking Confirmed - Delhi to Bengaluru | Booking ID NF2A4C6E8G1",
  text: `Your flight booking is confirmed!

Booking ID: NF2A4C6E8G1
Booked on 29 Nov 2026

DEPARTURE · Delhi → Bengaluru · Mon, 14 Dec 2026
IndiGo · 6E 2173
08:10 · DEL · Indira Gandhi International Airport, Terminal 1
2h 50m · Non stop
11:00 · BLR · Kempegowda International Airport, Terminal 1
Airline PNR: J6QT2W

Traveller: Mr Sam Sample (Adult)

Total amount paid: INR 6,318
`,
  expect: {
    parser: "makemytrip",
    pnr: "J6QT2W",
    flights: [{ flight: "6E 2173", date: "2026-12-14", from: "DEL", to: "BLR" }],
  },
};
export default fixture;
