import FlyTrackCore
import MapKit
import SwiftUI
import UIKit

// The globe (docs/AIR_TIME_SPEC.md section 6, iOS only): every route of the selected chip. It is the first thing on
// the Air Time tab (`AirTimeGlobeCard`); its expand button opens the full-screen globe (`AirTimeGlobeScreen`, a
// `fullScreenCover` behind a draggable sheet with the numbers). The globe never spins by itself; with Reduce Motion
// the camera is set directly.

private let globeDistance: CLLocationDistance = 20_000_000
/// Inline on the tab the card is wider than tall, so the camera sits further out to fit the whole globe.
private let globeInlineDistance: CLLocationDistance = 26_000_000
/// The smallest sheet detent: the chips and one line.
private let globeSmallDetent: CGFloat = 132

private func globeCoordinate(_ point: GeoPoint) -> CLLocationCoordinate2D {
    var lon = point.lon.truncatingRemainder(dividingBy: 360)
    if lon > 180 { lon -= 360 }
    if lon < -180 { lon += 360 }
    return CLLocationCoordinate2D(latitude: min(90, max(-90, point.lat)), longitude: lon)
}

private func globeCamera(_ centre: GeoPoint, distance: CLLocationDistance) -> MapCameraPosition {
    .camera(MapCamera(centerCoordinate: globeCoordinate(centre), distance: distance, heading: 0, pitch: 0))
}

private struct GlobeArc: Identifiable {
    let id: Int
    let line: MKGeodesicPolyline
}

private struct GlobeDot: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
}

/// What the globe draws for one answer, worked out once per answer (not on every redraw of the map).
private struct GlobeLayers {
    var arcs: [GlobeArc] = []
    var dots: [GlobeDot] = []

    init() {}

    init(routes: [AirTimeRoute]) {
        var seen: [String: GeoPoint] = [:]
        for (index, route) in routes.enumerated() {
            // One geodesic per route: MapKit bends it over the globe and splits it at the antimeridian itself.
            let ends = [globeCoordinate(route.depPoint), globeCoordinate(route.arrPoint)]
            arcs.append(GlobeArc(id: index, line: MKGeodesicPolyline(coordinates: ends, count: ends.count)))
            seen[route.dep] = route.depPoint
            seen[route.arr] = route.arrPoint
        }
        dots = seen.keys.sorted().compactMap { code -> GlobeDot? in
            guard let point = seen[code] else { return nil }
            return GlobeDot(id: code, coordinate: globeCoordinate(point))
        }
    }
}

/// A 44 pt round button on a material circle, for the two controls over the map.
private struct GlobeControl: View {
    var title: String
    var systemImage: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.primary)
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// The globe itself: every route of the selected chip as arcs, every airport as a dot. Used full screen by
/// `AirTimeGlobeScreen` and inline at the top of the Air Time tab by `AirTimeGlobeCard`.
struct AirTimeGlobeMap: View {
    @ObservedObject var shell: AppShell
    var flat: Bool
    private let distance: CLLocationDistance
    private let hint: String
    private let loads: Bool
    @State private var position: MapCameraPosition
    @State private var layers = GlobeLayers()
    @State private var opened = false
    /// The centre the camera was last sent to for an answer; nil until there is one.
    @State private var shownCentre: GeoPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `inline`: the smaller card on the Air Time tab. It sits a little further out so the whole globe fits the
    /// wide card, and it does not load Air Time itself (the tab does).
    init(shell: AppShell, flat: Bool, inline: Bool) {
        _shell = ObservedObject(wrappedValue: shell)
        self.flat = flat
        distance = inline ? globeInlineDistance : globeDistance
        hint = inline
            ? String(localized: "Drag to look around. Your numbers are below the map.")
            : String(localized: "The numbers are in the sheet below")
        loads = !inline
        // Reduce Motion: no opening move, so the camera starts where it stays.
        let start = UIAccessibility.isReduceMotionEnabled ? distance : distance * 1.5
        _position = State(initialValue: globeCamera((inline ? inlineGlobeCentre : globeCentre)(shell.airTimeStore.state.airTime), distance: start))
    }

