// EaseMyTrip flight e-tickets.
import { senderParser } from "../common.ts";

export default senderParser({
  id: "easemytrip",
  domains: ["easemytrip.com"],
  markers: [/\bEaseMyTrip\b/i],

});
