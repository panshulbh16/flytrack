import FlyTrackCore
import SwiftUI

// P3 B5: the "By route" tab of Add flight: from / to boxes that suggest bundled airports as you type, a date, an
// optional airline, and one card per departure.

enum AddFlightTab: String, CaseIterable, Hashable {
    case number, route
}

@MainActor
@Observable
final class RouteStore {
    var state: RouteSearchState
    let model: RouteSearchModel
    init(model: RouteSearchModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }
}

struct RouteSearchSection: View {
    let store: RouteStore
    let airports: AirportList
    /// Of the form this section sits in.
    let scroll: ScrollViewProxy
    /// The free plan's tracking limit offers "See Pro plans". Nil in crew mode (no Pro mentions).
    var openPaywall: (() -> Void)? = nil
    @State private var pickingDate = false
    @FocusState private var focus: RouteEnd?
    @FocusState private var airlineFocused: Bool

    enum RouteEnd: Hashable {
        case from, to
    }

    /// Suggestions under a box while typing.
    private static let suggestionLimit = 6
    private static let airportsRow = "route-airports"

    var body: some View {
        Section {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    airportBox(.from)
                    airportBox(.to)
                }
                Button(String(localized: "Swap airports"), systemImage: "arrow.up.arrow.down") { store.model.swap() }
                .labelStyle(.iconOnly)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(FlyColor.primary)
                .frame(width: 44, height: 44)
                .background(FlyColor.paper, in: Circle())
                .overlay(Circle().stroke(FlyColor.outlineVariant, lineWidth: 1))
                .contentShape(Circle())
                .disabled(store.state.isTracking)
            }
            // Borderless, or a tap anywhere in the Form row fires every button in it.
            .buttonStyle(.borderless)
            .id(Self.airportsRow)
            // The form keeps only the field above the keyboard, so bring the suggestions under it up too.
            .onChange(of: [isTyping(.from), isTyping(.to)]) { _, typing in
                if typing.contains(true) { withAnimation { scroll.scrollTo(Self.airportsRow, anchor: .top) } }
            }
            dateInput
            LabeledInput(
                label: String(localized: "Airline code (optional), e.g. 6E"),
                error: store.state.formError == .badAirline ? String(localized: "An airline code has two letters or digits, such as 6E.") : nil
            ) {
                TextField(String(localized: "Airline code (optional), e.g. 6E"), text: Binding(
                    get: { store.state.airlineInput },
                    set: { store.model.setAirline($0) }
                ), prompt: Text(verbatim: "6E"))
                .focused($airlineFocused)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .disabled(store.state.isTracking)
            }
        }
        .listRowBackground(FlyColor.paperRaised)
        .sheet(isPresented: $pickingDate) { datePickerSheet }
        Section {
            SearchActionButton(
                title: String(localized: "Search departures"),
                busy: store.state.isSearching,
                disabled: store.state.isSearching || store.state.isTracking
            ) {
                focus = nil
                airlineFocused = false
                Task { await store.model.search(in: airports) }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
        results
    }

    // MARK: airports

    private func label(_ end: RouteEnd) -> String {
        end == .from ? String(localized: "route.from", defaultValue: "From") : String(localized: "route.to", defaultValue: "To")
    }

    private func code(_ end: RouteEnd) -> String? { end == .from ? store.state.from : store.state.to }

    private func query(_ end: RouteEnd) -> String { end == .from ? store.state.fromText : store.state.toText }

    private func isTyping(_ end: RouteEnd) -> Bool {
        code(end) == nil && !query(end).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func setAirport(_ end: RouteEnd, _ iata: String?) {
        if end == .from { store.model.setFrom(iata) } else { store.model.setTo(iata) }
    }

    private func pick(_ end: RouteEnd, _ airport: CatalogAirport) {
        setAirport(end, airport.iata)
        focus = nil
    }

    private func suggestions(_ end: RouteEnd) -> [CatalogAirport] {
        isTyping(end) ? airports.search(query(end), limit: Self.suggestionLimit) : []
    }

    /// A box you type a code, city or airport into; once picked it reads "Delhi · DEL" with a clear button. The
    /// matching airports list right under it while typing.
    private func airportBox(_ end: RouteEnd) -> some View {
        let name = label(end)
        let error = airportError(end)
        let matches = suggestions(end)
        return VStack(alignment: .leading, spacing: 4) {
            LabeledInput(label: name, error: error) {
                if let code = code(end) {
                    HStack(spacing: 8) {
                        Text(verbatim: airports[code].map { "\($0.city) · \(code)" } ?? code)
                            .font(FlyFont.sans(17, weight: .medium, relativeTo: .body))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel(name)
                            .accessibilityValue(airports[code].map { "\($0.city), \($0.name), \(code)" } ?? code)
                        Button(
                            end == .from ? String(localized: "Clear departure airport") : String(localized: "Clear destination"),
                            systemImage: "xmark.circle.fill"
                        ) {
                            setAirport(end, nil)
                            focus = end
                        }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(FlyColor.muted)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        // The 44 pt target reaches past the box instead of making it taller.
                        .padding(.vertical, -11)
                        .padding(.trailing, -8)
                        .disabled(store.state.isTracking)
                    }
                } else {
                    TextField(name, text: Binding(
                        get: { query(end) },
                        set: { if end == .from { store.model.setFromText($0) } else { store.model.setToText($0) } }
                    ), prompt: Text(end == .from
                        ? String(localized: "City, airport or code") : String(localized: "Any airport")))
                        .focused($focus, equals: end)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        // Return picks the best match.
                        .onSubmit { if let first = suggestions(end).first { pick(end, first) } }
                        .disabled(store.state.isTracking)
                }
            }
            // The box's error already says that nothing matches.
            if isTyping(end), error == nil || !matches.isEmpty {
                suggestionList(end, matches)
            }
        }
    }

    private func suggestionList(_ end: RouteEnd, _ matches: [CatalogAirport]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if matches.isEmpty { Text(noMatchText).padding(12) }
            ForEach(Array(matches.enumerated()), id: \.element.id) { index, airport in
                if index > 0 { Hairline() }
                Button { pick(end, airport) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: airport.city)
                                .font(FlyFont.sans(16, weight: .medium, relativeTo: .body))
                                .foregroundStyle(FlyColor.ink)
                            Text(verbatim: airport.name)
                                .font(FlyFont.sans(13, relativeTo: .footnote))
                                .foregroundStyle(FlyColor.muted)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(verbatim: airport.iata)
                            .numeralFont(16)
                            .foregroundStyle(FlyColor.ink)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(verbatim: "\(airport.city), \(airport.name), \(airport.iata)"))
            }
        }
        .font(FlyFont.sans(14, relativeTo: .subheadline))
        .foregroundStyle(FlyColor.muted)
        .background(FlyColor.paper, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(FlyColor.outlineVariant, lineWidth: 1))
    }

    private var noMatchText: String {
        airports.isEmpty
            ? String(localized: "The airport list could not be loaded.")
            : String(localized: "No airport matches. Try the city name or the three-letter code.")
    }

    private func airportError(_ end: RouteEnd) -> String? {
        switch store.state.formError {
        case .missingFrom: end == .from ? String(localized: "Choose the airport you fly from.") : nil
        case .sameAirports: end == .from ? String(localized: "From and to must be different airports.") : nil
        case .fromNotFound: end == .from ? noMatchText : nil
        case .toNotFound: end == .to ? noMatchText : nil
        case .badAirline, nil: nil
        }
    }

    // MARK: date

    /// Today / Tomorrow / Other date, as the Flight number tab and Android. Days outside the search window are left out.
    private var dateInput: some View {
        let state = store.state
        let shortcuts = [
            DateShortcut(title: String(localized: "Today"), day: state.today),
            DateShortcut(title: String(localized: "Tomorrow"), day: state.today.adding(days: 1)),
        ].filter { state.isSelectable($0.day) }
        return VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Date"))
                .font(FlyFont.sans(13, weight: .medium, relativeTo: .footnote))
                .foregroundStyle(FlyColor.muted)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { dateChips(shortcuts) }
                VStack(alignment: .leading, spacing: 8) { dateChips(shortcuts) }
            }
        }
        .padding(.vertical, 4)
        // Or the divider starts at the "Other date" text.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    @ViewBuilder
    private func dateChips(_ shortcuts: [DateShortcut]) -> some View {
        let state = store.state
        let isOther = !shortcuts.contains { $0.day == state.date }
        ForEach(shortcuts, id: \.day) { shortcut in
            DayChip(title: shortcut.title, selected: state.date == shortcut.day, disabled: state.isTracking) {
                store.model.setDate(shortcut.day)
            }
        }
        // "Other date" opens the calendar; once picked it shows that day.
        DayChip(
            title: isOther ? FlightTimeFormat.weekdayDayMonth(state.date) : String(localized: "Other date"),
            selected: isOther, disabled: state.isTracking, systemImage: "calendar"
        ) { pickingDate = true }
    }

    private var datePickerSheet: some View {
        NavigationStack {
            VStack {
                // Dates are calendar days: shown and read in UTC so the day never shifts with the phone's zone.
                DatePicker(String(localized: "Date"), selection: Binding(
                    get: { store.state.date.startOfDayUTC() },
                    set: { store.model.setDate(FlightTimeFormat.localDate($0, tz: "UTC")) }
                ), in: store.state.firstSelectableDate.startOfDayUTC()...store.state.lastSelectableDate.startOfDayUTC(), displayedComponents: .date)
                .datePickerStyle(.graphical)
                .environment(\.timeZone, TimeZone(identifier: "UTC")!)
                .padding(.horizontal)
                Spacer(minLength: 0)
            }
            .navigationTitle(String(localized: "Date"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { pickingDate = false }
                }
            }
        }
    }

    // MARK: results

    @ViewBuilder
    private var results: some View {
        switch store.state.search {
        case .idle: EmptyView()
        case .searching:
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(String(localized: "Searching…")).font(FlyFont.sans(15, relativeTo: .body))
                }
                .padding(.vertical, 6)
            }
            .listRowBackground(FlyColor.paperRaised)
        case .results(_, let legs):
            Section {
                ForEach(Array(legs.enumerated()), id: \.element.id) { index, leg in
                    RouteResultCard(
                        leg: leg,
                        tracked: store.state.trackedFlightIds.contains(leg.id),
                        busy: store.state.trackingFlightId == leg.id,
                        disabled: store.state.isTracking,
                        notice: store.state.trackNotice?.flightId == leg.id ? store.state.trackNotice?.problem : nil,
                        track: { Task { await store.model.track(flightId: leg.id) } },
                        openPaywall: openPaywall
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                    .listRowSeparator(.hidden)
                    .riseIn(delay: Double(min(index, 4)) * 0.06)
                }
            } header: {
                Text(String(localized: "\(legs.count) departures"))
                    .font(FlyFont.sans(13, weight: .medium, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
                    .textCase(nil)
            }
        case .notFound: notice(String(localized: "No departures found for that day."), systemImage: "magnifyingglass")
        case .rateLimited:
            notice(String(localized: "You've used today's fresh searches. Your limit resets at midnight India time. Cached searches are still free."), systemImage: "hourglass", color: FlyColor.delayed)
        case .providerBudget:
            // Launch core A.9: lookups are paused on the server. The Search departures button above tries again.
            Section {
                InlineNotice(
                    title: String(localized: "Flight lookups are paused"),
                    message: String(localized: "We can't look up flights right now. Please try again in a little while."),
                    systemImage: "pause.circle", color: FlyColor.muted
                )
            }
            .listRowBackground(FlyColor.paperRaised)
        case .providerError: notice(String(localized: "The flight service did not answer. Try again in a moment."))
        case .offline: notice(FlyStateText.offline, systemImage: "wifi.slash", color: FlyColor.muted)
        case .notConfigured: notice(String(localized: "Backend not configured."), systemImage: "bolt.horizontal.circle", color: FlyColor.delayed)
        case .rejected: notice(String(localized: "The server rejected that search."))
        }
    }

    private func notice(_ title: String, systemImage: String = "exclamationmark.circle", color: Color = FlyColor.cancelled) -> some View {
        Section {
            InlineNotice(title: title, systemImage: systemImage, color: color)
        }
        .listRowBackground(FlyColor.paperRaised)
    }
}

