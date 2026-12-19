import FlyTrackCore
import MapKit
import SwiftUI

// The Route map (docs/AIR_TIME_SPEC.md section 4): a flat world map with one arc per route and one dot per airport,
// the countries and airports rows, the stats block, and the "All stats" sections moved from the old stats screen.

// MARK: - the map (4.2)

private struct RouteMapArc: Identifiable {
    let id: Int
    let coordinates: [CLLocationCoordinate2D]
    let opacity: Double
}

private struct RouteMapDot: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let size: CGFloat
}

/// What the map draws for one answer, worked out once per answer (not on every redraw of the map).
private struct RouteMapLayers {
    var arcs: [RouteMapArc] = []
    var dots: [RouteMapDot] = []

    init() {}

    init(routes: [AirTimeRoute], visits: [String: Int]) {
        var nextId = 0
        for route in routes {
            // 0.45 for a route flown once, up to 1 for five times or more.
            let opacity = 0.45 + 0.55 * Double(min(max(route.n, 1), 5)) / 5
            for line in routeArcs([route]) where line.count >= 2 {
                arcs.append(RouteMapArc(id: nextId, coordinates: line.map(routeCoordinate), opacity: opacity))
                nextId += 1
            }
        }
        var seen: [String: GeoPoint] = [:]
        for route in routes {
            seen[route.dep] = route.depPoint
            seen[route.arr] = route.arrPoint
        }
        dots = seen.keys.sorted().compactMap { code -> RouteMapDot? in
            guard let point = seen[code] else { return nil }
            // Airports with 10 or more visits get the larger dot.
            return RouteMapDot(id: code, coordinate: routeCoordinate(point), size: (visits[code] ?? 0) >= 10 ? 8 : 6)
        }
    }

    /// Every dot with a 12% margin; the whole world with fewer than two dots.
    var camera: MapCameraPosition {
        guard dots.count >= 2 else { return .rect(MKMapRect.world) }
        var rect = MKMapRect.null
        for dot in dots {
            rect = rect.union(MKMapRect(origin: MKMapPoint(dot.coordinate), size: MKMapSize(width: 1, height: 1)))
        }
        // At least a few hundred kilometres across, so two airports of one city are not a pin-point.
        let minimum = MKMapPointsPerMeterAtLatitude(dots[0].coordinate.latitude) * 300_000
        let width = max(rect.size.width, minimum)
        let height = max(rect.size.height, minimum)
        let centred = MKMapRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
        return .rect(centred.insetBy(dx: -width * 0.12, dy: -height * 0.12))
    }
}

private func routeCoordinate(_ point: GeoPoint) -> CLLocationCoordinate2D {
    var lon = point.lon.truncatingRemainder(dividingBy: 360)
    if lon > 180 { lon -= 360 }
    if lon < -180 { lon += 360 }
    return CLLocationCoordinate2D(latitude: min(90, max(-90, point.lat)), longitude: lon)
}

/// A country of the countries row: its ISO code and its flag emoji.
private struct CountryFlag: Identifiable {
    let id: String
    let flag: String
}

/// One flag per valid code, in the server's order, each country once.
private func uniqueFlags(_ countries: [String]) -> [CountryFlag] {
    var seen: Set<String> = []
    var flags: [CountryFlag] = []
    for code in countries {
        let upper = code.uppercased()
        guard let flag = flagEmoji(upper), !seen.contains(upper) else { continue }
        seen.insert(upper)
        flags.append(CountryFlag(id: upper, flag: flag))
    }
    return flags
}

/// The countries row (4.3): one flag per country, in the server's order: up to 12, then "+N". The flags wrap at large
/// text sizes. Shared by the Route map and the globe's sheet.
struct AirTimeCountriesRow: View {
    let countries: [String]

    var body: some View {
        let flags = uniqueFlags(countries)
        if !flags.isEmpty {
            let shown = Array(flags.prefix(12))
            let extra = flags.count - shown.count
            let names = flags.map { countryName($0.id) }.joined(separator: ", ")
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    FlyCaption(text: String(localized: "Countries"))
                    Text(verbatim: flags.count.formatted())
                        .font(FlyFont.caption)
                        .foregroundStyle(FlyColor.muted)
                        .monospacedDigit()
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 36), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(shown) { item in
                        Text(verbatim: item.flag)
                            .font(FlyFont.text(.title2))
                    }
                    if extra > 0 {
                        Text(String(localized: "+\(extra)"))
                            .font(FlyFont.caption)
                            .foregroundStyle(FlyColor.muted)
                            .monospacedDigit()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(FlyColor.paperSunken, in: .rect(cornerRadius: 8))
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Countries: \(names)"))
        }
    }
}

