// Air India Express (IX) itineraries (dates as DD-Mon-YYYY).
import { senderParser } from "../common.ts";

export default senderParser({
  id: "air-india-express",
  domains: ["airindiaexpress.com", "airindiaexpress.in"],
  markers: [/\bAir India Express\b/i, /\bIX[ -]?\d{2,4}\b/],
  carriers: new Set(["IX", "AI"]),
});
