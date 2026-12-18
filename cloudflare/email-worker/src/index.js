// FlightNudge email worker: receives mail for trips+<token>@in.flightnudge.com through Cloudflare Email
// Routing and POSTs it, signed, to the inbound-email Edge Function. See README.md and
// docs/LAUNCH_CORE_SPEC.md C.3 / C.4. All logic is in lib.js; this file only wires the runtime in.
import PostalMime from "postal-mime";
import { handleEmail } from "./lib.js";

export default {
  /**
   * @param {any} message ForwardableEmailMessage
   * @param {{ INBOUND_DOMAIN?: string, INBOUND_URL?: string, MAX_RAW_BYTES?: string, INBOUND_EMAIL_WORKER_SIGNING_SECRET?: string }} env
   * @param {any} _ctx
   */
  async email(message, env, _ctx) {
    await handleEmail(message, env, {
      parse: (raw) => PostalMime.parse(/** @type {any} */ (raw), { attachmentEncoding: "arraybuffer" }),
      fetch: (input, init) => fetch(input, init),
    });
  },
};
