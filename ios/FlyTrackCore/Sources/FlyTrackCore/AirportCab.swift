import Foundation

/// When to leave for the airport by cab: the "When to leave" rule (departure − airport buffer − drive) with the
/// measured drive. Fog is not known here.
public func airportCabLeaveTime(departure: Date, driveSeconds: TimeInterval, international: Bool, depTz: String?) -> Date {
    leaveBy(depTime: departure, international: international, travelMinutes: Int((driveSeconds / 60).rounded(.up)),
            fogAtDep: false, peak: isPeakHour(departure, depTz: depTz))
}

/// The cab reminder comes this long before the leave time, so the cab is at the door when it is time to go.
public let airportCabBookingLead: TimeInterval = 15 * 60

public func airportUberURL(_ airport: Airport) -> URL? {
    cabUberURL(lat: airport.lat, lon: airport.lon, name: "\(airport.name) (\(airport.iata))")
}

public func cabTerminalCode(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    let code = value.replacingOccurrences(of: #"^(?:TERMINAL\s*[- ]*|T(?=\s*\d)\s*)"#, with: "", options: .regularExpression)
    guard code.range(of: #"^(?:[0-9]{1,2}[A-Z]?|[A-Z]|DOMESTIC|INTERNATIONAL)$"#, options: .regularExpression) != nil else { return nil }
    return code
}

/// Accept only departure/drop-off place names for this terminal near this airport.
public func matchesCabDropoff(name: String, point: GeoPoint, airport: Airport, terminal: String) -> Bool {
    matchesTerminalPlace(name: name, point: point, airport: airport, terminal: terminal,
                         purpose: "(?:DEPARTURES?|DROP ?OFF|PASSENGER DROP ?OFF)")
}

/// A terminal label alone could mean either the arrivals or departures level.
public func matchesFamilyPickup(name: String, point: GeoPoint, airport: Airport, terminal: String) -> Bool {
    matchesTerminalPlace(name: name, point: point, airport: airport, terminal: terminal,
                         purpose: "(?:ARRIVALS?(?: (?:PASSENGER )?PICK ?UP)?|(?:PASSENGER )?PICK ?UP)")
}

private func matchesTerminalPlace(name: String, point: GeoPoint, airport: Airport, terminal: String, purpose: String) -> Bool {
    guard let code = cabTerminalCode(terminal), airportUberURL(airport) != nil,
          (-90...90).contains(point.lat), (-180...180).contains(point.lon),
          GreatCircle.distanceKm(point, GeoPoint(lat: airport.lat, lon: airport.lon)) < 8 else { return false }
    var label = name.uppercased()
    for prefix in [airport.name, airport.iata, airport.city ?? ""] where !prefix.isEmpty {
        let word = NSRegularExpression.escapedPattern(for: prefix.uppercased())
        label = label.replacingOccurrences(of: "\\b\(word)\\b", with: " ", options: .regularExpression)
    }
    let normalized = label.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    let term = "(?:TERMINAL *|T *)\(code)"
    return normalized.range(of: "^(?:\(term) \(purpose)|\(purpose) \(term))$", options: .regularExpression) != nil
}

public func terminalUberURL(airport: Airport, terminal: String, point: GeoPoint) -> URL? {
    guard let code = cabTerminalCode(terminal) else { return nil }
    return cabUberURL(lat: point.lat, lon: point.lon, name: "\(airport.iata) Terminal \(code) Departures")
}

private func cabUberURL(lat: Double, lon: Double, name: String) -> URL? {
    guard (-90...90).contains(lat), (-180...180).contains(lon), lat != 0 || lon != 0 else { return nil }
    var url = URLComponents(string: "https://m.uber.com/ul/")
    url?.queryItems = [
        URLQueryItem(name: "action", value: "setPickup"),
        URLQueryItem(name: "pickup", value: "my_location"),
        URLQueryItem(name: "dropoff[latitude]", value: String(lat)),
        URLQueryItem(name: "dropoff[longitude]", value: String(lon)),
        URLQueryItem(name: "dropoff[nickname]", value: name)
    ]
    return url?.url
}
