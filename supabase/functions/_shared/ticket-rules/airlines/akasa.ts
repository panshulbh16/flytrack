// Akasa Air (QP) booking confirmations.
import { senderParser } from "../common.ts";

export default senderParser({
  id: "akasa",
  domains: ["akasaair.com"],
  markers: [/\bAkasa Air\b/i, /\bQP[ -]?\d{2,4}\b/],
  carriers: new Set(["QP"]),
});
