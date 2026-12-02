// Emirates (EK) e-ticket receipts (month-name dates). flydubai codeshare legs (FZ) are accepted.
import { senderParser } from "../common.ts";

export default senderParser({
  id: "emirates",
  domains: ["emirates.com", "emirates.email"],
  markers: [/\bEmirates\b/, /\bEK[ -]?\d{2,4}\b/],
  carriers: new Set(["EK", "FZ"]),
});
