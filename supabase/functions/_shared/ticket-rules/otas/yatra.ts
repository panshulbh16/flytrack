// Yatra flight e-tickets.
import { senderParser } from "../common.ts";

export default senderParser({
  id: "yatra",
  domains: ["yatra.com"],
  markers: [/\bYatra\b/],

});
