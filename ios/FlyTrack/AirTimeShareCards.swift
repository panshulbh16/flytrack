import FlyTrackCore
import SwiftUI
import UIKit

// Share images of Air Time (docs/AIR_TIME_SPEC.md 2.9 and 4.5). Every share image uses one fixed dark palette in
// both themes, so a shared image always looks the same. Fixed sizes (not Dynamic Type), drawn at 360 × 450 points and
// rendered at 3× (1080 × 1350 px), like the Year in the air card.

/// The fixed share palette (4.5).
enum SharePalette {
    static let background = Color(rgb: 0x0E1117)
    static let card = Color(rgb: 0x171B23)
    static let sunken = Color(rgb: 0x141821)
    static let land = Color(rgb: 0x2A303C)
    static let hairline = Color(rgb: 0x2A303C)
    static let text = Color(rgb: 0xF2EEE6)
    static let secondary = Color(rgb: 0xA7ADB8)
    static let line = Color(rgb: 0xB4BAC4)
    static let delayed = Color(rgb: 0xD9A65E)

    /// The stub card on the image background.
    static let stub = StubPalette(surface: card, line: hairline, backdrop: background)
}

/// The printed fields of a share image: two columns, fixed type.
private struct ShareFieldGrid: View {
    let fields: [AirTimeField]

    var body: some View {
        let rows = stride(from: 0, to: fields.count, by: 2).map { Array(fields[$0..<min($0 + 2, fields.count)]) }
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 12) {
                    ForEach(row) { field in
                        cell(field).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if row.count == 1 {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                    }
                }
            }
        }
    }

    private func cell(_ field: AirTimeField) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: field.label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(SharePalette.secondary)
                .lineLimit(1)
            Text(verbatim: field.value)
                .font(.system(size: 24, weight: .semibold).monospacedDigit())
                .foregroundStyle(SharePalette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let sub = field.sub {
                Text(verbatim: sub)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(SharePalette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }
}

/// The Air Time card image (2.9): the time in the air over the perforation, the printed fields under it. No name,
/// no member-since line, no code strip.
struct AirTimeShareCard: View {
    let airTime: AirTime

    var body: some View {
        let time = airTimeDisplay(airTime.base.airborneMinutes)
        let flights = airTime.base.flights
        let distance = airTime.base.distanceKm
        ZStack {
            SharePalette.background
            StubCard(palette: SharePalette.stub, raised: false) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: "FlightNudge")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(SharePalette.line)
                        Spacer(minLength: 8)
                        Text(verbatim: airTimeScopeLine(airTime))
                            .font(.system(size: 13).monospacedDigit())
                            .foregroundStyle(SharePalette.secondary)
                    }
                    Spacer().frame(height: 14)
                    Text(verbatim: time)
                        .font(.system(size: 72, weight: .bold).monospacedDigit())
                        .foregroundStyle(SharePalette.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Text(String(localized: "in the air"))
                        .font(.system(size: 17))
                        .foregroundStyle(SharePalette.secondary)
                }
            } bottom: {
                VStack(alignment: .leading, spacing: 0) {
                    ShareFieldGrid(fields: airTimeFields(airTime, crewMode: false))
                    Spacer(minLength: 8)
                    Text(String(localized: "Tracked with FlightNudge"))
                        .font(.system(size: 11))
                        .foregroundStyle(SharePalette.secondary)
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(24)
        }
        .frame(width: shareCardSize.width, height: shareCardSize.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(airTimeShareText(flights: flights, distanceKm: distance))
    }
}

/// The Air Time card as a 3× image. ImageRenderer must run on the main actor.
@MainActor
func renderAirTimeCard(_ airTime: AirTime) -> UIImage? {
    let renderer = ImageRenderer(content: AirTimeShareCard(airTime: airTime).environment(\.colorScheme, .dark))
    renderer.scale = 3
    renderer.proposedSize = ProposedViewSize(shareCardSize)
    return renderer.uiImage
}

// MARK: - route map and delay report images (4.5, 5.4)

// The same 1080 × 1350 canvas, palette and content order as Android's ShareCardKind.ROUTE_MAP and DELAY_REPORT
// (AirTimeShareCards.kt). Sizes are Android's pixels divided by three. The split of the stub is fixed, so the
// image never overflows whatever the numbers are.

/// A stub card of a share image with a fixed split: `topHeight` points of card above the perforation.
private struct ShareStub<Top: View, Bottom: View>: View {
    var topHeight: CGFloat
    @ViewBuilder var top: () -> Top
    @ViewBuilder var bottom: () -> Bottom

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        VStack(spacing: 0) {
            top()
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: topHeight, alignment: .top)
            Perforation(palette: SharePalette.stub)
            bottom()
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background {
            ZStack {
                shape.fill(SharePalette.card)
                shape.strokeBorder(SharePalette.hairline, lineWidth: 1)
            }
        }
        .clipShape(shape)
        .padding(24)
        .frame(width: shareCardSize.width, height: shareCardSize.height)
        .background(SharePalette.background)
    }
}

