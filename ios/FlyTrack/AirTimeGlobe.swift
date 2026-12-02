import FlyTrackCore
import MapKit
import SwiftUI
import UIKit

// The globe (docs/AIR_TIME_SPEC.md section 6, iOS only): a full-screen view of every route of the selected chip,
// behind a draggable sheet with the numbers. Opened from the Air Time tab's leading toolbar button with a
// `fullScreenCover`. The globe never spins by itself; with Reduce Motion the camera is set directly.

private let globeDistance: CLLocationDistance = 20_000_000
private let globeOpeningDistance: CLLocationDistance = 30_000_000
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

struct AirTimeGlobeScreen: View {
    @ObservedObject var shell: AppShell
    @State private var position: MapCameraPosition
    @State private var layers = GlobeLayers()
    @State private var flat = false
    @State private var showsSheet = true
    @State private var detent: PresentationDetent = .medium
    @State private var opened = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(shell: AppShell) {
        _shell = ObservedObject(wrappedValue: shell)
        // Reduce Motion: no opening move, so the camera starts where it stays.
        let distance = UIAccessibility.isReduceMotionEnabled ? globeDistance : globeOpeningDistance
        _position = State(initialValue: globeCamera(globeCentre(shell.airTimeStore.state.airTime), distance: distance))
    }

    var body: some View {
        let state = shell.airTimeStore.state
        let routes = state.airTime?.routes ?? []
        let centre = globeCentre(state.airTime)
        GeometryReader { geometry in
            map(routesTotal: max(state.airTime?.routesTotal ?? 0, routes.count))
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
        .onChange(of: routes, initial: true) {
            layers = GlobeLayers(routes: routes)
        }
        .onChange(of: centre) { _, next in
            // The chip changed (or its answer arrived): re-centre once. Never a spin.
            if reduceMotion {
                position = globeCamera(next, distance: globeDistance)
            } else {
                withAnimation(.easeInOut(duration: 0.6)) {
                    position = globeCamera(next, distance: globeDistance)
                }
            }
        }
        .task {
            await shell.airTimeStore.load()
            guard !opened else { return }
            opened = true
            // The one opening move: from 30,000 km out to 20,000 km. Not with Reduce Motion.
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 1.2)) {
                    position = globeCamera(globeCentre(shell.airTimeStore.state.airTime), distance: globeDistance)
                }
            } else {
                position = globeCamera(globeCentre(shell.airTimeStore.state.airTime), distance: globeDistance)
            }
        }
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
        .accessibilityHint(String(localized: "The numbers are in the sheet below"))
    }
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
            if airTime.base.proLimited && !shell.pro.state.isPro && !shell.p3.crewMode {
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
                Text(verbatim: summaryLine(airTime))
                    .font(FlyFont.text(.headline))
                    .foregroundStyle(FlyColor.ink)
                    .monospacedDigit()
                    .lineLimit(1)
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

    /// "53 flights · 196,901 km · 11d 15h".
    private func summaryLine(_ airTime: AirTime) -> String {
        let flights = String(localized: "\(airTime.base.flights) flights")
        let distance = String(localized: "\(airTime.base.distanceKm.formatted()) km")
        let time = airTimeDisplay(airTime.base.airborneMinutes)
        return String(localized: "\(flights) · \(distance) · \(time)")
    }

    private func emptyText(_ airTime: AirTime) -> String {
        if airTime.base.scope == .year {
            return String(localized: "Nothing flown in \(String(airTime.base.year)) yet. Flights you track show up here once they take off.")
        }
        return String(localized: "Flights you track show up here once they take off.")
    }
}
