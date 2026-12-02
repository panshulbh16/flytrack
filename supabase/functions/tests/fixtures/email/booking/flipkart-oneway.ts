import type { BookingFixture } from "./types.ts";

const fixture: BookingFixture = {
  name: "flipkart-oneway",
  from: "Flipkart Travel <no-reply@travel.flipkart.com>",
  subject: "Your flight from Pune to Jaipur is booked",
  text: `Hello Sam Sample,

Your flight ticket is booked. Have a great trip!

Flipkart Booking ID: FKFLT00000012345

Pune to Jaipur | Sunday, 20 Dec 2026
IndiGo | 6E 6484 | Economy
PNQ 13:45 - JAI 15:40 | 1h 55m | Non-stop
PNR: L3VB7Y

Passengers
Sam Sample (Adult)

Amount paid: Rs. 5,480
`,
  expect: {
    parser: "flipkart",
    pnr: "L3VB7Y",
    flights: [{ flight: "6E 6484", date: "2026-12-20", from: "PNQ", to: "JAI" }],
  },
};
export default fixture;
