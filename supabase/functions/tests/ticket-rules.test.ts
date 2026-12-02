// Rule-based booking email parsers (docs/LAUNCH_CORE_SPEC.md C.8, C.10). Every fixture is synthetic.
import { assert, assertEquals } from "@std/assert";
import { emailTicketText, importEmail, type InboundDeps, type InboundEmail } from "../_shared/email.ts";
import { detectGmailConfirmation, maskAccount } from "../_shared/gmail-confirmation.ts";
import { type ParseTicketDeps, parseTicketRulesFirst } from "../_shared/parse-ticket.ts";
import { KNOWN_CARRIERS } from "../_shared/ticket-rules/carriers.ts";
import {
  extractLegs,
  findDates,
  findFlights,
  findIata,
  findPnr,
  findPnrs,
  isCancellation,
  parseDate,
  senderDomain,
  unwrapForward,
} from "../_shared/ticket-rules/common.ts";
import { AIRLINE_PARSERS, GENERIC_PARSER, OTA_PARSERS, parseTicketRules } from "../_shared/ticket-rules/mod.ts";
import AI_TEXT from "./fixtures/email/airindia-forwarded.ts";
import GMAIL from "./fixtures/email/booking/gmail-forwarding-confirmation.ts";
import { BOOKING_FIXTURES } from "./fixtures/email/booking/index.ts";
import type { BookingFixture } from "./fixtures/email/booking/types.ts";
import INDIGO_HTML from "./fixtures/email/indigo-confirmation.ts";
import MMT_HTML from "./fixtures/email/makemytrip-roundtrip.ts";

const NOW = new Date("2026-12-02T10:00:00Z");

function asEmail(f: Pick<BookingFixture, "from" | "subject" | "text" | "html">): InboundEmail {
  return {
    to: "trips+abcdefghjk@in.airbourne.voylark.com", from: f.from, subject: f.subject, text: f.text,
    html: f.html ?? "", attachments: [],
  };
}
async function rules(f: Pick<BookingFixture, "from" | "subject" | "text" | "html">) {
  const text = await emailTicketText(asEmail(f));
  return parseTicketRules({ from: f.from, subject: f.subject, text }, NOW);
}

Deno.test("fixtures: the set of C.8 is complete and synthetic", () => {
  const required = [
    "indigo-oneway", "indigo-roundtrip", "indigo-gmail-forward", "air-india-oneway", "air-india-connection-intl",
    "air-india-express-oneway", "akasa-oneway", "spicejet-oneway", "spicejet-html-only", "vistara-oneway",
    "emirates-return-intl", "singapore-airlines-multi", "makemytrip-oneway", "makemytrip-roundtrip-two-airlines",
    "cleartrip-oneway", "flipkart-oneway", "goibibo-roundtrip", "ixigo-oneway", "easemytrip-oneway",
    "yatra-connection", "apple-mail-forward", "outlook-forward", "indigo-cancellation", "newsletter-no-flight",
  ];
  assertEquals(BOOKING_FIXTURES.map((f) => f.name).sort(), [...required].sort());
  assertEquals(GMAIL.name, "gmail-forwarding-confirmation");
  assertEquals(required.length + 1, 25);
  for (const f of BOOKING_FIXTURES) {
    const all = `${f.from}\n${f.subject}\n${f.text}\n${f.html ?? ""}`;
    // people only ever have example.com addresses and the two invented names
    for (const m of all.matchAll(/[A-Za-z0-9._%+-]+@([A-Za-z0-9.-]+)/g)) {
      const personal = /gmail|yahoo|outlook|hotmail|icloud/i.test(m[1]);
      assert(!personal, `${f.name}: personal mailbox ${m[0]}`);
    }
    assert(/\b(?:Asha|Sam)\b/i.test(all), `${f.name}: only the invented travellers`);
  }
});

for (const f of BOOKING_FIXTURES) {
  Deno.test(`rules: ${f.name}`, async () => {
    const r = await rules(f);
    assertEquals(
      { parser: r?.parser ?? null, pnr: r?.ticket.pnr ?? null, flights: r?.ticket.flights ?? [] },
      f.expect,
    );
    if (r) assertEquals(r.confidence, "high", "a parser written for the sender");
  });
}

