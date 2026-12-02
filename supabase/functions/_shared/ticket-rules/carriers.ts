// IATA airline codes the rule parsers accept as the start of a flight number. A code that is missing here
// only means the generic parser will not pick that flight up (the model fallback, when configured, still can).
// Deliberately absent: codes that are common words or currency marks in emails ("RS", "US", "IN", "NO", "AM",
// "PM", "ID", "TO", "AT", "ON", "OR", "IT", "IS", "AS", "BY", "MY", "WE", "GO", "HI", "OK", "AS").
export const KNOWN_CARRIERS: ReadonlySet<string> = new Set([
  // India (every carrier with a row in checkin_rules, and the rest of the scheduled airlines)
  "6E", "AI", "IX", "QP", "SG", "UK", "I5", "G8", "9I", "S5", "2T", "S9",
  // Gulf and Middle East
  "EK", "FZ", "EY", "QR", "G9", "WY", "GF", "KU", "SV", "XY", "J9", "OV", "TK", "PC", "LY", "RJ", "ME",
  // South and South-East Asia, East Asia, Oceania
  "SQ", "TR", "MH", "AK", "D7", "FD", "TG", "VN", "VJ", "GA", "QZ", "PR", "5J", "BI", "UL", "BG", "RA", "KB",
  "CX", "HX", "UO", "CI", "BR", "JL", "NH", "MM", "KE", "OZ", "7C", "LJ", "TW", "CA", "MU", "CZ", "HU", "3U",
  "QF", "JQ", "VA", "NZ", "FJ",
  // Europe
  "BA", "VS", "LH", "LX", "OS", "SN", "AF", "KL", "AZ", "IB", "VY", "UX", "TP", "SK", "AY", "DY", "LO",
  "RO", "A3", "EI", "FR", "U2", "W6", "W4", "EW", "4U", "HV", "BT", "OU", "JU", "FI", "LG", "KM",
  // Americas
  "AA", "DL", "UA", "WN", "B6", "NK", "F9", "HA", "AC", "WS", "PD", "TS", "LA", "AV", "CM", "AR", "G3", "AD",
  // Africa and Central Asia
  "ET", "KQ", "SA", "MS", "WB", "KC", "HY", "J2", "PK",
]);