/// "FlightNudge" on the left, the scope line on the right.
private struct ShareHeader: View {
    var scope: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: "FlightNudge")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(SharePalette.line)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(verbatim: scope)
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(SharePalette.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(.top, 18)
    }
}

/// The optional line and "Tracked with FlightNudge" at the foot of a share image.
private struct ShareFooter: View {
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let note {
                Text(verbatim: note)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(SharePalette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            Text(String(localized: "Tracked with FlightNudge"))
                .font(.system(size: 12))
                .foregroundStyle(SharePalette.secondary)
                .lineLimit(1)
        }
        .padding(.bottom, 12)
    }
}

/// The land outline of the route map image, read once from the bundled Natural Earth file. An unreadable file
/// only leaves the map without land.
@MainActor private var shareLandCache: [[GeoPoint]]?

@MainActor
func shareLandRings() -> [[GeoPoint]] {
    if let shareLandCache { return shareLandCache }
    var rings: [[GeoPoint]] = []
    if let url = Bundle.main.url(forResource: "land-110m", withExtension: "json"), let data = try? Data(contentsOf: url) {
        rings = parseLandRings(data)
    }
    shareLandCache = rings
    return rings
}

/// The flat map of a share image, drawn on a canvas (no map snapshot): equirectangular, latitudes +75 … −58, land,
/// one arc per route split at the antimeridian, one dot per airport.
private struct ShareRouteMap: View {
    let content: RouteMapShareContent
    let land: [[GeoPoint]]
    var width: CGFloat
    var ink = SharePalette.line

    var body: some View {
        let routes = content.routes
        let airports = content.airports
        let rings = land
        let routeInk = ink
        Canvas { context, size in
            let mapWidth = Double(size.width)
            func place(_ p: GeoPoint) -> CGPoint {
                let q = ShareMap.point(p, width: mapWidth)
                return CGPoint(x: q.x, y: q.y)
            }
            func outline(_ points: [GeoPoint], closed: Bool) -> Path {
                var path = Path()
                for (index, p) in points.enumerated() {
                    if index == 0 {
                        path.move(to: place(p))
                    } else {
                        path.addLine(to: place(p))
                    }
                }
                if closed { path.closeSubpath() }
                return path
            }
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(SharePalette.sunken))
            for ring in rings {
                context.fill(outline(ring, closed: true), with: .color(SharePalette.land))
            }
            let stroke = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            for route in routes {
                let color = routeInk.opacity(routeOpacity(route.n))
                for line in routeArcs([route]) where line.count >= 2 {
                    context.stroke(outline(line, closed: false), with: .color(color), style: stroke)
                }
            }
            for airport in airports {
                let centre = place(airport.point)
                let dot = Path(ellipseIn: CGRect(x: centre.x - 2.5, y: centre.y - 2.5, width: 5, height: 5))
                context.fill(dot, with: .color(SharePalette.background))
                context.stroke(dot, with: .color(routeInk), lineWidth: 1)
            }
        }
        .frame(width: width, height: CGFloat(ShareMap.height(width: Double(width))))
        .clipShape(.rect(cornerRadius: 8))
    }
}

/// The fields of the route map image: label over value, two columns, three rows of a fixed height.
private struct ShareCompactGrid: View {
    let fields: [AirTimeField]

    var body: some View {
        let rows = stride(from: 0, to: fields.count, by: 2).map { Array(fields[$0..<min($0 + 2, fields.count)]) }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 8) {
                    ForEach(row) { field in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: field.label)
                                .font(.system(size: 12))
                                .foregroundStyle(SharePalette.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            Text(verbatim: field.value)
                                .font(.system(size: 24, weight: .semibold).monospacedDigit())
                                .foregroundStyle(SharePalette.text)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if row.count == 1 {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                    }
                }
                .frame(height: 46, alignment: .top)
            }
        }
    }
}

/// The fields of the route map image in Android's order: flights, distance, time in the air, airports, airlines,
/// countries; no sub-lines.
@MainActor
private func routeMapShareFields(_ airTime: AirTime) -> [AirTimeField] {
    let all = airTimeFields(airTime, crewMode: false, includesTime: true)
    var fields: [AirTimeField] = []
    for id in ["flights", "distance", "time", "airports", "airlines", "countries"] {
        guard var field = all.first(where: { $0.id == id }) else { continue }
        field.sub = nil
        fields.append(field)
    }
    return fields
}

