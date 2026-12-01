import Foundation

// Calendar import v2: past flights go into the server logbook with no provider call
// (docs/CALENDAR_IMPORT_V2_CONTRACTS.md sections 4.2 to 4.4). Models, JSON mapping and the port the app implements
// over `client.rpc` (`LiveLogbook`). Only parsed fields are ever sent: never event text and never the event id.

/// `add_logbook_legs` takes at most this many legs per call.
public let logbookBatchSize = 200

/// One element of `add_logbook_legs(p_legs)`. Encodes exactly `carrier, number, dep, arr, date, dep_time`, with
/// explicit JSON nulls.
public struct LogbookLegRequest: Hashable, Sendable, Encodable {
    public var carrier: String?
    public var number: String?
    public var dep: String
    public var arr: String
    public var date: LocalDate
    /// "06:00", local at the departure airport.
    public var depTime: String?

    public init(carrier: String?, number: String?, dep: String, arr: String, date: LocalDate, depTime: String?) {
        self.carrier = carrier
        self.number = number
        self.dep = dep
        self.arr = arr
        self.date = date
        self.depTime = depTime
    }

    private enum CodingKeys: String, CodingKey {
        case carrier, number, dep, arr, date
        case depTime = "dep_time"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(carrier, forKey: .carrier)
        try c.encode(number, forKey: .number)
        try c.encode(dep, forKey: .dep)
        try c.encode(arr, forKey: .arr)
        try c.encode(date.iso, forKey: .date)
        try c.encode(depTime, forKey: .depTime)
    }
}

extension CalendarFind {
    /// What a past find sends: nil unless both airports are known and differ.
    public var logbookRequest: LogbookLegRequest? {
        guard let from, let to, from.iata != to.iata else { return nil }
        // Carrier and number go together or not at all (the server's pair rule).
        let pair = carrier != nil && number != nil
        return LogbookLegRequest(
            carrier: pair ? carrier : nil, number: pair ? number : nil,
            dep: from.iata, arr: to.iata, date: date, depTime: departTime
        )
    }
}

public enum LogbookLegResult: Hashable, Sendable {
    case inserted(id: String)
    case skipped(reason: String)
}

/// The answer of `add_logbook_legs`.
public struct AddLegsAnswer: Hashable, Sendable {
    public var inserted: Int
    public var skipped: Int
    /// One per input element, in order.
    public var results: [LogbookLegResult]
    public var distanceKm: Int

    public init(inserted: Int, skipped: Int, results: [LogbookLegResult], distanceKm: Int) {
        self.inserted = inserted
        self.skipped = skipped
        self.results = results
        self.distanceKm = distanceKm
    }
}

/// Nil when the body is not the contract's object. A result entry that cannot be read counts as a skip.
public func parseAddLegsAnswer(_ data: Data) -> AddLegsAnswer? {
    guard let o = JSON.object(from: data), let list = o["results"] as? [Any] else { return nil }
    let results: [LogbookLegResult] = list.map { item in
        let r = JSON.object(item)
        if JSON.string(r?["status"]) == "inserted", let id = JSON.string(r?["id"]) { return .inserted(id: id) }
        return .skipped(reason: JSON.string(r?["reason"]) ?? "unknown")
    }
    return AddLegsAnswer(
        inserted: max(0, JSON.int(o["inserted"]) ?? 0),
        skipped: max(0, JSON.int(o["skipped"]) ?? 0),
        results: results,
        distanceKm: max(0, JSON.int(o["distance_km"]) ?? 0)
    )
}

/// One leg of `my_logbook().legs`.
public struct LogbookLeg: Hashable, Sendable, Identifiable {
    public var id: String
    public var carrier: String?
    public var number: String?
    /// "6E 2341", nil when unnumbered.
    public var flight: String?
    public var dep: String
    public var arr: String
    public var date: LocalDate
    public var depTime: String?
    public var distanceKm: Int
    public var source: String

    public init(
        id: String, carrier: String?, number: String?, flight: String?, dep: String, arr: String, date: LocalDate,
        depTime: String?, distanceKm: Int, source: String
    ) {
        self.id = id
        self.carrier = carrier
        self.number = number
        self.flight = flight
        self.dep = dep
        self.arr = arr
        self.date = date
        self.depTime = depTime
        self.distanceKm = distanceKm
        self.source = source
    }

    /// "6E 2341 · DEL → BOM", or "DEL → BOM" when unnumbered.
    public var title: String {
        let route = "\(dep) → \(arr)"
        return flight.map { "\($0) · \(route)" } ?? route
    }
}

public struct MyLogbook: Hashable, Sendable {
    public var legs: [LogbookLeg]
    public var known: LogbookKnown

    public init(legs: [LogbookLeg] = [], known: LogbookKnown = .empty) {
        self.legs = legs
        self.known = known
    }

    public static let empty = MyLogbook()
}

/// Reads `my_logbook()`. Legs without an id, airports or a valid date are dropped. Nil when the body is not an object.
public func parseMyLogbook(_ data: Data) -> MyLogbook? {
    guard let o = JSON.object(from: data) else { return nil }
    func text(_ value: Any?) -> String? { JSON.string(value)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
    let legs: [LogbookLeg] = (o["legs"] as? [Any] ?? []).compactMap { item in
        guard let l = JSON.object(item), let id = text(l["id"]), let dep = text(l["dep"]), let arr = text(l["arr"]),
              let date = text(l["date"]).flatMap(LocalDate.parse) else { return nil }
        let carrier = text(l["carrier"])
        let number = text(l["number"])
        let pair = carrier != nil && number != nil
        return LogbookLeg(
            id: id,
            carrier: pair ? carrier : nil,
            number: pair ? number : nil,
            flight: pair ? (text(l["flight"]) ?? "\(carrier!) \(number!)") : nil,
            dep: dep, arr: arr, date: date,
            depTime: text(l["dep_time"]),
            distanceKm: max(0, JSON.int(l["distance_km"]) ?? 0),
            source: text(l["source"]) ?? "calendar"
        )
    }
    let k = JSON.object(o["known"])
    func keys(_ name: String) -> Set<String> { Set((k?[name] as? [Any] ?? []).compactMap { text($0) }) }
    return MyLogbook(legs: legs, known: LogbookKnown(n: keys("n"), rAny: keys("r_any"), rUnnumbered: keys("r_unnumbered")))
}

/// `add_logbook_legs`, `delete_logbook_leg` and `my_logbook`.
@MainActor
public protocol LogbookRepository: AnyObject {
    /// At most `logbookBatchSize` legs per call.
    func addLegs(_ legs: [LogbookLegRequest]) async -> RemoteResult<AddLegsAnswer>
    /// True when the caller's leg was deleted.
    func deleteLeg(id: String) async -> RemoteResult<Bool>
    func myLogbook() async -> RemoteResult<MyLogbook>
}

/// A `boolean` RPC answer (`delete_logbook_leg`): PostgREST sends `true` or `false`. Nil for anything else.
public func rpcBoolAnswer(_ data: Data) -> Bool? {
    switch String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
    case "true": return true
    case "false": return false
    default: return nil
    }
}
