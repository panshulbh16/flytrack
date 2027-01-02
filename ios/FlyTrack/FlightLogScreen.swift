import FlyTrackCore
import SwiftUI

// The Flight log (docs/AIR_TIME_SPEC.md section 3): every past flight, with search and sort. The server sorts,
// searches, groups and counts (`my_past_flights`); this screen only draws what it sends, a page of 50 at a time.

@MainActor
@Observable
final class FlightLogStore {
    var state: FlightLogState
    let model: FlightLogModel

    init(model: FlightLogModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }

    func load() async { await model.load() }
    func refresh() async { await model.refresh() }
    func select(_ selection: AirTimeSelection) async { await model.select(selection) }
    func tap(_ chip: FlightLogSortChip) async { await model.tap(chip) }
    func setQuery(_ text: String) async { await model.setQuery(text) }
    func rowAppeared(_ id: String) async { await model.rowAppeared(id) }
    func loadMore() async { await model.loadMore() }
}

struct FlightLogScreen: View {
    @ObservedObject var shell: AppShell
    @State private var store: FlightLogStore?
    @State private var choosingStory = false
    @State private var selectedFlights: [PastFlight] = []
    @State private var sequence: TravelSequence?
    @State private var query = ""
    @State private var screenWidth: CGFloat = 0
    @State private var sortTicks = 0
    /// Row density (docs/AIR_TIME_SPEC.md 3.4), kept on the device: `comfortable` or `compact`.
    @AppStorage(flightLogDensityKey) private var storedDensity = FlightLogDensity.comfortable.rawValue
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Comfortable at accessibility text sizes, whatever is stored (the toggle is hidden there).
    private var density: FlightLogDensity {
        effectiveDensity(stored: storedDensity, largeText: typeSize.isAccessibilitySize)
    }

    /// 16 pt, or 20 pt on wide phones (400 pt and up).
    private var gutter: CGFloat { screenWidth >= 400 ? 20 : 16 }

