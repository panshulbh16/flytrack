// Air India (AI) e-ticket itineraries. Air India Express legs on the same ticket (IX) are accepted.
import { senderParser } from "../common.ts";

export default senderParser({
  id: "air-india",
  domains: ["airindia.com", "airindia.in"],
  markers: [/\bAir India\b/, /\bAI[ -]?\d{2,4}\b/],
  carriers: new Set(["AI", "IX"]),
});