/// The route map image (4.5): the word mark and scope, the map and the flags over the perforation; the field grid,
/// the member-since line and the footer under it. No name, no code strip.
struct RouteMapShareCard: View {
    let airTime: AirTime
    let land: [[GeoPoint]]

    var body: some View {
        let content = routeMapShareContent(airTime)
        let since = airTime.memberSince.map {
            String(localized: "Flying with FlightNudge since \(airTimeDate($0, pattern: "LLLL yyyy"))")
        }
        ShareStub(topHeight: 187) {
            VStack(alignment: .leading, spacing: 0) {
                ShareHeader(scope: airTimeScopeLine(airTime))
                ShareRouteMap(content: content, land: land, width: shareCardSize.width - 88)
                    .padding(.top, 8)
                if !content.flags.isEmpty {
                    Text(verbatim: content.flags.joined(separator: " "))
                        .font(.system(size: 18))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(.top, 8)
                }
            }
        } bottom: {
            VStack(alignment: .leading, spacing: 0) {
                ShareCompactGrid(fields: routeMapShareFields(airTime))
                    .padding(.top, 6)
                Spacer(minLength: 0)
                ShareFooter(note: since)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(airTimeShareText(flights: airTime.base.flights, distanceKm: airTime.base.distanceKm))
    }
}

/// The airline tile of the delay report image: the code in white on the airline's colour (fixed colours, not the
/// app's tokens).
private struct ShareAirlineTile: View {
    var carrier: String

    var body: some View {
        let code = monogramCode(carrier)
        let color = code.flatMap { monogramColor($0) }
        ZStack {
            RoundedRectangle(cornerRadius: 5).fill(color.map { Color(rgb: $0) } ?? SharePalette.land)
            if let code {
                Text(verbatim: code)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
            }
        }
        .frame(width: 24, height: 24)
    }
}

/// "My delay report on FlightNudge: 59% of my flights arrived late, 12 h lost." (5.4).
func delayReportShareText(_ airTime: AirTime) -> String {
    let content = delayShareContent(airTime)
    return String(localized: "My delay report on FlightNudge: \(content.percent)% of my flights arrived late, \(lostTimeDisplay(content.lostMin)) lost.")
}

/// The delay report image (5.4): the share of late flights and the time lost over the perforation; up to three
/// airline bars and the longest delay under it.
struct DelayReportShareCard: View {
    let airTime: AirTime

    var body: some View {
        let content = delayShareContent(airTime)
        let scope = "\(String(localized: "Delay report")) · \(airTimeScopeLine(airTime))"
        let worst: String? = content.worstMin.flatMap { minutes in
            content.worstFlight.map { String(localized: "Longest delay: \(durationDisplay(minutes)) · \($0)") }
        }
        ShareStub(topHeight: 205) {
            VStack(alignment: .leading, spacing: 0) {
                ShareHeader(scope: scope)
                Text(String(localized: "\(content.percent)%"))
                    .font(.system(size: 96, weight: .bold).monospacedDigit())
                    .foregroundStyle(SharePalette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(height: 100, alignment: .bottomLeading)
                Text(String(localized: "of my flights arrived late"))
                    .font(.system(size: 15))
                    .foregroundStyle(SharePalette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(String(localized: "\(lostTimeDisplay(content.lostMin)) lost to delays"))
                    .font(.system(size: 17, weight: .semibold).monospacedDigit())
                    .foregroundStyle(SharePalette.delayed)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.top, 6)
            }
        } bottom: {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(content.airlines.enumerated()), id: \.offset) { index, airline in
                        airlineRow(airline, isFirst: index == 0)
                    }
                }
                .padding(.top, 10)
                Spacer(minLength: 0)
                ShareFooter(note: worst)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(delayReportShareText(airTime))
    }

    /// Tile, name and duration on one line; the bar below (the first airline in the delayed colour).
    private func airlineRow(_ airline: DelayShareAirline, isFirst: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                ShareAirlineTile(carrier: airline.carrier)
                Text(verbatim: airline.name)
                    .font(.system(size: 14))
                    .foregroundStyle(SharePalette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer(minLength: 8)
                Text(verbatim: durationDisplay(airline.totalMin))
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(SharePalette.text)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(SharePalette.hairline)
                    Capsule()
                        .fill(isFirst ? SharePalette.delayed : SharePalette.line)
                        .frame(width: max(6, geometry.size.width * CGFloat(airline.fraction)))
                }
            }
            .frame(height: 6)
        }
    }
}

/// The route map image as a 3× image. ImageRenderer must run on the main actor.
@MainActor
func renderRouteMapCard(_ airTime: AirTime) -> UIImage? {
    let card = RouteMapShareCard(airTime: airTime, land: shareLandRings())
    let renderer = ImageRenderer(content: card.environment(\.colorScheme, .dark))
    renderer.scale = 3
    renderer.proposedSize = ProposedViewSize(shareCardSize)
    return renderer.uiImage
}