    var body: some View {
        let state = shell.airTimeStore.state
        let routes = state.airTime?.routes ?? []
        let next = recentre(state.airTime, shown: shownCentre)
        map(routesTotal: max(state.airTime?.routesTotal ?? 0, routes.count))
            .onChange(of: routes, initial: true) {
                layers = GlobeLayers(routes: routes)
            }
            .onChange(of: next) { _, next in
                // The answer of another chip arrived: re-centre once. Never a spin, and no move while it loads.
                guard let next else { return }
                shownCentre = next
                if reduceMotion {
                    position = globeCamera(next, distance: distance)
                } else {
                    withAnimation(.easeInOut(duration: 0.6)) {
                        position = globeCamera(next, distance: distance)
                    }
                }
            }
            .task {
                if loads { await shell.airTimeStore.load() }
                guard !opened else { return }
                opened = true
                shownCentre = recentre(shell.airTimeStore.state.airTime, shown: nil)
                // The one opening move: from 1.5 times further out to the resting distance. Not with Reduce Motion.
                if !reduceMotion {
                    withAnimation(.easeInOut(duration: 1.2)) {
                        position = globeCamera(shownCentre ?? globeDefaultCentre, distance: distance)
                    }
                } else {
                    position = globeCamera(shownCentre ?? globeDefaultCentre, distance: distance)
                }
            }
    }

    private func recentre(_ answer: AirTime?, shown: GeoPoint?) -> GeoPoint? {
        guard !loads else { return globeRecentre(answer, shown: shown) }
        guard let answer, !answer.base.airports.isEmpty || !answer.routes.isEmpty else { return nil }
        let centre = inlineGlobeCentre(answer)
        return centre == shown ? nil : centre
    }

