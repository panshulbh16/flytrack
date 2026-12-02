// SpiceJet (SG) itineraries, often sent as an HTML table only.
import { senderParser } from "../common.ts";

export default senderParser({
  id: "spicejet",
  domains: ["spicejet.com"],
  markers: [/\bSpiceJet\b/i, /\bSG[ -]?\d{2,4}\b/],
  carriers: new Set(["SG"]),
});
