// Vistara (UK) e-tickets from before the merger into Air India (sender airvistara.com); still found in inboxes.
import { senderParser } from "../common.ts";

export default senderParser({
  id: "vistara",
  domains: ["airvistara.com"],
  markers: [/\bVistara\b/i, /\bUK[ -]?\d{2,4}\b/],
  carriers: new Set(["UK", "AI"]),
});