    /// Imagery on a globe, or the flat muted map at the same centre. Pan, zoom and rotate; one VoiceOver element.
    private func map(routesTotal: Int) -> some View {
        // On imagery the arcs and dots use the dark-map values in both themes; the flat map uses the app's tokens.
        let arcColor = flat ? FlyColor.mapRoute.opacity(0.8) : Color(rgb: 0xE6E8EC).opacity(0.8)
        let dotFill = flat ? FlyColor.mapAirport : Color(rgb: 0x0E1117)
        let dotRing = flat ? FlyColor.mapAirportRing : Color(rgb: 0xB4BAC4)
        let style: MapStyle = flat
            ? MapStyle.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll)
            : MapStyle.imagery(elevation: .realistic)
        return Map(position: $position, interactionModes: [.pan, .zoom, .rotate]) {
            ForEach(layers.arcs) { arc in
                MapPolyline(arc.line)
                    .stroke(arcColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            ForEach(layers.dots) { dot in
                Annotation("", coordinate: dot.coordinate, anchor: .center) {
                    Circle()
                        .fill(dotFill)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().stroke(dotRing, lineWidth: 1.5))
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(style)
        .mapControlVisibility(.hidden)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Globe with your routes: \(routesTotal) routes between \(layers.dots.count) airports"))
        .accessibilityHint(hint)
    }
}

/// The globe as the first thing on the Air Time tab: a rounded card with the Flat map/Globe toggle and a button that
/// opens the full-screen globe. Both controls sit at the top right, clear of the Apple Maps legal label (bottom left).
struct AirTimeGlobeCard: View {
    @ObservedObject var shell: AppShell
    var height: CGFloat
    var expand: () -> Void
    @State private var flat = false

    var body: some View {
        AirTimeGlobeMap(shell: shell, flat: flat, inline: true)
            .frame(height: height)
            .background(Color.black)
            .clipShape(.rect(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(FlyColor.outlineVariant, lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 8) {
                    GlobeControl(
                        title: flat ? String(localized: "Globe") : String(localized: "Flat map"),
                        systemImage: flat ? "globe" : "map"
                    ) {
                        flat.toggle()
                    }
                    GlobeControl(
                        title: String(localized: "Open globe"),
                        systemImage: "arrow.up.left.and.arrow.down.right",
                        action: expand
                    )
                }
                .padding(10)
            }
            .accessibilityElement(children: .contain)
    }
}

struct AirTimeGlobeScreen: View {
    @ObservedObject var shell: AppShell
    @State private var flat = false
    @State private var showsSheet = true
    @State private var detent: PresentationDetent = .medium
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        GeometryReader { geometry in
            AirTimeGlobeMap(shell: shell, flat: flat, inline: false)
                // The map fills the screen; its bottom safe area is the smallest detent, so the camera's centre and
                // the Apple Maps legal label stay above the sheet.
                .safeAreaPadding(.bottom, geometry.safeAreaInsets.bottom + globeSmallDetent)
                .ignoresSafeArea()
        }
        .overlay(alignment: .top) {
            HStack {
                GlobeControl(title: String(localized: "Close"), systemImage: "xmark") { close() }
                Spacer(minLength: 16)
                GlobeControl(
                    title: flat ? String(localized: "Globe") : String(localized: "Flat map"),
                    systemImage: flat ? "globe" : "map"
                ) {
                    flat.toggle()
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            // Close and the toggle come first in the VoiceOver order, then the map, then the sheet.
            .accessibilitySortPriority(1)
        }
        .background(Color.black.ignoresSafeArea())
        // VoiceOver's escape gesture closes the globe like the Close button.
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { close() }
        // Closing the cover dismisses the sheet first: the sheet goes, then its `onDismiss` closes the cover.
        .sheet(isPresented: $showsSheet, onDismiss: { dismiss() }) {
            GlobeSheet(shell: shell, compact: detent == .height(globeSmallDetent)) { close() }
                .presentationDetents([.height(globeSmallDetent), .medium, .large], selection: $detent)
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationDragIndicator(.visible)
                .presentationBackground(FlyColor.paperRaised)
                .interactiveDismissDisabled()
        }
    }

    private func close() {
        if showsSheet {
            showsSheet = false
        } else {
            dismiss()
        }
    }
}

/// "53 flights · 196,901 km · 11d 15h": under the globe on the tab and in the globe's sheet.
func airTimeSummaryLine(_ airTime: AirTime) -> String {
    let flights = String(localized: "\(airTime.base.flights) flights")
    let distance = String(localized: "\(airTime.base.distanceKm.formatted()) km")
    let time = airTimeDisplay(airTime.base.airborneMinutes)
    return String(localized: "\(flights) · \(distance) · \(time)")
}

/// The sheet over the globe: the year chips, one line of numbers, then the summary fields and the countries.
private struct GlobeSheet: View {
    @ObservedObject var shell: AppShell
    /// At the smallest detent only the chips and the one line show; the rest would be cut by the sheet's edge.
    var compact: Bool
    /// Closes the globe. The sheet cannot be swiped away, so at the large detent (where Close is covered) VoiceOver's
    /// escape gesture needs this.
    var close: () -> Void

    private var store: AirTimeStore { shell.airTimeStore }

    var body: some View {
        let state = store.state
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                AirTimeChipsRow(
                    chips: state.chips(isPro: shell.pro.state.isPro), selection: state.selection, gutter: 16
                ) { selection in
                    Task { await store.select(selection) }
                }
                VStack(alignment: .leading, spacing: 16) {
                    content(state)
                }
                .padding(.horizontal, 16)
            }
            .padding(.top, 20)
            .padding(.bottom, 24)
        }
        .scrollDisabled(compact)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { close() }
    }

    @ViewBuilder
    private func content(_ state: AirTimeState) -> some View {
        if let airTime = state.airTime {
            // P3 B12: crew mode hides Pro offers.
            if airTime.base.proLimited && !shell.pro.state.isPro && !shell.hidesUpsells {
                Text(String(localized: "See your full Air Time"))
                    .font(FlyFont.text(.subheadline, weight: .semibold))
                    .foregroundStyle(FlyColor.ink)
                    .lineLimit(1)
            }
            if airTime.isEmpty {
                Text(verbatim: emptyText(airTime))
                    .font(FlyFont.text(.body))
                    .foregroundStyle(FlyColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(verbatim: airTimeSummaryLine(airTime))
                    .font(FlyFont.text(.headline))
                    .foregroundStyle(FlyColor.ink)
                    .monospacedDigit()
                    // The smallest detent has room for one line only.
                    .lineLimit(compact ? 1 : nil)
                    .minimumScaleFactor(0.7)
                if !compact {
                    AirTimeFieldGrid(fields: airTimeFields(airTime, crewMode: shell.p3.crewMode, includesTime: true))
                    AirTimeCountriesRow(countries: airTime.base.countries)
                }
            }
        } else if let problem = state.problem, !state.isLoading {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Couldn't load your Air Time"))
                    .font(FlyFont.text(.headline))
                    .foregroundStyle(FlyColor.ink)
                Text(verbatim: airTimeProblemText(problem))
                    .font(FlyFont.text(.subheadline))
                    .foregroundStyle(FlyColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button(String(localized: "Try again")) { Task { await store.refresh() } }
                    .font(FlyFont.text(.subheadline, weight: .semibold))
                    .hitTarget()
            }
        } else {
            // Loading: one skeleton line.
            RoundedRectangle(cornerRadius: 6)
                .fill(FlyColor.outlineVariant)
                .frame(width: 220, height: 18)
                .shimmering()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "Loading…"))
        }
    }

    private func emptyText(_ airTime: AirTime) -> String {
        if airTime.base.scope == .year {
            return String(localized: "Nothing flown in \(String(airTime.base.year)) yet. Flights you track show up here once they land.")
        }
        return String(localized: "Flights you track show up here once they land.")
    }
}