Deno.test("rules: the three older fixtures pass through the rules as well", async () => {
  const indigo = await rules({ from: "IndiGo <noreply@goindigo.in>", subject: "Your IndiGo Itinerary - Q7XK2M", text: "", html: INDIGO_HTML });
  assertEquals(indigo?.parser, "indigo");
  assertEquals(indigo?.ticket, { pnr: "Q7XK2M", flights: [{ flight: "6E 2341", date: "2026-12-03", from: "DEL", to: "BOM" }] });

  // forwarded from Gmail as HTML: the sender is the traveller, MakeMyTrip is inside the wrapper
  const mmt = await rules({ from: "Rahul <rahul.v@example.com>", subject: "Fwd: Booking Confirmed - Bengaluru to Goa", text: "", html: MMT_HTML });
  assertEquals(mmt?.parser, "makemytrip");
  assertEquals(mmt?.ticket, {
    pnr: null, // two airline PNRs
    flights: [
      { flight: "QP 1342", date: "2026-12-12", from: "BLR", to: "GOX" },
      { flight: "6E 6814", date: "2026-12-16", from: "GOI", to: "BLR" },
    ],
  });

  const ai = await rules({ from: "me@example.com", subject: "Fwd: Air India e-Ticket Itinerary / Receipt - PNR 8HJQ4L", text: AI_TEXT });
  assertEquals(ai?.parser, "air-india");
  assertEquals(ai?.ticket, {
    pnr: "8HJQ4L",
    flights: [
      { flight: "AI 2805", date: "2026-12-20", from: "BOM", to: "DEL" },
      { flight: "AI 101", date: "2026-12-20", from: "DEL", to: "JFK" },
    ],
  });
});

Deno.test("rules: registry — eight airlines, seven travel sites, one generic", () => {
  assertEquals(AIRLINE_PARSERS.map((p) => p.id).sort(), [
    "air-india", "air-india-express", "akasa", "emirates", "indigo", "singapore-airlines", "spicejet", "vistara",
  ]);
  assertEquals(OTA_PARSERS.map((p) => p.id).sort(), [
    "cleartrip", "easemytrip", "flipkart", "goibibo", "ixigo", "makemytrip", "yatra",
  ]);
  assertEquals(GENERIC_PARSER.id, "generic");
  for (const c of ["6E", "AI", "IX", "QP", "SG", "UK", "EK", "SQ"]) assert(KNOWN_CARRIERS.has(c), c);
  for (const c of ["RS", "US", "IN", "TO", "AT", "OK"]) assert(!KNOWN_CARRIERS.has(c), `${c} is a word, not an airline here`);
});

Deno.test("rules: an unknown sender falls to the generic parser with low confidence", () => {
  const text = `Your booking is confirmed
Booking reference: ZK4M7Q
Flight LH 761 on 21 Dec 2026
Delhi (DEL) 03:05 - Frankfurt (FRA) 07:15`;
  const r = parseTicketRules({ from: "Lufthansa <noreply@booking.lufthansa.example>", subject: "Booking details", text }, NOW);
  assertEquals(r, {
    parser: "generic", confidence: "low",
    ticket: { pnr: "ZK4M7Q", flights: [{ flight: "LH 761", date: "2026-12-21", from: "DEL", to: "FRA" }] },
  });
  // no date within three lines → not a flight
  const far = `Booking reference: ZK4M7Q\nFlight LH 761\nline\nline\nline\nline\n21 Dec 2026`;
  assertEquals(parseTicketRules({ from: "x@unknown.example", subject: "", text: far }, NOW), null);
  // not a booking at all: a promo code next to a date
  const promo = "Use code EK500 on flights before 15 Dec 2026";
  assertEquals(parseTicketRules({ from: "deals@unknown.example", subject: "Sale", text: promo }, NOW), null);
  // a known sender without any text
  assertEquals(parseTicketRules({ from: "IndiGo <noreply@goindigo.in>", subject: "", text: "" }, NOW), null);
});