/// The delay report image as a 3× image. ImageRenderer must run on the main actor.
@MainActor
func renderDelayReportCard(_ airTime: AirTime) -> UIImage? {
    let renderer = ImageRenderer(content: DelayReportShareCard(airTime: airTime).environment(\.colorScheme, .dark))
    renderer.scale = 3
    renderer.proposedSize = ProposedViewSize(shareCardSize)
    return renderer.uiImage
}

// MARK: - Air Time annual review

/// The on-screen preview and export share this view. No user profile, flight ID, dates or booking metadata.
struct AirTimeReviewCard: View {
    let airTime: AirTime
    let format: ReviewFormat

    private var story: Bool { format == .story }
    private let mint = Color(rgb: 0x85EBD3)
    private let note = String(localized: "Air time may include estimates. Late arrivals count known times only.")
    var size: CGSize { CGSize(width: CGFloat(format.pixelWidth) / 3, height: CGFloat(format.pixelHeight) / 3) }
    var title: String { String(localized: "My \(String(airTime.base.year)) in the air") }

    private var metrics: [AirTimeField] {
        let base = airTime.base
        var result = [AirTimeField]()
        let summary = airTimeFields(airTime, crewMode: false, includesTime: true)
        for id in ["flights", "time", "distance", "airports", "countries"] {
            guard var field = summary.first(where: { $0.id == id }) else { continue }
            field.sub = nil
            if (id == "time" && base.airborneMinutes == 0) || (id == "distance" && base.distanceKm == 0)
                || (id == "airports" && base.airports.isEmpty) || (id == "countries" && base.countries.isEmpty) {
                field.value = "—"
                field.spokenValue = String(localized: "Not known")
            }
            result.append(field)
        }
        if let delay = airTime.reviewDelay {
            result.append(AirTimeField(id: "late", label: String(localized: "Late arrivals"), value: delay))
        }
        return result
    }

    private var highlights: [AirTimeField] {
        var fields = [AirTimeField]()
        if let route = airTime.reviewRoute {
            fields.append(AirTimeField(id: "route", label: String(localized: "Top route"), value: route))
        }
        if let airline = airTime.reviewAirline {
            fields.append(AirTimeField(id: "carrier", label: String(localized: "Flew most with"), value: airline))
        }
        return fields
    }

    var body: some View {
        let fields = metrics
        let details = highlights
        let description = ([title] + (fields + details).map(\.spoken) + [note]).joined(separator: ". ")
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "FlightNudge")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(mint)
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: String(airTime.base.year))
                    .font(.system(size: 62, weight: .bold, design: .rounded))
                Spacer(minLength: 8)
                Text(String(localized: "Year in review"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(mint)
            }
            Spacer(minLength: 4)
            if !airTime.routes.isEmpty {
                ShareRouteMap(content: routeMapShareContent(airTime), land: shareLandRings(), width: 312, ink: mint)
                Spacer(minLength: 12)
            }
            row(Array(fields.prefix(3)))
            Spacer(minLength: 6)
            row(Array(fields.dropFirst(3)))
            Spacer(minLength: 8)
            if !details.isEmpty {
                Rectangle().fill(SharePalette.land).frame(height: 1)
                ForEach(details) { field in
                    HStack(spacing: 10) {
                        Text(verbatim: field.label)
                            .font(.system(size: 12))
                            .foregroundStyle(SharePalette.secondary)
                            .fixedSize()
                        Spacer(minLength: 0)
                        Text(verbatim: field.value)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(mint)
                    }
                    .frame(height: story ? 32 : 25)
                }
            }
            Spacer(minLength: 5)
            Text(verbatim: note)
                .font(.system(size: 10))
                .foregroundStyle(SharePalette.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.55)
        .foregroundStyle(SharePalette.text)
        .padding(.horizontal, 24)
        .padding(.vertical, story ? 82 : 18)
        .frame(width: size.width, height: size.height)
        .background(Color(rgb: 0x09242A))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: description))
    }

    private func row(_ fields: [AirTimeField]) -> some View {
        HStack(spacing: 6) {
            ForEach(fields) { field in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: field.label)
                        .font(.system(size: 12))
                        .foregroundStyle(SharePalette.secondary)
                    Text(verbatim: field.value)
                        .font(.system(size: 21, weight: .semibold).monospacedDigit())
                }
                .frame(width: 100, alignment: .leading)
            }
        }
    }

    func render() -> UIImage? {
        let renderer = ImageRenderer(content: self)
        renderer.scale = 3
        renderer.proposedSize = ProposedViewSize(size)
        return renderer.uiImage
    }
}