/// The existing map dot (paper fill, pearl ring), small.
private struct RouteDot: View {
    var size: CGFloat

    var body: some View {
        Circle()
            .fill(FlyColor.mapAirport)
            .frame(width: size, height: size)
            .overlay(Circle().stroke(FlyColor.mapAirportRing, lineWidth: 1.5))
    }
}

/// The flat route map: pan and pinch only, no rotation and no tilt. One VoiceOver element; the rows below it carry
/// the detail.
struct RouteMapView: View {
    let routes: [AirTimeRoute]
    /// Visits per airport code (`airports[]`), for the larger dots.
    let visits: [String: Int]
    let routesTotal: Int

    @State private var layers = RouteMapLayers()
    @State private var camera: MapCameraPosition = .rect(MKMapRect.world)

    var body: some View {
        Map(position: $camera, interactionModes: [.pan, .zoom]) {
            ForEach(layers.arcs) { arc in
                MapPolyline(coordinates: arc.coordinates)
                    .stroke(FlyColor.mapRoute.opacity(arc.opacity), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            ForEach(layers.dots) { dot in
                Annotation("", coordinate: dot.coordinate, anchor: .center) {
                    RouteDot(size: dot.size)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
        .mapControlVisibility(.hidden)
        .background(FlyColor.mapOcean)
        .onChange(of: routes, initial: true) {
            let next = RouteMapLayers(routes: routes, visits: visits)
            layers = next
            camera = next.camera
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Map of your routes: \(max(routesTotal, routes.count)) routes between \(layers.dots.count) airports"))
    }
}

// MARK: - the screen

struct RouteMapScreen: View {
    @ObservedObject var shell: AppShell
    @State private var screenWidth: CGFloat = 0
    /// Calendar import v2 section 7.7: flights added from the calendar (`my_logbook()`), loaded with the screen.
    @State private var logbookLegs: [LogbookLeg] = []
    @State private var logbookMessage: String?
    @State private var shareItem: ShareImageItem?
    @State private var shareFailed = false

    private var store: AirTimeStore { shell.airTimeStore }

    /// 16 pt, or 20 pt on wide phones (400 pt and up).
    private var gutter: CGFloat { screenWidth >= 400 ? 20 : 16 }

    /// 0.62 of the map's width, between 220 and 360 pt.
    private var mapHeight: CGFloat {
        let width = max(0, screenWidth - 2 * gutter)
        return min(360, max(220, width * 0.62))
    }

    var body: some View {
        let state = store.state
        PaperScreen {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    content(state)
                }
                .padding(.horizontal, gutter)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                AirTimePinnedChips(shell: shell, gutter: gutter)
            }
            .pullToRefresh {
                await store.refresh()
                await loadLogbook()
            }
        }
        .navigationTitle(String(localized: "Route map"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Share (docs/AIR_TIME_SPEC.md 4.5): only once there is something to share.
            if let airTime = state.airTime, !airTime.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "Share route map"), systemImage: "square.and.arrow.up") { share(airTime) }
                }
            }
        }
        .sheet(item: $shareItem) { item in
            ImageActivitySheet(image: item.image, text: item.text).ignoresSafeArea()
        }
        .alert(String(localized: "Couldn't share the card. Try again."), isPresented: $shareFailed) {
            Button(String(localized: "OK"), role: .cancel) {}
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { screenWidth = $0 }
        .airTimeAnnouncement(state)
        .task {
            await store.load()
            await loadLogbook()
        }
    }

    /// The route map image with the same text as the Air Time card.
    private func share(_ airTime: AirTime) {
        guard let image = renderRouteMapCard(airTime) else {
            shareFailed = true
            return
        }
        shareItem = ShareImageItem(
            image: image, text: airTimeShareText(flights: airTime.base.flights, distanceKm: airTime.base.distanceKm)
        )
    }

    private func loadLogbook() async {
        // Offline or not configured: keep what is on screen.
        if case .ok(let book) = await shell.calendarImport.logbook.myLogbook() { logbookLegs = book.legs }
    }

    /// "Remove from Air Time": deletes the calendar flight, then reloads the numbers and the list.
    private func removeLeg(_ leg: LogbookLeg) async {
        if case .ok(true) = await shell.calendarImport.logbook.deleteLeg(id: leg.id) {
            logbookMessage = String(localized: "Removed from your Air Time")
            logbookLegs.removeAll { $0.id == leg.id }
            // Every kept chip counted this flight.
            store.invalidate()
            await store.refresh()
            await loadLogbook()
        } else {
            logbookMessage = String(localized: "Couldn't remove it. Try again.")
        }
    }

    @ViewBuilder
    private func content(_ state: AirTimeState) -> some View {
        if let airTime = state.airTime {
            if state.problem != nil {
                AirTimeStaleNotice { Task { await store.refresh() } }
            }
            // P3 B12: crew mode hides Pro offers.
            if airTime.base.proLimited && !shell.pro.state.isPro && !shell.hidesUpsells {
                AirTimeProPrompt { shell.path.append(Route.paywall) }
            }
            mapCard(airTime)
            if !airTime.isEmpty {
                AirTimeCountriesRow(countries: airTime.base.countries)
                airportsRow(airTime.base.airports)
                AirTimeFieldGrid(fields: airTimeFields(airTime, crewMode: shell.p3.crewMode, includesTime: true))
                    .flyCard()
                if let since = airTime.memberSince {
                    Text(String(localized: "Flying with FlightNudge since \(airTimeDate(since, pattern: "LLLL yyyy"))"))
                        .font(FlyFont.text(.footnote))
                        .foregroundStyle(FlyColor.muted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
            }
            AirTimeAllStats(
                shell: shell, airTime: airTime, today: state.today, logbookLegs: logbookLegs,
                removeLeg: { leg in Task { await removeLeg(leg) } }
            )
            if let logbookMessage {
                Text(verbatim: logbookMessage)
                    .font(FlyFont.text(.subheadline))
                    .foregroundStyle(FlyColor.muted)
            }
        } else if let problem = state.problem, !state.isLoading {
            FlyStateView(
                title: String(localized: "Couldn't load your Air Time"),
                message: airTimeProblemText(problem),
                systemImage: problem == .offline ? "wifi.slash" : "exclamationmark.triangle",
                actionTitle: String(localized: "Try again"),
                action: { Task { await store.refresh() } }
            )
            .padding(.top, 24)
        } else {
            RoundedRectangle(cornerRadius: 20)
                .fill(FlyColor.paperSunken)
                .frame(height: mapHeight)
                .shimmering()
                .accessibilityHidden(true)
            AirTimeSkeleton(cards: 2)
        }
    }

    /// The map card, and the line under it when there is nothing to draw or the routes were capped.
    @ViewBuilder
    private func mapCard(_ airTime: AirTime) -> some View {
        let visits = Dictionary(airTime.base.airports.map { ($0.iata, $0.count) }, uniquingKeysWith: { first, _ in first })
        RouteMapView(routes: airTime.routes, visits: visits, routesTotal: airTime.routesTotal)
            .frame(height: mapHeight)
            .clipShape(.rect(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(FlyColor.outlineVariant, lineWidth: 1))
        if airTime.routes.isEmpty {
            mapNote(String(localized: "Routes show up here after your first flight."))
        } else if airTime.routesTotal > airTime.routes.count {
            mapNote(String(localized: "Showing your \(airTime.routes.count) most-flown routes"))
        }
    }

    private func mapNote(_ text: String) -> some View {
        Text(verbatim: text)
            .font(FlyFont.text(.footnote))
            .foregroundStyle(FlyColor.muted)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Up to 12 airports, most visited first: "BLR 31". The row scrolls sideways; it does not move by itself.
    @ViewBuilder
    private func airportsRow(_ airports: [CountedAirport]) -> some View {
        if !airports.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(airports.prefix(12)), id: \.iata) { airport in
                        Text(verbatim: "\(airport.iata) \(airport.count)")
                            .font(FlyFont.caption)
                            .foregroundStyle(FlyColor.ink)
                            .monospacedDigit()
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(FlyColor.paperSunken, in: .rect(cornerRadius: 8))
                    }
                }
            }
        }
    }
}
