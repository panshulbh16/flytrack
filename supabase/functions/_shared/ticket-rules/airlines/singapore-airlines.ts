// Singapore Airlines (SQ) booking confirmations. Scoot legs on the same booking (TR) are accepted.
import { senderParser } from "../common.ts";

export default senderParser({
  id: "singapore-airlines",
  domains: ["singaporeair.com", "singaporeair.com.sg"],
  markers: [/\bSingapore Airlines\b/i, /\bSQ[ -]?\d{2,4}\b/],
  carriers: new Set(["SQ", "TR"]),
});
