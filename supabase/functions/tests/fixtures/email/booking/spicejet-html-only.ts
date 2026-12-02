import type { BookingFixture } from "./types.ts";

// No plain-text part at all: the itinerary is an HTML table.
const fixture: BookingFixture = {
  name: "spicejet-html-only",
  from: "SpiceJet <itinerary@spicejet.com>",
  subject: "SpiceJet Booking PNR R3CK8M",
  text: "",
  html: `<html><head><title>SpiceJet Itinerary</title><style>td{font-family:Arial;font-size:12px}</style></head>
<body>
<table width="640" cellpadding="4" cellspacing="0">
  <tr><td colspan="4"><img src="https://img.example.test/sg.png" alt="SpiceJet"></td></tr>
  <tr><td><b>PNR Number</b></td><td>R3CK8M</td><td><b>Status</b></td><td>Confirmed</td></tr>
  <tr><td><b>Booking Date</b></td><td colspan="3">Mon, 30 Nov 2026</td></tr>
</table>
<table width="640" cellpadding="4" cellspacing="0" border="1">
  <tr bgcolor="#d71920"><th>Date</th><th>Flight No</th><th>Departing</th><th>Arriving</th></tr>
  <tr>
    <td>Sat, 09 Jan 27</td>
    <td>SG&nbsp;8169</td>
    <td>Mumbai (BOM)<br>06:55 hrs, Terminal 1</td>
    <td>Delhi (DEL)<br>09:10 hrs, Terminal 1D</td>
  </tr>
</table>
<table width="640" cellpadding="4">
  <tr><td><b>Passenger</b></td><td>MS ASHA EXAMPLE</td><td>Seat 12A</td></tr>
  <tr><td colspan="3">Total fare paid 6,420.00 INR. Carry a valid photo ID.</td></tr>
</table>
</body></html>`,
  expect: {
    parser: "spicejet",
    pnr: "R3CK8M",
    flights: [{ flight: "SG 8169", date: "2027-01-09", from: "BOM", to: "DEL" }],
  },
};
export default fixture;