Deno.test("rules: without a sender (a ticket PDF's text) the markers choose the parser, travel sites first", async () => {
  const indigo = BOOKING_FIXTURES.find((f) => f.name === "indigo-oneway")!;
  assertEquals(parseTicketRules({ from: "", subject: "", text: indigo.text }, NOW)?.parser, "indigo");
  const mmt = BOOKING_FIXTURES.find((f) => f.name === "makemytrip-oneway")!;
  assertEquals(parseTicketRules({ from: "", subject: mmt.subject, text: `MakeMyTrip\n${mmt.text}` }, NOW)?.parser, "makemytrip");
  const aix = BOOKING_FIXTURES.find((f) => f.name === "air-india-express-oneway")!;
  assertEquals(parseTicketRules({ from: "", subject: "", text: aix.text }, NOW)?.parser, "air-india-express", "not air-india");
  const text = await emailTicketText(asEmail(indigo));
  assert(text.startsWith("Subject: "), "the parsers are given the same text the model would get");
});

Deno.test("rules: no parser throws, whatever the input", () => {
  const junk = ["", " ", "\n\n\n", "6E", "PNR", "((((", "6E 2341 ".repeat(5000), "\u0000\u0001", "12 Dec 2026\n".repeat(2000), "From: \nSent: \n", "---------- Forwarded message ---------"];
  for (const text of junk) {
    for (const from of ["", "x", "IndiGo <noreply@goindigo.in>", "<>", "a@b"]) {
      parseTicketRules({ from, subject: text.slice(0, 50), text }, NOW);
      for (const p of [...AIRLINE_PARSERS, ...OTA_PARSERS, GENERIC_PARSER]) {
        p.matches({ from, subject: "", text });
        p.parse({ from, subject: "", text }, NOW);
      }
    }
  }
  // @ts-expect-error wrong types must not throw either
  assertEquals(parseTicketRules({ from: null, subject: undefined, text: 5 }, NOW), null);
});

Deno.test("common: dates", () => {
  const cases: [string, string | null][] = [
    ["12 Dec 2026", "2026-12-12"],
    ["Sat, 12 Dec 26", "2026-12-12"],
    ["12-Dec-2026", "2026-12-12"],
    ["12/12/2026", "2026-12-12"],
    ["05/01/2027", "2027-01-05"], // day first
    ["2026-12-12", "2026-12-12"],
    ["December 12, 2026", "2026-12-12"],
    ["Saturday, December 19, 2026 04:35", "2026-12-19"],
    ["20DEC2026", "2026-12-20"],
    ["12 December 2026", "2026-12-12"],
    ["3rd Jan 2027", "2027-01-03"],
    ["12Dec", "2026-12-12"], // year from the hint
    ["Mon, 11 Jan", "2027-01-11"], // already past this year → next year
    ["12 Dec 08:00", "2026-12-12"], // a time is not a year
    ["31 Feb 2027", null],
    ["no date here 2026", null],
    ["99/99/2026", null],
  ];
  for (const [text, want] of cases) assertEquals(parseDate(text, NOW), want, text);
  assertEquals(parseDate("12Dec", 2031), "2031-12-12");
  assertEquals(findDates("19 Dec 2026 06:20 to 27 Dec 2026 21:10", NOW).map((d) => d.date), ["2026-12-19", "2026-12-27"]);
});

