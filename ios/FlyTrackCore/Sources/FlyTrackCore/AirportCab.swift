import Foundation

public func airportCabReminderTime(departure: Date, driveSeconds: TimeInterval) -> Date {
    departure.addingTimeInterval(-max(4 * 3600, 3 * 3600 + driveSeconds + 15 * 60))
}

public func airportUberURL(_ airport: Airport) -> URL? {
    guard (-90...90).contains(airport.lat), (-180...180).contains(airport.lon),
          airport.lat != 0 || airport.lon != 0 else { return nil }
    var url = URLComponents(string: "https://m.uber.com/ul/")
    url?.queryItems = [
        URLQueryItem(name: "action", value: "setPickup"),
        URLQueryItem(name: "pickup", value: "my_location"),
        URLQueryItem(name: "dropoff[latitude]", value: String(airport.lat)),
        URLQueryItem(name: "dropoff[longitude]", value: String(airport.lon)),
        URLQueryItem(name: "dropoff[nickname]", value: "\(airport.name) (\(airport.iata))")
    ]
    return url?.url
}
