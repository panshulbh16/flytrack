import Foundation

// Airline monogram tiles (docs/AIR_TIME_SPEC.md section 3.7): the two-character airline code in white on one flat
// colour. No logos and no liveries are used anywhere. The same table and hash as Android's AirlineMonogram.kt.

/// The colours a code without a curated colour can get (index = FNV-1a hash mod 12). White text is at least 6:1 on each.
public let monogramFallbackPalette: [UInt32] = [
    0x2F4A7A, 0x3F5E8C, 0x2E6474, 0x2F6B5A, 0x4A6B3F, 0x375A5A,
    0x8A4B3A, 0x8C3F4E, 0x7A3F6B, 0x5A4585, 0x44508F, 0x4A5563,
]

/// One curated airline: a plain colour close to the airline's main colour (darkened where needed so white text is at
/// least 4.5:1) and its name, the last fallback for a display name.
public struct MonogramAirline: Hashable, Sendable {
    public var code: String
    public var name: String
    /// 0xRRGGBB.
    public var color: UInt32

    public init(code: String, name: String, color: UInt32) {
        self.code = code
        self.name = name
        self.color = color
    }
}

public let monogramAirlines: [MonogramAirline] = [
    MonogramAirline(code: "6E", name: "IndiGo", color: 0x1F2F86),
    MonogramAirline(code: "AI", name: "Air India", color: 0xB01E2C),
    MonogramAirline(code: "IX", name: "Air India Express", color: 0xB8451F),
    MonogramAirline(code: "UK", name: "Vistara", color: 0x5B2A5E),
    MonogramAirline(code: "SG", name: "SpiceJet", color: 0xB5202A),
    MonogramAirline(code: "QP", name: "Akasa Air", color: 0x5A2D82),
    MonogramAirline(code: "S5", name: "Star Air", color: 0x1F5FA8),
    MonogramAirline(code: "I5", name: "AIX Connect", color: 0xB5121B),
    MonogramAirline(code: "EK", name: "Emirates", color: 0xB01226),
    MonogramAirline(code: "QR", name: "Qatar Airways", color: 0x5C0632),
    MonogramAirline(code: "EY", name: "Etihad Airways", color: 0x3D3935),
    MonogramAirline(code: "SV", name: "Saudia", color: 0x0B5D3B),
    MonogramAirline(code: "WY", name: "Oman Air", color: 0x7A1F2B),
    MonogramAirline(code: "TK", name: "Turkish Airlines", color: 0xB30F16),
    MonogramAirline(code: "SQ", name: "Singapore Airlines", color: 0x1D3A6B),
    MonogramAirline(code: "CX", name: "Cathay Pacific", color: 0x005D63),
    MonogramAirline(code: "TG", name: "Thai Airways", color: 0x4B2A7B),
    MonogramAirline(code: "MH", name: "Malaysia Airlines", color: 0x1A3C8F),
    MonogramAirline(code: "AK", name: "AirAsia", color: 0xB5121B),
    MonogramAirline(code: "3K", name: "Jetstar Asia", color: 0xB8400F),
    MonogramAirline(code: "VN", name: "Vietnam Airlines", color: 0x00607A),
    MonogramAirline(code: "KE", name: "Korean Air", color: 0x1B5E9E),
    MonogramAirline(code: "NH", name: "ANA", color: 0x13448F),
    MonogramAirline(code: "JL", name: "Japan Airlines", color: 0xA30018),
    MonogramAirline(code: "UL", name: "SriLankan Airlines", color: 0x8A1538),
    MonogramAirline(code: "QF", name: "Qantas", color: 0xB8001F),
    MonogramAirline(code: "NZ", name: "Air New Zealand", color: 0x1F1F1F),
    MonogramAirline(code: "ET", name: "Ethiopian Airlines", color: 0x1F6B36),
    MonogramAirline(code: "BA", name: "British Airways", color: 0x1B3E8A),
    MonogramAirline(code: "LH", name: "Lufthansa", color: 0x05164D),
    MonogramAirline(code: "AF", name: "Air France", color: 0x002157),
    MonogramAirline(code: "KL", name: "KLM", color: 0x00679A),
    MonogramAirline(code: "LX", name: "SWISS", color: 0xB01020),
    MonogramAirline(code: "VS", name: "Virgin Atlantic", color: 0xA8002A),
    MonogramAirline(code: "FR", name: "Ryanair", color: 0x073590),
    MonogramAirline(code: "U2", name: "easyJet", color: 0xB34A00),
    MonogramAirline(code: "AA", name: "American Airlines", color: 0x0A4F8C),
    MonogramAirline(code: "DL", name: "Delta Air Lines", color: 0x003A70),
    MonogramAirline(code: "UA", name: "United Airlines", color: 0x0033A0),
    MonogramAirline(code: "WN", name: "Southwest Airlines", color: 0x304CB2),
    MonogramAirline(code: "AC", name: "Air Canada", color: 0xB81F1A),
    MonogramAirline(code: "AS", name: "Alaska Airlines", color: 0x01426A),
    MonogramAirline(code: "B6", name: "JetBlue", color: 0x003876),
]

private let monogramByCode: [String: MonogramAirline] = Dictionary(
    monogramAirlines.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first }
)

/// The code as the tile shows it: upper-cased, and exactly two characters from A–Z and 0–9. Nil otherwise.
public func monogramCode(_ code: String?) -> String? {
    guard let code else { return nil }
    let upper = code.uppercased()
    let scalars = Array(upper.unicodeScalars)
    guard scalars.count == 2 else { return nil }
    for scalar in scalars {
        let isLetter = (0x41...0x5A).contains(scalar.value)
        let isDigit = (0x30...0x39).contains(scalar.value)
        guard isLetter || isDigit else { return nil }
    }
    return upper
}

/// 32-bit FNV-1a over the bytes of `text`.
public func fnv1a32(_ text: String) -> UInt32 {
    var hash: UInt32 = 2_166_136_261
    for byte in text.utf8 {
        hash ^= UInt32(byte)
        hash = hash &* 16_777_619
    }
    return hash
}

/// The tile colour (0xRRGGBB) of an airline code: the curated colour, else one of the twelve fallback colours picked
/// by the code's hash. Nil for anything that is not a two-character code (the generic tile).
public func monogramColor(_ code: String?) -> UInt32? {
    guard let code = monogramCode(code) else { return nil }
    if let curated = monogramByCode[code] { return curated.color }
    return monogramFallbackPalette[Int(fnv1a32(code) % UInt32(monogramFallbackPalette.count))]
}

/// An airline's display name: the server's name, else the curated table's, else the code. Nil without any of them.
public func airlineDisplayName(name: String?, carrier: String?) -> String? {
    if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
    if let code = monogramCode(carrier), let curated = monogramByCode[code] { return curated.name }
    if let carrier = carrier?.trimmingCharacters(in: .whitespacesAndNewlines), !carrier.isEmpty { return carrier }
    return nil
}

/// WCAG contrast ratio of white text on `color` (0xRRGGBB).
public func contrastWithWhite(_ color: UInt32) -> Double {
    func channel(_ value: UInt32) -> Double {
        let c = Double(value & 0xFF) / 255
        return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    let luminance = 0.2126 * channel(color >> 16) + 0.7152 * channel(color >> 8) + 0.0722 * channel(color)
    return 1.05 / (luminance + 0.05)
}