Deno.test("common: flight numbers, PNRs, airports, sender", () => {
  assertEquals(findFlights("6E 2341, 6E-0532, AI101 and QP1342A").map((f) => f.flight), ["6E 2341", "6E 532", "AI 101", "QP 1342A"]);
  assertEquals(findFlights("SG 4,500 and QR 250.00 are amounts; RS 500; XX 123; A6E 234; 6E 23412").length, 0);
  assertEquals(findFlights("6E 2341 UK 955", new Set(["UK"])).map((f) => f.flight), ["UK 955"]);

  assertEquals(findPnr("PNR/Booking Reference: T6QW3N"), "T6QW3N");
  assertEquals(findPnr("Booking Reference (PNR): 8HJQ4L"), "8HJQ4L");
  assertEquals(findPnr("PNR Number : D7YH3Q\nStatus : Confirmed"), "D7YH3Q");
  assertEquals(findPnr("Airline PNR | K4TZ8P"), "K4TZ8P");
  assertEquals(findPnr("Your confirmation code is ABC123."), "ABC123");
  assertEquals(findPnr("PNR STATUS: CONFIRMED"), null);
  assertEquals(findPnr("Booking ID: NF7B2C4D9E1"), null, "an 11-character booking id is not a PNR");
  assertEquals(findPnrs("Airline PNR: K4TZ8P\nAirline PNR: H2MW9C\nAirline PNR: K4TZ8P"), ["K4TZ8P", "H2MW9C"]);
  assertEquals(findPnr("Airline PNR: K4TZ8P\nAirline PNR: H2MW9C"), null, "two PNRs → none");

  assertEquals(findIata("Delhi (DEL) T1 to Mumbai (BOM) T2").map((c) => c.code), ["DEL", "BOM"]);
  assertEquals(findIata("BOM 07:05 → AMD 08:20").map((c) => c.code), ["BOM", "AMD"]);
  assertEquals(findIata("PNQ 13:45 - JAI 15:40 | 1h 55m").map((c) => c.code), ["PNQ", "JAI"]);
  assertEquals(findIata("06:10 · BLR · Kempegowda International Airport").map((c) => c.code), ["BLR"]);
  assertEquals(findIata("DEL-BOM, GAU → CCU").map((c) => c.code), ["DEL", "BOM", "GAU", "CCU"]);
  assertEquals(findIata("Total INR 5,642 incl GST. PNR ABC123. Mumbai to Delhi.").length, 0, "never from a city name");

  assertEquals(senderDomain("IndiGo <reservations@customer.goindigo.in>"), "customer.goindigo.in");
  assertEquals(senderDomain("noreply@AirIndia.com"), "airindia.com");
  assertEquals(senderDomain("nobody"), "");
});

Deno.test("common: forward wrappers", () => {
  const gmail = unwrapForward("hi\n---------- Forwarded message ---------\nFrom: IndiGo <a@goindigo.in>\nDate: Tue\nSubject: Your itinerary\nTo: <x@example.com>\n\nBody line");
  assertEquals(gmail, { from: "IndiGo <a@goindigo.in>", subject: "Your itinerary", body: "Body line" });
  const apple = unwrapForward("Begin forwarded message:\n\nFrom: Akasa Air <noreply@akasaair.com>\nSubject: Confirmed\nDate: 1 December 2026\nTo: sam@example.com\n\nHi Sam");
  assertEquals(apple, { from: "Akasa Air <noreply@akasaair.com>", subject: "Confirmed", body: "Hi Sam" });
  const outlook = unwrapForward("FYI\n\nFrom: Air India <noreply@airindia.com>\nSent: Monday, November 30, 2026 4:18 PM\nTo: Asha Example <asha@example.com>\nSubject: e-Ticket\n\nDear");
  assertEquals(outlook, { from: "Air India <noreply@airindia.com>", subject: "e-Ticket", body: "Dear" });
  const original = unwrapForward("-----Original Message-----\nFrom: x@yatra.com\nSubject: Ticket\n\nBody");
  assertEquals(original?.from, "x@yatra.com");
  assertEquals(unwrapForward("Just an email.\nFrom: here on, nothing."), null);
});

Deno.test("common: cancellations are recognised, fare rules are not", () => {
  assert(isCancellation("Your IndiGo booking T6QW3N has been cancelled", ""));
  assert(isCancellation("Booking Cancellation - PNR ABC123", ""));
  assert(isCancellation("Update", "Dear guest,\nYour flight has been cancelled by the airline.\n"));
  assert(!isCancellation("Your itinerary", "Free cancellation until 24 hours before departure\nCancellation charges apply."));
  assert(!isCancellation("Booking confirmed - free cancellation included", "x"));
  assert(!isCancellation("Your itinerary", `${"line\n".repeat(20)}Your booking has been cancelled`), "only headings count");
});

