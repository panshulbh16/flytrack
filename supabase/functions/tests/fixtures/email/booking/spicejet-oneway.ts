import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "spicejet-oneway",
  from: "SpiceJet <itinerary@spicejet.com>",
  subject: "SpiceJet Booking PNR D7YH3Q - 16 Dec 2026 - Delhi to Srinagar",
  text: `SpiceJet Itinerary

PNR Number : D7YH3Q
Status : Confirmed
Booking Date : Sat, 28 Nov 2026

Passenger Information
MR SAM SAMPLE

Flight Information
Date              Flight No    Departing                Arriving
Wed, 16 Dec 26    SG 160       Delhi (DEL) 11:25        Srinagar (SXR) 13:00

Fare Details
Base Fare        4,150.00
Fuel Charge      650.00
Total            5,899.00 INR

Check-in counters close 60 minutes prior to departure.
`,
  expect: {
    parser: "spicejet",
    pnr: "D7YH3Q",
    flights: [{ flight: "SG 160", date: "2026-12-16", from: "DEL", to: "SXR" }],
  },
};
export default fixture;