    var body: some View {
        PaperScreen {
            ScrollView {
                if let store {
                    list(store)
                        .padding(.horizontal, gutter)
                        .padding(.bottom, 24)
                } else {
                    FlightLogSkeleton()
                        .padding(.horizontal, gutter)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    AirTimePinnedChips(shell: shell, gutter: gutter) { selection in
                        selectedFlights.removeAll()
                        Task { await store?.select(selection) }
                    }
                    sortChips
                    if choosingStory {
                        HStack {
                            Text("Pick up to 6 flights you took, in story order.")
                                .font(.subheadline)
                            Spacer()
                            Button("Next (\(selectedFlights.count))") {
                                sequence = TravelSequence(flights: selectedFlights, routes: shell.airTimeStore.state.airTime?.routes ?? [])
                            }
                            .disabled(selectedFlights.isEmpty)
                        }
                        .padding(8)
                    }
                }
                .background(FlyColor.paper)
            }
            .pullToRefresh { await store?.refresh() }
        }
        .navigationTitle(String(localized: "Flight log"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $sequence) { story in
            TravelStoryEditor(story: story)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(choosingStory ? "Cancel" : "Create story") {
                    selectedFlights.removeAll()
                    choosingStory.toggle()
                }
                    .disabled(!choosingStory && store?.state.rows.isEmpty != false)
            }
            // The compact layout is not offered at accessibility text sizes. The label names the action.
            if !typeSize.isAccessibilitySize {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(
                        density == .comfortable ? String(localized: "Show compact rows") : String(localized: "Show larger rows"),
                        systemImage: density == .comfortable ? "list.bullet" : "rectangle.grid.1x2"
                    ) {
                        storedDensity = density.toggled.rawValue
                    }
                }
            }
        }
        .searchable(
            text: $query, placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text(String(localized: "Search flights, cities, airlines"))
        )
        .autocorrectionDisabled()
        .onChange(of: query) { _, text in
            Task { await store?.setQuery(text) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { screenWidth = $0 }
        .airTimeAnnouncement(shell.airTimeStore.state)
        .task {
            let selection = shell.airTimeStore.state.selection
            if store == nil {
                store = FlightLogStore(model: FlightLogModel(source: shell.pastFlights, selection: selection))
            }
            // The chip may have changed on another Air Time screen while this one was covered.
            await store?.select(selection)
            await store?.load()
            await shell.airTimeStore.load()
        }
    }

    // MARK: sort chips (3.3)

    private var sortChips: some View {
        let sort = store?.state.sort ?? .dateDesc
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(FlightLogSortChip.allCases, id: \.self) { chip in
                    let selected = sort.chip == chip
                    Button {
                        sortTicks += 1
                        Task { await store?.tap(chip) }
                    } label: {
                        HStack(spacing: 4) {
                            Text(sortTitle(chip))
                                .font(FlyFont.text(.subheadline, weight: selected ? .semibold : .regular))
                            if chip == .date && selected {
                                Image(systemName: sort == .dateAsc ? "arrow.up" : "arrow.down")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                        }
                        .foregroundStyle(selected ? FlyColor.ink : FlyColor.muted)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .background(selected ? FlyColor.highlight : Color.clear, in: Capsule())
                        .overlay(Capsule().stroke(selected ? Color.clear : FlyColor.outlineVariant, lineWidth: 1))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(sortSpoken(chip, sort: sort))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, gutter)
        }
        .sensoryFeedback(FlyHaptics.timelineToggle, trigger: sortTicks)
    }

    private func sortTitle(_ chip: FlightLogSortChip) -> String {
        switch chip {
        case .date: return String(localized: "Date")
        case .from: return String(localized: "From")
        case .to: return String(localized: "To")
        case .airline: return String(localized: "Airline")
        case .plane: return String(localized: "Plane")
        case .reg: return String(localized: "Plane registration")
        }
    }

    private func sortSpoken(_ chip: FlightLogSortChip, sort: FlightLogSort) -> String {
        guard chip == .date, sort.chip == .date else { return sortTitle(chip) }
        return sort == .dateAsc ? String(localized: "Date, oldest first") : String(localized: "Date, newest first")
    }

    // MARK: list

    @ViewBuilder
    private func list(_ store: FlightLogStore) -> some View {
        let state = store.state
        if state.rows.isEmpty {
            if state.isLoading || (!state.loaded && state.problem == nil) {
                FlightLogSkeleton()
            } else if let problem = state.problem {
                FlyStateView(
                    title: String(localized: "Couldn't load your Air Time"),
                    message: airTimeProblemText(problem),
                    systemImage: problem == .offline ? "wifi.slash" : "exclamationmark.triangle",
                    actionTitle: String(localized: "Try again"),
                    action: { Task { await store.refresh() } }
                )
                .padding(.top, 24)
            } else if state.isNoMatch {
                FlyStateView(
                    title: String(localized: "No flights match"),
                    message: String(localized: "Try a flight number, a city or an airline."),
                    systemImage: "magnifyingglass"
                )
                .padding(.top, 24)
            } else {
                VStack(spacing: 16) {
                    FlyStateView(
                        title: String(localized: "No flights yet"),
                        message: String(localized: "Flights you track show up here once they take off."),
                        systemImage: "airplane",
                        actionTitle: String(localized: "Add flight"),
                        action: { shell.path.append(Route.add(AddFlightPrefill())) }
                    )
                    if state.showsHiddenRow { hiddenRow(state.hidden) }
                }
                .padding(.top, 24)
            }
        } else {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(state.sections) { section in
                    Section {
                        ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, row in
                            rowView(row, sort: state.sort, isFirst: index == 0, isLast: index == section.rows.count - 1)
                                .onAppear { Task { await store.rowAppeared(row.id) } }
                        }
                    } header: {
                        header(section, sort: state.sort)
                    }
                }
                footer(store, state)
            }
        }
    }