Deno.test("common: layout engine — header per journey, block per flight, table rows", () => {
  const header = `Onward: Lucknow - Mumbai, 23 Dec 2026\nAkasa Air QP 1525\nLKO 16:40 | BOM 19:05\nReturn: Mumbai - Lucknow, 30 Dec 2026\nAkasa Air QP 1526\nBOM 13:10 | LKO 15:25`;
  assertEquals(extractLegs(header, { now: NOW }), [
    { flight: "QP 1525", date: "2026-12-23", from: "LKO", to: "BOM" },
    { flight: "QP 1526", date: "2026-12-30", from: "BOM", to: "LKO" },
  ]);
  const block = `SQ 423\nThu, 17 Dec 2026\nMumbai (BOM) 23:35 - Singapore (SIN) 07:35\nSQ 231\nFri, 18 Dec 2026\nSingapore (SIN) 09:25 - Sydney (SYD) 20:15`;
  assertEquals(extractLegs(block, { now: NOW }).map((l) => [l.flight, l.date, l.from, l.to]), [
    ["SQ 423", "2026-12-17", "BOM", "SIN"],
    ["SQ 231", "2026-12-18", "SIN", "SYD"],
  ]);
  // return leg printed first: travel order comes from the dates
  const rows = `27 Dec 2026 | Kolkata (CCU) | 6E 6117 | Bengaluru (BLR)\n19 Dec 2026 | Bengaluru (BLR) | 6E 532 | Kolkata (CCU)`;
  assertEquals(extractLegs(rows, { now: NOW }).map((l) => l.flight), ["6E 532", "6E 6117"]);
  // the same flight named again without a date (a fare table) is one flight
  const twice = `6E 2341 | 12 Dec 2026 | Delhi (DEL) | Mumbai (BOM)\nx\ny\nz\nw\nFare for 6E 2341: 4,512`;
  assertEquals(extractLegs(twice, { now: NOW }), [{ flight: "6E 2341", date: "2026-12-12", from: "DEL", to: "BOM" }]);
  // one airport code only: never guess the other
  assertEquals(extractLegs("6E 2341 | 12 Dec 2026 | Delhi (DEL) to Mumbai", { now: NOW }), [
    { flight: "6E 2341", date: "2026-12-12", from: null, to: null },
  ]);
  // a booking date is not a travel date
  assertEquals(extractLegs("Booked on 24 Nov 2026\n6E 2341\nDelhi (DEL) - Mumbai (BOM)", { now: NOW })[0].date, null);
});

// ---------- Gmail confirmation ----------

Deno.test("gmail confirmation: code, link and masked account from the fixture", () => {
  assertEquals(detectGmailConfirmation(GMAIL), GMAIL.expect);
  assertEquals(GMAIL.expect.account, "as•••@example.com");
  // the plain address is never in the result
  assert(!JSON.stringify(detectGmailConfirmation(GMAIL)).includes("asha.example"));
});

Deno.test("gmail confirmation: sender and link host are both required; the subject's language is not", () => {
  const link = GMAIL.expect.link;
  // another language: the code comes from the subject's (#…), the account from the body
  const other = detectGmailConfirmation({
    from: "forwarding-noreply@google.com",
    subject: "(#123456789) Confirmación de reenvío de Gmail",
    text: `sam@example.com has requested to automatically forward mail.\n${link}`,
  });
  assertEquals(other, { link, code: "123456789", account: "sa•••@example.com" });
  // html only, entity-encoded link
  const html = detectGmailConfirmation({
    from: "Gmail Team <forwarding-noreply@google.com>", subject: "x", text: "",
    html: `<a href="https://mail.google.com/mail/vf-abc123def456ghi?x=1&amp;y=2">confirm</a> Confirmation code: 987654`,
  });
  assertEquals(html, { link: "https://mail.google.com/mail/vf-abc123def456ghi?x=1&y=2", code: "987654", account: null });
  // wrong sender (look-alikes included)
  for (const from of ["someone@gmail.com", "forwarding-noreply@google.com.evil.example", "forwarding-noreply@googIe.com", "x <forwarding-noreply@google.co>", ""]) {
    assertEquals(detectGmailConfirmation({ ...GMAIL, from }), null, from);
  }
  // right sender, but the link is on another host: nothing is returned (and so nothing stored)
  for (const bad of ["https://mail.google.com.evil.example/mail/vf-abcdefghijkl", "https://evil.example/mail/vf-abcdefghijkl", "http://mail.google.com/mail/vf-abcdefghijkl", "https://accounts.google.com/mail/vf-abcdefghijkl"]) {
    assertEquals(detectGmailConfirmation({ from: GMAIL.from, subject: GMAIL.subject, text: `Confirmation code: 123456\n${bad}` }), null, bad);
  }
  // prefers the confirm link over other Gmail links
  const two = detectGmailConfirmation({ from: GMAIL.from, subject: "", text: `https://mail.google.com/mail/help/about-long-path\n${link}` });
  assertEquals(two?.link, link);
  assertEquals(maskAccount("a@b.co"), "a•••@b.co");
  assertEquals(maskAccount("not an address"), null);
});

