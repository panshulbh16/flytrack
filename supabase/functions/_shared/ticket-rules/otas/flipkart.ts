// Flipkart Travel flight confirmations.
import { senderParser } from "../common.ts";

export default senderParser({
  id: "flipkart",
  domains: ["flipkart.com"],
  markers: [/\bFlipkart\b/i],

});