    /// One row on the raised surface; the first and last row of a group round its corners, hairlines sit between.
    private func rowView(_ row: PastFlight, sort: FlightLogSort, isFirst: Bool, isLast: Bool) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: isFirst ? 14 : 0, bottomLeadingRadius: isLast ? 14 : 0,
            bottomTrailingRadius: isLast ? 14 : 0, topTrailingRadius: isFirst ? 14 : 0
        )
        let rowDensity = density
        let rank = selectedFlights.firstIndex { $0.id == row.id }
        return HStack(spacing: 0) {
            if choosingStory {
                Image(systemName: rank.map { "\($0 + 1).circle.fill" } ?? "circle")
                    .foregroundStyle(FlyColor.accent).padding(.leading, 8).accessibilityHidden(true)
            }
            FlightLogRowView(row: row, sort: sort, density: rowDensity, open: openAction(row))
                .accessibilityValue(rank.map { "Selected, position \($0 + 1)" } ?? "")
        }
        .disabled(choosingStory && rank == nil && selectedFlights.count >= TravelSequence.limit)
            .background(FlyColor.paperRaised)
            .overlay(alignment: .bottom) {
                // The rule starts under the text: after the 40 pt tile, or the compact row's 28 pt one.
                if !isLast { Hairline().padding(.leading, rowDensity == .compact ? 54 : 68) }
            }
            .clipShape(shape)
    }

    private func openAction(_ row: PastFlight) -> (() -> Void)? {
        if choosingStory {
            return {
                if let index = selectedFlights.firstIndex(where: { $0.id == row.id }) {
                    selectedFlights.remove(at: index)
                } else if selectedFlights.count < TravelSequence.limit {
                    selectedFlights.append(row)
                }
            }
        }
        guard let flightId = row.flightId else { return nil }
        return { shell.openFlight(flightId) }
    }

    /// The group header: its text on the left, the server's count for the whole filtered set on the right.
    private func header(_ section: FlightLogSection, sort: FlightLogSort) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: headerTitle(section, sort: sort))
                .font(FlyFont.caption)
                .foregroundStyle(FlyColor.accent)
            Spacer(minLength: 8)
            Text(String(localized: "\(section.count) flights"))
                .font(FlyFont.caption)
                .foregroundStyle(FlyColor.muted)
                .monospacedDigit()
        }
        .padding(.horizontal, 4)
        .padding(.top, 16)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(FlyColor.paper)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func headerTitle(_ section: FlightLogSection, sort: FlightLogSort) -> String {
        if section.isUnknown { return String(localized: "Not known") }
        let first = section.rows.first
        switch sort {
        case .dateDesc, .dateAsc, .plane, .reg:
            return section.key
        case .from:
            return placeTitle(section.key, city: first?.depCity)
        case .to:
            return placeTitle(section.key, city: first?.arrCity)
        case .airline:
            return airlineDisplayName(name: first?.airlineName, carrier: section.key) ?? section.key
        }
    }

    /// "SYD · Sydney", or the code alone when the city is not known.
    private func placeTitle(_ code: String, city: String?) -> String {
        guard let city, !city.isEmpty else { return code }
        return String(localized: "\(code) · \(city)")
    }

    @ViewBuilder
    private func footer(_ store: FlightLogStore, _ state: FlightLogState) -> some View {
        if state.isLoadingMore {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.top, 12)
        } else if state.moreFailed {
            HStack(spacing: 12) {
                Text(String(localized: "Couldn't load more flights."))
                    .font(FlyFont.text(.subheadline))
                    .foregroundStyle(FlyColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(String(localized: "Try again")) { Task { await store.loadMore() } }
                    .font(FlyFont.text(.subheadline, weight: .semibold))
                    .hitTarget()
            }
            .padding(.top, 12)
        } else if !state.hasMore && state.showsHiddenRow {
            hiddenRow(state.hidden)
                .padding(.top, 16)
        }
    }

    /// The free plan ends the list here (3.6). Crew mode shows the text without the offer.
    private func hiddenRow(_ hidden: Int) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "lock.fill")
                .font(.system(size: 14))
                .foregroundStyle(FlyColor.faint)
                .accessibilityHidden(true)
            Text(String(localized: "\(hidden) older flights are in Pro"))
                .font(FlyFont.text(.subheadline))
                .foregroundStyle(FlyColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if !shell.hidesUpsells {
                Button(String(localized: "See plans")) { shell.path.append(Route.paywall) }
                    .font(FlyFont.text(.subheadline, weight: .semibold))
                    .hitTarget()
            }
        }
        .flyCard(padding: 12)
    }
}

/// Eight placeholder rows while the first page loads. One VoiceOver element.
private struct FlightLogSkeleton: View {
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<8, id: \.self) { index in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 8).fill(FlyColor.outlineVariant).frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "SQ 221 · SIN → SYD").font(FlyFont.text(.footnote))
                        Text(verbatim: "Singapore to Sydney").font(FlyFont.text(.headline))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(minHeight: 64)
                if index < 7 { Hairline().padding(.leading, 68) }
            }
        }
        .shimmering()
        .flyCard(padding: 0)
        .padding(.top, 16)
        .foregroundStyle(FlyColor.muted)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Loading…"))
    }
}
