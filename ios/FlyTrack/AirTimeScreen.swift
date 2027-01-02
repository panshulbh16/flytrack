import FlyTrackCore
import SwiftUI
import UIKit

// The Air Time tab (docs/AIR_TIME_SPEC.md section 2): year chips, the globe with one line of numbers under it, then
// "Your stats" (closed by default): the summary stub card, time lost to delays, the most-flown plane and the first
// rows of the Flight log. The server decides every number (`my_passport`).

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
    @State private var screenSize: CGSize = .zero
    /// Of the pinned year chips; they grow with the text size.
    @State private var chipsHeight: CGFloat = 52
    @State private var shareItem: ShareImageItem?
    @State private var shareFailed = false
    @State private var reviewFormat: ReviewFormat = .story
    /// The full-screen globe (section 6), a cover over the tab.
    @State private var showsGlobe = false
    /// "Your stats": closed until the person opens it, then kept open.
    @SceneStorage("flightnudge.airtime.stats.expanded") private var statsExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var store: AirTimeStore { shell.airTimeStore }

    /// 16 pt, or 20 pt on wide phones (400 pt and up).
    private var gutter: CGFloat { screenSize.width >= 400 ? 20 : 16 }

    /// 340 pt, or 260 pt on short screens (iPhone SE, landscape) so there is room left to start a scroll.
    private var globeHeight: CGFloat { screenSize.height > 0 && screenSize.height < 560 ? 260 : 340 }

    var body: some View {
        let state = store.state
        PaperScreen {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Outside `content` so a chip change (which can clear `airTime` while it loads) keeps the map.
                    AirTimeGlobeCard(shell: shell, height: globeHeight) { showsGlobe = true }
                    content(state)
                }
                .padding(.horizontal, gutter)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .pullToRefresh { await store.refresh() }
            // The chips sit above the scroll view, not as an inset over it: while the dark globe scrolled under the bar,
            // iOS turned the clock and title white on paper. An overlay, so that this stays the first scroll view, the
            // one a second tap on the tab takes back to the top.
            .padding(.top, chipsHeight)
            .overlay(alignment: .top) {
                AirTimePinnedChips(shell: shell, gutter: gutter)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { chipsHeight = $0 }
            }
        }
        .navigationTitle(String(localized: "Air Time"))
        // Inline: the pinned chips' background covers a large title and leaves an empty gap above them.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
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
        .onGeometryChange(for: CGSize.self) { $0.size } action: { screenSize = $0 }
        .airTimeAnnouncement(state)
        .task { await store.load() }
    }

    @ViewBuilder
    private func content(_ state: AirTimeState) -> some View {
        if let airTime = state.airTime {
            if !airTime.isEmpty {
                Text(verbatim: airTimeSummaryLine(airTime))
                    .font(FlyFont.text(.headline))
                    .foregroundStyle(FlyColor.ink)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            // P3 B12: crew mode hides Pro offers.
            if airTime.base.proLimited && !shell.pro.state.isPro && !shell.hidesUpsells {
                proLine
            }
            if state.problem != nil {
                AirTimeStaleNotice { Task { await store.refresh() } }
            }
            if airTime.isEmpty {
                empty(airTime)
            } else {
                if let year = airTime.reviewYear(selection: state.selection, today: state.today) {
                    if state.selection == .overview {
                        Button(String(localized: "See my \(String(year)) recap")) {
                            Task { await store.select(.year(year)) }
                        }
                        .hitTarget()
                    } else {
                        review(airTime)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    statsToggle
                    if !statsExpanded {
                        AirTimeStatsPreview(answer: airTime)
                    }
                }
                if statsExpanded {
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
            }
        } else if state.isLoading {
            statsToggle
            if statsExpanded { AirTimeSkeleton() }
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
            statsToggle
            if statsExpanded { AirTimeSkeleton() }
        }
    }

    /// The free plan covers the last 12 months (2.7): one line under the globe that opens the plans. Not dismissible.
    private var proLine: some View {
        Button {
            shell.path.append(Route.paywall)
        } label: {
            HStack {
                Text(String(localized: "See your full Air Time"))
                    .font(FlyFont.text(.subheadline, weight: .semibold))
                    .foregroundStyle(FlyColor.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FlyColor.primary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(String(localized: "The free plan covers your last 12 months. FlightNudge Pro adds every older flight to your map and numbers."))
    }

    /// The header that opens and closes "Your stats", like Past flights on the Flights tab.
    private var statsToggle: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                statsExpanded.toggle()
            }
        } label: {
            HStack {
                Text(String(localized: "Your stats"))
                    .font(FlyFont.text(.title2, weight: .semibold))
                    .foregroundStyle(FlyColor.ink)
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .semibold))
                    .rotationEffect(.degrees(statsExpanded ? 0 : -90))
                    .foregroundStyle(FlyColor.accent)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(statsExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
    }

    /// Nothing flown: the overview chip offers Add flight; a year says so in a line.
    @ViewBuilder
    private func empty(_ airTime: AirTime) -> some View {
        if airTime.base.scope == .year {
            Text(String(localized: "Nothing flown in \(String(airTime.base.year)) yet. Flights you track show up here once they land."))
                .font(FlyFont.text(.body))
                .foregroundStyle(FlyColor.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        } else {
            FlyStateView(
                title: String(localized: "No flights yet"),
                message: String(localized: "Flights you track show up here once they land."),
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

    private func review(_ airTime: AirTime) -> some View {
        let card = AirTimeReviewCard(airTime: airTime, format: reviewFormat)
        return VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "Year in review"))
                .font(FlyFont.text(.title2, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Picker(String(localized: "Image format"), selection: $reviewFormat) {
                Text(String(localized: "Story · 9:16")).tag(ReviewFormat.story)
                Text(String(localized: "Post · 4:5")).tag(ReviewFormat.feed)
            }
            .pickerStyle(.segmented)
            GeometryReader { geo in
                card.scaleEffect(geo.size.width / card.size.width, anchor: .topLeading)
            }
            .aspectRatio(card.size.width / card.size.height, contentMode: .fit)
            .frame(maxWidth: min(360, 480 * card.size.width / card.size.height))
            .clipShape(.rect(cornerRadius: 16))
            .frame(maxWidth: .infinity)
            Button {
                guard let image = card.render() else {
                    shareFailed = true
                    return
                }
                shareItem = ShareImageItem(image: image, text: card.title)
            } label: {
                Label(String(localized: "Share my year"), systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(FlyColor.paper)
            .hitTarget()
        }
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

private struct AirTimeStatsPreview: View {
    let answer: AirTime
    @Environment(\.dynamicTypeSize) private var size

    private func label(_ metric: AirTime.PreviewMetric) -> String {
        switch metric {
        case .airports: String(localized: "Airports")
        case .countries: String(localized: "Countries")
        case .airlines: String(localized: "Airlines")
        }
    }

    var body: some View {
        let counts = answer.previewCounts
        let layout = size >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        if !counts.isEmpty || answer.repeatedRoute != nil {
            VStack(alignment: .leading, spacing: 14) {
                if !counts.isEmpty {
                    layout {
                        ForEach(counts, id: \.metric) { item in
                            VStack(spacing: 3) {
                                Text(item.count.formatted())
                                    .font(FlyFont.text(.title, weight: .semibold))
                                    .foregroundStyle(FlyColor.primary)
                                    .monospacedDigit()
                                Text(label(item.metric))
                                    .font(FlyFont.text(.footnote))
                                    .foregroundStyle(FlyColor.muted)
                            }
                            .frame(maxWidth: .infinity)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(label(item.metric))
                            .accessibilityValue(item.count.formatted())
                        }
                    }
                }
                if let route = answer.repeatedRoute {
                    if !counts.isEmpty { Divider() }
                    let value = String(localized: "\(route.dep) → \(route.arr), \(route.count) times")
                    layout {
                        Text(String(localized: "Most flown route"))
                            .foregroundStyle(FlyColor.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(verbatim: value)
                            .foregroundStyle(FlyColor.primary)
                            .fontWeight(.semibold)
                    }
                    .font(FlyFont.text(.subheadline))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(String(localized: "Most flown route"))
                    .accessibilityValue(value)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            .background(FlyColor.paperRaised, in: RoundedRectangle(cornerRadius: 20))
        }
    }
}