// ---------- rules before the model ----------

function parseDeps(over: Partial<ParseTicketDeps> = {}) {
  const calls = { fetch: 0, reserve: 0, used: 0 };
  const deps: ParseTicketDeps = {
    fetch: (() => {
      calls.fetch++;
      return Promise.resolve(new Response(JSON.stringify({
        content: [{ type: "text", text: '{"pnr":null,"flights":[{"flight":"LH 761","date":"2026-12-21","from":"DEL","to":"FRA"}]}' }],
      })));
    }) as typeof fetch,
    apiKey: "fake-key",
    usedToday: () => {
      calls.used++;
      return Promise.resolve(0);
    },
    reserve: () => {
      calls.reserve++;
      return Promise.resolve(true);
    },
    ...over,
  };
  return { deps, calls };
}

Deno.test("parse-ticket: without a key it succeeds on indigo-oneway; nothing found → the empty ticket, not an error", async () => {
  const indigo = BOOKING_FIXTURES.find((f) => f.name === "indigo-oneway")!;
  const { deps, calls } = parseDeps({ apiKey: undefined });
  const ok = await parseTicketRulesFirst(deps, "u", indigo.text, NOW);
  assertEquals(ok, { ok: true, parser: "indigo", ticket: { pnr: "T6QW3N", flights: indigo.expect.flights } });
  const none = await parseTicketRulesFirst(deps, "u", "A page of a novel with no flights in it at all.", NOW);
  assertEquals(none, { ok: true, parser: null, ticket: { pnr: null, flights: [] } });
  assertEquals(calls, { fetch: 0, reserve: 0, used: 0 }, "no model, no quota");
  assertEquals(await parseTicketRulesFirst(deps, "u", "  ", NOW), { ok: false, error: "bad_input" });
  assertEquals(await parseTicketRulesFirst(deps, "u", "a".repeat(20_001), NOW), { ok: false, error: "bad_input" });
});

Deno.test("parse-ticket: with a key the model is called only when the rules return nothing; rules use no quota", async () => {
  const { deps, calls } = parseDeps();
  for (const f of BOOKING_FIXTURES.filter((x) => x.expect.parser !== null)) {
    const text = await emailTicketText(asEmail(f));
    const r = await parseTicketRulesFirst(deps, "u", text, NOW);
    assert(r.ok && r.parser !== "llm" && r.parser !== null, f.name);
  }
  assertEquals(calls, { fetch: 0, reserve: 0, used: 0 }, "no fixture needs the key or the daily parse quota");

  const r = await parseTicketRulesFirst(deps, "u", "Dear guest, see you on board Lufthansa seven six one before Christmas.", NOW);
  assertEquals(r.ok && r.parser, "llm");
  assertEquals(calls, { fetch: 1, reserve: 1, used: 1 });

  // the model path keeps its limit
  const limited = parseDeps({ usedToday: () => Promise.resolve(20) });
  assertEquals(await parseTicketRulesFirst(limited.deps, "u", "nothing the rules know", NOW), { ok: false, error: "rate_limited" });
  assertEquals(limited.calls.fetch, 0);
});

// ---------- the import path ----------

