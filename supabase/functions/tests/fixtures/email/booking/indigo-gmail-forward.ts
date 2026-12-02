import type { BookingFixture } from "./types.ts";

// Forwarded by hand from Gmail: the sender is the traveller, the airline is in the wrapper.
const fixture: BookingFixture = {
  name: "indigo-gmail-forward",
  from: "Asha Example <asha@example.com>",
  subject: "Fwd: Your IndiGo Itinerary - W9KX2B",
  text: `---------- Forwarded message ---------
From: IndiGo <reservations@customer.goindigo.in>
Date: Tue, 1 Dec 2026 at 10:31
Subject: Your IndiGo Itinerary - W9KX2B
To: <asha@example.com>

Dear Asha Example,

Your booking is confirmed.

PNR/Booking Reference: W9KX2B
Date of Booking: 01 Dec 2026 10:29 hrs

IndiGo Flight(s)

Date            From (Terminal)       Departs   Flight Number   To (Terminal)       Arrives
05 Jan 2027     Hyderabad (HYD)       17:35     6E 6203         Goa (GOX)           18:55

Passenger(s)
1. Ms Asha Example      Seat 22D

Total Fare             INR 3,907
`,
  expect: {
    parser: "indigo",
    pnr: "W9KX2B",
    flights: [{ flight: "6E 6203", date: "2027-01-05", from: "HYD", to: "GOX" }],
  },
};
export default fixture;