/// One departure: the time large on the left, flight and airline with the route under it, and a Track pill.
private struct RouteResultCard: View {
    let leg: Flight
    let tracked: Bool
    let busy: Bool
    let disabled: Bool
    let notice: TrackProblem?
    let track: () -> Void
    var openPaywall: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Side by side, or stacked at accessibility sizes, where the time and the button would squeeze out the flight.
    private func row(spacing: CGFloat) -> AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
            : AnyLayout(HStackLayout(alignment: .center, spacing: spacing))
    }

    var body: some View {
        let card = row(spacing: 12)
        let facts = row(spacing: typeSize.isAccessibilitySize ? 4 : 14)
        VStack(alignment: .leading, spacing: 10) {
            card {
                facts {
                    Group {
                        if let dep = leg.bestDeparture {
                            Text(verbatim: FlightTimeFormat.time(dep, tz: leg.depTz)).numeralFont(26)
                        } else {
                            Text(verbatim: "—").numeralFont(26).foregroundStyle(FlyColor.muted)
                        }
                    }
                    .frame(minWidth: 72, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: ([leg.designator, leg.airlineName] as [String?]).compactMap { $0 }.joined(separator: " · "))
                            .font(FlyFont.sans(16, weight: .medium, relativeTo: .headline))
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        Text(verbatim: "\(leg.depIata) → \(leg.arrIata)")
                            .font(FlyFont.sans(14, relativeTo: .subheadline).monospacedDigit())
                            .foregroundStyle(FlyColor.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
                trackButton
                    .accessibilityLabel(trackLabel)
            }
            if let notice {
                // Pro tiers: the free plan's limit is not an error (accent colour, "See Pro plans").
                let upsell = notice.offersPro ? openPaywall : nil
                Label(routeTrackText(notice, upsellsHidden: openPaywall == nil), systemImage: upsell == nil ? "exclamationmark.circle" : "star.circle")
                    .font(FlyFont.sans(14, relativeTo: .footnote))
                    .foregroundStyle(upsell == nil ? FlyColor.cancelled : FlyColor.accent)
                if let upsell {
                    Button(String(localized: "See Pro plans"), action: upsell)
                        .buttonStyle(.borderless)
                        .hitTarget()
                }
            }
        }
        .padding(14)
        .background(FlyColor.paperRaised, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(FlyColor.outlineVariant, lineWidth: 1))
    }

    /// Names the flight, so the buttons of a list of departures can be told apart by VoiceOver.
    private var trackLabel: String {
        let from = leg.depAirport?.displayCity ?? leg.depIata
        let to = leg.arrAirport?.displayCity ?? leg.arrIata
        if tracked { return String(localized: "Open \(leg.designator) from \(from) to \(to)") }
        if busy { return String(localized: "Adding…") }
        return String(localized: "Track \(leg.designator) from \(from) to \(to)")
    }

    /// "Track" filled, "Open" outlined once tracked, "Adding…" while it saves.
    @ViewBuilder private var trackButton: some View {
        let title = tracked ? String(localized: "Open") : (busy ? String(localized: "Adding…") : String(localized: "Track"))
        let text = Text(title)
            .font(FlyFont.sans(15, weight: .semibold, relativeTo: .subheadline))
            .padding(.horizontal, 4)
        if tracked {
            Button(action: track) { text }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .foregroundStyle(FlyColor.ink)
                .disabled(disabled)
                .hitTarget()
        } else {
            Button(action: track) { text }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .foregroundStyle(FlyColor.paper)
                .disabled(disabled)
                .hitTarget()
        }
    }
}

private func routeTrackText(_ problem: TrackProblem, upsellsHidden: Bool) -> String {
    switch problem {
    case .limitReached(_, let proLimit) where proLimit != nil: trackingLimitUpsellText(upsellsHidden: upsellsHidden)
    case .limitReached: String(localized: "You're tracking the most flights allowed. Stop tracking one you no longer need, then try again.")
    case .offline: FlyStateText.offline
    case .flightGone: String(localized: "That flight is no longer available. Search again.")
    case .notConfigured: String(localized: "Backend not configured.")
    case .invalidDetails, .detailsNotSaved, .failed: FlyStateText.error
    }
}
