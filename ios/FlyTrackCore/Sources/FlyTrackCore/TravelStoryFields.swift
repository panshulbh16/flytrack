/// Share allowlist. Keep identifiers, registration and hidden dates out of the renderer.
public struct TravelStoryFields: Equatable, Sendable {
    public let dep: String
    public let arr: String
    public let date: LocalDate?
    public let distanceKm: Int?
    public let caption: String
    public static let captionLimit = 80

    public init(flight: PastFlight, caption: String, showDate: Bool = false) {
        dep = flight.dep
        arr = flight.arr
        date = showDate ? flight.date : nil
        distanceKm = flight.distanceKm.flatMap { $0 > 0 ? $0 : nil }
        self.caption = caption.split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ").prefix(Self.captionLimit).description
    }
}
