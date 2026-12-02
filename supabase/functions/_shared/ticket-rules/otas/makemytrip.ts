// MakeMyTrip flight confirmations: a header per journey, an airline PNR per journey.
import { senderParser } from "../common.ts";

export default senderParser({
  id: "makemytrip",
  domains: ["makemytrip.com"],
  markers: [/\bMakeMyTrip\b/i],

});
