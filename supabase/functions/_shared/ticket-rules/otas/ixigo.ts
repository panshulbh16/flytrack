// ixigo flight confirmations.
import { senderParser } from "../common.ts";

export default senderParser({
  id: "ixigo",
  domains: ["ixigo.com"],
  markers: [/\bixigo\b/i],

});
