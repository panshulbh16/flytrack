// Fixtures: Postmark inbound webhook bodies (https://postmarkapp.com/developer/webhooks/inbound-webhook),
// carrying the IndiGo and MakeMyTrip confirmations. Names, PNRs, hashes and addresses are invented.
// The forwarding template is '<hash>+{token}@inbound.postmarkapp.com', so MailboxHash is the inbox token.
import INDIGO_HTML from "./indigo-confirmation.ts";
import MMT_HTML from "./makemytrip-roundtrip.ts";

export const POSTMARK_HASH = "4f1c2a9be07d43c6a1d2e3f4a5b6c7d8";
export const POSTMARK_TOKEN = "k7m2pq9xzt";

/** Forwarded by hand to the Postmark address: MailboxHash is set. */
export const POSTMARK_INDIGO = {
  FromName: "Ananya Rao",
  MessageStream: "inbound",
  From: "ananya.rao@example.com",
  FromFull: { Email: "ananya.rao@example.com", Name: "Ananya Rao", MailboxHash: "" },
  To: `"FlightNudge trips" <${POSTMARK_HASH}+${POSTMARK_TOKEN}@inbound.postmarkapp.com>`,
  ToFull: [
    {
      Email: `${POSTMARK_HASH}+${POSTMARK_TOKEN}@inbound.postmarkapp.com`,
      Name: "FlightNudge trips",
      MailboxHash: POSTMARK_TOKEN,
    },
  ],
  Cc: "",
  CcFull: [],
  Bcc: "",
  BccFull: [],
  OriginalRecipient: `${POSTMARK_HASH}+${POSTMARK_TOKEN}@inbound.postmarkapp.com`,
  Subject: "Fwd: IndiGo Booking Confirmation - PNR Q7XK2M",
  MessageID: "73e6d360-66eb-11e1-8e72-a8904824019b",
  ReplyTo: "",
  MailboxHash: POSTMARK_TOKEN,
  Date: "Tue, 1 Dec 2026 09:12:44 +0530",
  TextBody: "---------- Forwarded message ---------\nFrom: IndiGo <reservations@customer.goindigo.in>\n" +
    "Subject: IndiGo Booking Confirmation - PNR Q7XK2M\n\nView this email in your browser.",
  HtmlBody: INDIGO_HTML,
  // Postmark's reply-only text; for a forward it holds only the user's note, never the itinerary
  StrippedTextReply: "Please track this",
  Tag: "",
  Headers: [
    { Name: "X-Spam-Status", Value: "No" },
    { Name: "Received-SPF", Value: "Pass" },
  ],
  Attachments: [
    {
      Name: "notes.txt",
      Content: "SGVsbG8gZnJvbSBJbmRpR28=",
      ContentType: "text/plain",
      ContentLength: 16,
    },
  ],
};

/**
 * Gmail auto-forward of a MakeMyTrip email: the To header is still the user's own address, the token
 * is only in the envelope recipient (OriginalRecipient), and MailboxHash is empty.
 */
export const POSTMARK_MMT_AUTOFORWARD = {
  FromName: "MakeMyTrip",
  MessageStream: "inbound",
  From: "noreply@makemytrip.com",
  FromFull: { Email: "noreply@makemytrip.com", Name: "MakeMyTrip", MailboxHash: "" },
  To: "rahul.v@example.com",
  ToFull: [{ Email: "rahul.v@example.com", Name: "", MailboxHash: "" }],
  Cc: "",
  CcFull: [],
  OriginalRecipient: `${POSTMARK_HASH}+${POSTMARK_TOKEN.toUpperCase()}@inbound.postmarkapp.com`,
  Subject: "Booking Confirmed - Bengaluru to Goa",
  MessageID: "a8c1f2d4-0b6e-4f5a-9c3d-2e1f0a9b8c7d",
  ReplyTo: "",
  MailboxHash: "",
  Date: "Tue, 1 Dec 2026 10:02:11 +0530",
  TextBody: "Your booking is confirmed. View in browser.",
  HtmlBody: MMT_HTML,
  StrippedTextReply: "",
  Tag: "",
  Headers: [],
  Attachments: [],
};
