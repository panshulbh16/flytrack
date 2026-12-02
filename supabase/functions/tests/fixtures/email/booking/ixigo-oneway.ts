import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "ixigo-oneway",
  from: "ixigo <noreply@ixigo.com>",
  subject: "Booking confirmed: Kolkata to Bagdogra on 11 Jan",
  text: `Your trip is confirmed!

ixigo Trip ID: IF26120000001
Airline PNR: B5MX9K

SpiceJet SG 3451
Mon, 11 Jan 2027
CCU 09:15 → IXB 10:30
Economy · Non-stop · 1h 15m

Traveller
Mr Sam Sample

Paid: INR 2,899
ixigo assured: free cancellation is not included in this fare.
`,
  expect: {
    parser: "ixigo",
    pnr: "B5MX9K",
    flights: [{ flight: "SG 3451", date: "2027-01-11", from: "CCU", to: "IXB" }],
  },
};
export default fixture;
