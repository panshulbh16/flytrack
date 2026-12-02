import FlyTrackCore
import SwiftUI
import UIKit

// The Air Time tab (docs/AIR_TIME_SPEC.md section 2): year chips, the summary stub card, time lost to delays, the
// most-flown plane and the first rows of the Flight log. The server decides every number (`my_passport`).

/// The state of Air Time for SwiftUI. One instance lives on `AppShell`, so the tab, the Flight log, the Route map
/// and the Delay report show the same chip and the same kept answers.
@MainActor
@Observable
final class AirTimeStore {
    var state: AirTimeState
    let model: AirTimeModel

    init(model: AirTimeModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }

    func load() async { await model.load() }
    func refresh() async { await model.refresh() }
    func select(_ selection: AirTimeSelection) async { await model.select(selection) }
    /// A flight was added to or removed from Air Time.
    func invalidate() { model.invalidate() }
    func reset() { model.reset() }
}

func airTimeProblemText(_ problem: PassportProblem) -> String {
    switch problem {
    case .offline: return FlyStateText.offline
    case .notConfigured: return String(localized: "Backend not configured.")
    case .failed: return FlyStateText.error
    }
}

/// After a chip change has loaded, VoiceOver hears the scope and the flight count once ("2025, 18 flights").
/// Only the screen on top speaks; nothing is said while numbers roll.
private struct AirTimeAnnouncement: ViewModifier {
    let state: AirTimeState
    @State private var isVisible = false
    @State private var pending = false

    func body(content: Content) -> some View {
        content
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
            .onChange(of: state.selection) { pending = true }
            .onChange(of: state.isLoading) { _, loading in
                guard !loading, pending else { return }
                pending = false
                guard isVisible, state.problem == nil, let airTime = state.airTime else { return }
                let flights = String(localized: "\(airTime.base.flights) flights")
                UIAccessibility.post(notification: .announcement, argument: "\(airTimeScopeLine(airTime)), \(flights)")
            }
    }
}

extension View {
    func airTimeAnnouncement(_ state: AirTimeState) -> some View { modifier(AirTimeAnnouncement(state: state)) }
}

/// The chips row as each Air Time screen pins it under its title; grey capsules stand in before the first answer.
struct AirTimePinnedChips: View {
    @ObservedObject var shell: AppShell
    var gutter: CGFloat = 16
    /// Called after the shared selection changed (the Flight log reloads its list).
    var onSelect: ((AirTimeSelection) -> Void)?

