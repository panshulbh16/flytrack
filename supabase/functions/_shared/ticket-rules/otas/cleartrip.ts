// Cleartrip flight confirmations (Trip ID plus the airline PNR).
import { senderParser } from "../common.ts";

export default senderParser({
  id: "cleartrip",
  domains: ["cleartrip.com"],
  markers: [/\bCleartrip\b/i],

});
