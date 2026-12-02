// Goibibo flight e-tickets.
import { senderParser } from "../common.ts";

export default senderParser({
  id: "goibibo",
  domains: ["goibibo.com"],
  markers: [/\bGoibibo\b/i],

});
