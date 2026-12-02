import type { BookingFixture } from "./types.ts";

// Two airlines, so two airline PNRs: the ticket's single PNR stays empty (existing singlePnr rule).
const fixture: BookingFixture = {
  name: "makemytrip-roundtrip-two-airlines",
  from: "MakeMyTrip <noreply@makemytrip.com>",
  subject: "Booking Confirmed - Bengaluru to Goa | Booking ID NF7B2C4D9E1",
  text: "",
  html: `<html><head><meta charset="utf-8"><style>.hdr{font-weight:bold}.muted{color:#9b9b9b}</style></head>
<body>
<div class="mmt">
  <table cellspacing="0" cellpadding="0">
    <tr><td class="hdr">Booking ID: NF7B2C4D9E1</td><td class="muted">Booked on 24 Nov 2026</td></tr>
  </table>
  <h2>Your flight booking is confirmed!</h2>
  <table>
    <tr><td colspan="4" class="hdr">DEPARTURE &middot; Bengaluru &rarr; Goa &middot; Sat, 12 Dec 2026</td></tr>
    <tr>
      <td>Akasa Air<br><span class="muted">QP 1342</span></td>
      <td><b>06:10</b><br>BLR<br>Kempegowda International Airport, Terminal 1</td>
      <td class="muted">1h 25m<br>Non stop</td>
      <td><b>07:35</b><br>GOX<br>Manohar International Airport, Mopa</td>
    </tr>
    <tr><td>Airline PNR</td><td colspan="3"><b>K4TZ8P</b></td></tr>
  </table>
  <table>
    <tr><td colspan="4" class="hdr">RETURN &middot; Goa &rarr; Bengaluru &middot; Wed, 16 Dec 2026</td></tr>
    <tr>
      <td>IndiGo<br><span class="muted">6E 6814</span></td>
      <td><b>19:50</b><br>GOI<br>Dabolim Airport</td>
      <td class="muted">1h 15m<br>Non stop</td>
      <td><b>21:05</b><br>BLR<br>Kempegowda International Airport, Terminal 1</td>
    </tr>
    <tr><td>Airline PNR</td><td colspan="3"><b>H2MW9C</b></td></tr>
  </table>
  <table>
    <tr><th>Traveller</th><th>Type</th></tr>
    <tr><td>Ms Asha Example</td><td>Adult</td></tr>
  </table>
  <p class="muted">Total amount paid: &#x20B9; 9,214.</p>
</div>
</body></html>`,
  expect: {
    parser: "makemytrip",
    pnr: null,
    flights: [
      { flight: "QP 1342", date: "2026-12-12", from: "BLR", to: "GOX" },
      { flight: "6E 6814", date: "2026-12-16", from: "GOI", to: "BLR" },
    ],
  },
};
export default fixture;
