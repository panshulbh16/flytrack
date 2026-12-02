// IndiGo (6E) booking confirmations and itineraries.
import { senderParser } from "../common.ts";

export default senderParser({
  id: "indigo",
  domains: ["goindigo.in"],
  markers: [/\bIndiGo\b/, /\b6E[ -]?\d{2,4}\b/],
  carriers: new Set(["6E"]),
});
