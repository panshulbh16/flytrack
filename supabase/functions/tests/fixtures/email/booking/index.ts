// Every booking fixture of docs/LAUNCH_CORE_SPEC.md C.8 (24 here + gmail-forwarding-confirmation = 25).
import airIndiaConnectionIntl from "./air-india-connection-intl.ts";
import airIndiaExpressOneway from "./air-india-express-oneway.ts";
import airIndiaOneway from "./air-india-oneway.ts";
import akasaOneway from "./akasa-oneway.ts";
import appleMailForward from "./apple-mail-forward.ts";
import cleartripOneway from "./cleartrip-oneway.ts";
import easemytripOneway from "./easemytrip-oneway.ts";
import emiratesReturnIntl from "./emirates-return-intl.ts";
import flipkartOneway from "./flipkart-oneway.ts";
import goibiboRoundtrip from "./goibibo-roundtrip.ts";
import indigoCancellation from "./indigo-cancellation.ts";
import indigoGmailForward from "./indigo-gmail-forward.ts";
import indigoOneway from "./indigo-oneway.ts";
import indigoRoundtrip from "./indigo-roundtrip.ts";
import ixigoOneway from "./ixigo-oneway.ts";
import makemytripOneway from "./makemytrip-oneway.ts";
import makemytripRoundtripTwoAirlines from "./makemytrip-roundtrip-two-airlines.ts";
import newsletterNoFlight from "./newsletter-no-flight.ts";
import outlookForward from "./outlook-forward.ts";
import singaporeAirlinesMulti from "./singapore-airlines-multi.ts";
import spicejetHtmlOnly from "./spicejet-html-only.ts";
import spicejetOneway from "./spicejet-oneway.ts";
import vistaraOneway from "./vistara-oneway.ts";
import yatraConnection from "./yatra-connection.ts";
import type { BookingFixture } from "./types.ts";

export const BOOKING_FIXTURES: BookingFixture[] = [
  airIndiaConnectionIntl,
  airIndiaExpressOneway,
  airIndiaOneway,
  akasaOneway,
  appleMailForward,
  cleartripOneway,
  easemytripOneway,
  emiratesReturnIntl,
  flipkartOneway,
  goibiboRoundtrip,
  indigoCancellation,
  indigoGmailForward,
  indigoOneway,
  indigoRoundtrip,
  ixigoOneway,
  makemytripOneway,
  makemytripRoundtripTwoAirlines,
  newsletterNoFlight,
  outlookForward,
  singaporeAirlinesMulti,
  spicejetHtmlOnly,
  spicejetOneway,
  vistaraOneway,
  yatraConnection,
];