function importDeps(over: Partial<InboundDeps> = {}) {
  const seen = { parse: 0, searches: [] as string[], tracked: [] as [string, string | null][] };
  const deps: InboundDeps = {
    secret: "s",
    findUser: () => Promise.resolve(null),
    parse: () => {
      seen.parse++;
      return Promise.resolve({ ok: false, error: "not_configured" });
    },
    search: (_u, flight, date) => {
      seen.searches.push(`${flight} ${date}`);
      return Promise.resolve({ ok: true, legs: [{ id: `${flight}|${date}`, dep_iata: "XXX", arr_iata: "YYY" }] });
    },
    track: (_u, id, pnr) => {
      seen.tracked.push([id, pnr]);
      return Promise.resolve("added");
    },
    record: () => Promise.resolve(),
    notify: () => Promise.resolve(),
    log: () => {},
    now: () => NOW,
    ...over,
  };
  return { deps, seen };
}
const PRO = { userId: "u", isPro: true, alertLanguage: null };

Deno.test("import: every fixture goes through rules → search → track without a key", async () => {
  for (const f of BOOKING_FIXTURES) {
    const { deps, seen } = importDeps();
    const out = await importEmail(deps, PRO, asEmail(f));
    const dated = f.expect.flights.filter((x) => x.date);
    assertEquals(seen.searches, dated.map((x) => `${x.flight} ${x.date}`), f.name);
    assertEquals(out.flightsAdded, dated.length, f.name);
    assertEquals(out.status, dated.length ? "added" : "no_flights", f.name);
    assertEquals(out.parser ?? null, f.expect.parser, f.name);
    assert(seen.tracked.every(([, pnr]) => pnr === f.expect.pnr), `${f.name}: PNR on every leg`);
    // the model is only asked when the rules found nothing at all
    assertEquals(seen.parse, f.expect.parser === null ? 1 : 0, f.name);
  }
});

Deno.test("import: a cancellation adds nothing and never reaches the model; the model's answer is recorded as llm", async () => {
  const cancel = BOOKING_FIXTURES.find((f) => f.name === "indigo-cancellation")!;
  let modelAsked = 0;
  const model = importDeps({
    parse: () => {
      modelAsked++;
      return Promise.resolve({ ok: true, ticket: { pnr: null, flights: [{ flight: "6E 2341", date: "2026-12-12", from: "DEL", to: "BOM" }] } });
    },
  });
  const out = await importEmail(model.deps, PRO, asEmail(cancel));
  assertEquals([out.status, out.flightsAdded, out.parser, modelAsked], ["no_flights", 0, "indigo", 0]);
  assertEquals(model.seen.searches, []);

  const news = BOOKING_FIXTURES.find((f) => f.name === "newsletter-no-flight")!;
  const viaModel = await importEmail(model.deps, PRO, asEmail(news));
  assertEquals([viaModel.status, viaModel.parser, modelAsked], ["added", "llm", 1]);
  // model errors other than "no key" are still errors
  const broken = importDeps({ parse: () => Promise.resolve({ ok: false, error: "rate_limited" }) });
  const e = await importEmail(broken.deps, PRO, asEmail(news));
  assertEquals([e.status, e.error], ["error", "parse_rate_limited"]);
});

Deno.test("import: at most eight legs are searched per email; the tracking limit answers as before", async () => {
  const many = Array.from({ length: 12 }, (_, i) => `6E ${100 + i} | ${String(i + 10)} Jan 2027 | Delhi (DEL) | Mumbai (BOM)`).join("\n");
  const { deps, seen } = importDeps();
  const out = await importEmail(deps, PRO, asEmail({ from: "IndiGo <x@goindigo.in>", subject: "Itinerary PNR ABC123", text: many }));
  assertEquals(seen.searches.length, 8);
  assertEquals(out.flightsAdded, 8);
  const limit = importDeps({ track: () => Promise.resolve("limit") });
  const l = await importEmail(limit.deps, PRO, asEmail(BOOKING_FIXTURES.find((f) => f.name === "indigo-oneway")!));
  assertEquals([l.status, l.error], ["error", "tracking_limit"]);
});