    var body: some View {
        let state = shell.airTimeStore.state
        Group {
            if state.airTime == nil && state.years.isEmpty && state.isLoading {
                HStack(spacing: 8) {
                    ForEach(0..<5, id: \.self) { _ in
                        Capsule().fill(FlyColor.outlineVariant).frame(width: 64, height: 28)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, gutter)
                .frame(minHeight: 44)
                .accessibilityHidden(true)
            } else {
                AirTimeChipsRow(
                    chips: state.chips(isPro: shell.pro.state.isPro), selection: state.selection, gutter: gutter
                ) { selection in
                    onSelect?(selection)
                    Task { await shell.airTimeStore.select(selection) }
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FlyColor.paper)
    }
}

struct AirTimeScreen: View {
    @ObservedObject var shell: AppShell
    /// True as the root of the Air Time tab: it carries the profile button.
    var isTabRoot = true
    @State private var screenWidth: CGFloat = 0
    @State private var shareItem: ShareImageItem?
    @State private var shareFailed = false
    /// The globe (section 6), a full-screen cover over the tab.
    @State private var showsGlobe = false

    private var store: AirTimeStore { shell.airTimeStore }

    /// 16 pt, or 20 pt on wide phones (400 pt and up).
    private var gutter: CGFloat { screenWidth >= 400 ? 20 : 16 }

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
            .refreshable { await store.refresh() }
        }
        .navigationTitle(String(localized: "Air Time"))
        .toolbar {
            // The globe opens from the tab's leading side (a pushed copy of this screen has its back button there).
            if isTabRoot {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "Open globe"), systemImage: "globe.europe.africa") { showsGlobe = true }
                }
            }
            // Share (hidden while there is nothing to share), then the profile button.
            if let airTime = state.airTime, !airTime.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "Share my Air Time"), systemImage: "square.and.arrow.up") { share(airTime) }
                }
            }
            if isTabRoot {
                ToolbarItem(placement: .topBarTrailing) {
                    ProfileMenuButton(shell: shell)
                }
            }
        }
        .sheet(item: $shareItem) { item in
            ImageActivitySheet(image: item.image, text: item.text).ignoresSafeArea()
        }
        .alert(String(localized: "Couldn't share the card. Try again."), isPresented: $shareFailed) {
            Button(String(localized: "OK"), role: .cancel) {}
        }
        .fullScreenCover(isPresented: $showsGlobe) {
            AirTimeGlobeScreen(shell: shell)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { screenWidth = $0 }
        .airTimeAnnouncement(state)
        .task { await store.load() }
    }

    @ViewBuilder
    private func content(_ state: AirTimeState) -> some View {
        if let airTime = state.airTime {
            if state.problem != nil {
                AirTimeStaleNotice { Task { await store.refresh() } }
            }
            // P3 B12: crew mode hides Pro offers.
            if airTime.base.proLimited && !shell.pro.state.isPro && !shell.p3.crewMode {
                AirTimeProPrompt { shell.path.append(Route.paywall) }
            }
            if airTime.isEmpty {
                empty(airTime)
            } else {
                AirTimeSummaryCard(
                    airTime: airTime, crewMode: shell.p3.crewMode, share: { share(airTime) },
                    openRouteMap: { shell.path.append(Route.routeMap) }
                )
                .riseIn()
                AirTimeDelayCard(airTime: airTime) { shell.path.append(Route.delayReport) }
                    .riseIn(delay: 0.05)
                if let plane = airTime.aircraftTop {
                    AirTimePlaneCard(plane: plane)
                        .riseIn(delay: 0.1)
                }
                if !state.preview.isEmpty {
                    logPreview(state.preview)
                }
            }
        } else if state.isLoading {
            AirTimeSkeleton()
        } else if let problem = state.problem {
            FlyStateView(
                title: String(localized: "Couldn't load your Air Time"),
                message: airTimeProblemText(problem),
                systemImage: problem == .offline ? "wifi.slash" : "exclamationmark.triangle",
                actionTitle: String(localized: "Try again"),
                action: { Task { await store.refresh() } }
            )
            .padding(.top, 24)
        } else {
            // Nothing asked yet (the first `.task` has not run): the same frame as loading.
            AirTimeSkeleton()
        }
    }

    /// Nothing flown: the overview chip offers Add flight; a year says so in a line.
    @ViewBuilder
    private func empty(_ airTime: AirTime) -> some View {
        if airTime.base.scope == .year {
            Text(String(localized: "Nothing flown in \(String(airTime.base.year)) yet. Flights you track show up here once they take off."))
                .font(FlyFont.text(.body))
                .foregroundStyle(FlyColor.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        } else {
            FlyStateView(
                title: String(localized: "No flights yet"),
                message: String(localized: "Flights you track show up here once they take off."),
                systemImage: "airplane",
                actionTitle: String(localized: "Add flight"),
                action: { shell.path.append(Route.add(AddFlightPrefill())) }
            )
            .padding(.top, 24)
        }
    }

    /// The first rows of the Flight log, and the way into all of it (2.8).
    private func logPreview(_ rows: [PastFlight]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                shell.path.append(Route.flightLog)
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text(String(localized: "Flight log"))
                        .font(FlyFont.text(.title3, weight: .semibold))
                        .foregroundStyle(FlyColor.ink)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Text(String(localized: "See all"))
                        .font(FlyFont.text(.subheadline, weight: .semibold))
                        .foregroundStyle(FlyColor.primary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    FlightLogRowView(row: row, open: openAction(row))
                    if index < rows.count - 1 {
                        Hairline().padding(.leading, 68)
                    }
                }
            }
            .flyCard(padding: 0)
        }
        .padding(.top, 8)
    }

    /// A tracked flight opens its detail; a calendar flight has no action.
    private func openAction(_ row: PastFlight) -> (() -> Void)? {
        guard let flightId = row.flightId else { return nil }
        return { shell.openFlight(flightId) }
    }

    private func share(_ airTime: AirTime) {
        guard let image = renderAirTimeCard(airTime) else {
            shareFailed = true
            return
        }
        shareItem = ShareImageItem(
            image: image, text: airTimeShareText(flights: airTime.base.flights, distanceKm: airTime.base.distanceKm)
        )
    }
}
