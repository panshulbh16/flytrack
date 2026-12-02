// Booking email fixtures for the rule parsers (docs/LAUNCH_CORE_SPEC.md C.8).
// SYNTHETIC ONLY: invented people ("Asha Example", "Sam Sample"), invented PNRs and booking ids, example.com
// addresses for people. Sender domains, flight numbers and airports are plausible, nothing is a real booking.
export interface BookingFixture {
  name: string;
  from: string;
  subject: string;
  text: string;
  html?: string;
  expect: {
    /** Parser id, or null when the rules must find nothing. */
    parser: string | null;
    pnr: string | null;
    flights: { flight: string; date: string | null; from: string | null; to: string | null }[];
  };
}
