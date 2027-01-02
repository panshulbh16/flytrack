import FlyTrackCore
import SwiftUI
import PDFKit
import PassKit
import UIKit
import UniformTypeIdentifiers
import UserNotifications

struct FlightsScreen: View {
    @ObservedObject var shell: AppShell
    @State private var store: FlightsStore?
    @SceneStorage("flightnudge.past.expanded") private var pastExpanded = false
    @State private var gmail: GmailImportStore?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.flightZoomNamespace) private var zoomNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var screenWidth: CGFloat = 0
    /// "Not now" on the save card (seconds since 1970; 0 = never). On this phone only.
    /// docs/UI_FRIENDLY_PASS.md 7: the first-run tour, over this screen (the navigation stack is unchanged).
    @State private var showsTour = false
    @State private var historyOffer: HistoryShortcut?
    @State private var suggestionsLoaded = false
    @State private var presentation = TourPresentation()
    /// Set when the tour is shown this session. The cover hides this screen, so its `.task` runs again when the tour
    /// closes, before the "seen" flag is saved: this keeps it from showing a second time.
    @State private var tourShownThisSession = false

    var body: some View {
        PaperScreen {
            if let store {
                flights(store)
            } else {
                FlightListSkeleton().padding(.horizontal, horizontalGutter)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let refreshSummary, !refetching {
                HStack(spacing: 8) {
                    if refreshNeedsSource {
                        Button {
                            let gmail = AppConfig.isGmailImportEnabled && !shell.calendarImport.googleNeedsReconnect
                            shell.path.append(gmail ? Route.gmailImport : Route.calendarImport)
                        } label: {
                            Text(refreshSummary)
                                .font(FlyFont.text(.footnote))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(String(localized: "Opens booking import"))
                    } else {
                        Text(refreshSummary)
                            .font(FlyFont.text(.footnote))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button {
                        self.refreshSummary = nil
                    } label: {
                        Label("Dismiss refresh result", systemImage: "xmark")
                            .labelStyle(.iconOnly)
                            .hitTarget()
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, horizontalGutter)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // docs/AIR_TIME_SPEC.md 1.2: the profile button at the top right of each tab root. Friends and Air Time are
            // tabs now, Add flight is the round Search button, Settings and Planes near me are in the profile menu.
            ToolbarItem(placement: .topBarLeading) { refetchButton }
            ToolbarItem(placement: .topBarTrailing) {
                ProfileMenuButton(shell: shell)
            }
        }
        // Reconnected or disconnected since: the line must not ask for it any more.
        .onChange(of: shell.calendarImport.googleNeedsReconnect) { _, needs in
            if !needs && refreshNeedsSource { refreshSummary = nil }
        }
        // The line asked to connect a calendar, and one is connected now.
        .onChange(of: shell.calendarImport.hasSource) { _, has in
            if has && refreshNeedsSource { refreshSummary = nil }
        }
        .task {
            if store == nil {
                let model = FlightsModel(flights: shell.flights, clock: shell.clock)
                store = FlightsStore(model: model)
            }
            await store?.reload(session: shell.session)
            // At most once per ten minutes per app session; failures are ignored (launch core A.9).
            // Unstructured, so it never holds up the list.
            if shell.session != .notConfigured {
                let status = shell.providerStatus
                Task { await status.checkIfDue() }
            }
            if AppConfig.isGmailImportEnabled {
                if gmail == nil { gmail = GmailImportStore(model: shell.gmailModel()) }
                await gmail?.refresh()
            }
            await shell.calendarImport.refreshBanner()
            if !Task.isCancelled { suggestionsLoaded = true }
            // This screen was covered (a link or a share pushed a screen) while it loaded: decide on its next appearance,
            // so the tour never opens over another screen.
            if Task.isCancelled { return }
            var tour = await decideTour()
            // The progress line and its offline estimate move with the clock: re-render from the cache each minute.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { break }
                await store?.reload(session: shell.session)
                // The cache wasn't loaded yet: decide again now that it may be.
                if tour == .wait {
                    tour = await decideTour()
                }
            }
        }
        .onChange(of: store?.state, initial: true) { _, _ in
            historyOffer = currentHistoryOffer()
        }
        .onChange(of: shell.historyRevision) { _, _ in
            historyOffer = nil
            Task { await store?.reload(session: shell.session); historyOffer = currentHistoryOffer() }
        }
        .onChange(of: tourOwner) { _, _ in
            if showsTour { showsTour = false }
        }
        .onChange(of: atFlightsRoot) { _, active in
            if !active && showsTour { showsTour = false }
        }
        .onChange(of: shell.needsProfileName) { _, required in
            if !required && !tourShownThisSession {
                Task { _ = await decideTour() }
            }
        }
        .fullScreenCover(isPresented: $showsTour, onDismiss: tourClosed) {
            FirstRunTourView { exit in
                guard showsTour, presentation.finish(exit) else { return }
                showsTour = false
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { screenWidth = $0 }
        // Background and app-open checks, Not now and the sign-out wipe change suggestions behind this screen.
        .onChange(of: shell.calendarImport.pickup.importedCount) { Task { await store?.reload(session: shell.session) } }
        .onChange(of: shell.gmailRevision) { Task { await gmail?.refresh() } }
        // The save flow switched accounts or brought flights over: show the account's flights.
        .onChange(of: shell.saveAccount.revision) { Task { await store?.reload(session: shell.session) } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await gmail?.refresh() } }
        }
    }

    @ViewBuilder
    private func flights(_ store: FlightsStore) -> some View {
        if store.state.isEmpty {
            ScrollView {
                VStack(spacing: 0) {
                    if showsDeveloperBanner {
                        banner(String(localized: "This build has no server address. Add SUPABASE_URL and SUPABASE_ANON_KEY to ios/Config/Secrets.xcconfig."))
                    }
                    // Launch core A.9: live updates are slower or paused on the server. Nothing while all is well.
                    if shell.providerStatus.state != .ok {
                        ProviderStatusNotice(state: shell.providerStatus.state)
                            .padding(.horizontal, 24)
                            .padding(.top, 16)
                    }
                    if hasBookingSuggestions {
                        bookingSuggestions(store)
                            .padding(.horizontal, horizontalGutter)
                            .padding(.top, 16)
                    } else {
                        empty
                    }
                }
            }
            .pullToRefresh { await refreshFlights(store) }
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            if showsDeveloperBanner {
                                banner(String(localized: "This build has no server address. Add SUPABASE_URL and SUPABASE_ANON_KEY to ios/Config/Secrets.xcconfig."))
                            }
                            // Launch core A.9: live updates are slower or paused on the server. Nothing while all is well.
                            if shell.providerStatus.state != .ok {
                                ProviderStatusNotice(state: shell.providerStatus.state)
                            }
                            if showsSkeleton(store.state) {
                                // First load: placeholder cards with a light sweep instead of a spinner.
                                FlightListSkeleton()
                                    .transition(.opacity)
                            }
                            // Same sections as Android: the hero is never past, so it leads Today or Upcoming flights.
                            let next = store.state.next
                            flightSection(String(localized: "Today"),
                                          next: next.flatMap { $0.card.isToday ? $0 : nil },
                                          cards: store.state.upcoming.filter(\.isToday))
                            flightSection(String(localized: "Upcoming flights"),
                                          next: next.flatMap { $0.card.isToday ? nil : $0 },
                                          cards: store.state.upcoming.filter { !$0.isToday })
                            if hasBookingSuggestions { bookingSuggestions(store) }
                        }
                        if let offer = historyOffer, canOffer(offer) {
                            Button {
                                guard canOffer(offer), currentHistoryOffer() == offer else { return }
                                shell.openHistorySearch(offer)
                            } label: {
                                Label(String(localized: "Add your next flight"), systemImage: "plus")
                                    .font(FlyFont.text(.body, weight: .semibold))
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(FlyColor.primary)
                            .foregroundStyle(FlyColor.paper)
                        }
                        // Past flights follows the preceding content without stretching an empty gap.
                        flightSection(String(localized: "Past flights"), expanded: $pastExpanded,
                                      next: nil, cards: store.state.past, isPast: true) {
                            // At the end of a long list the rows open below the screen: bring them into view.
                            Task { @MainActor in
                                // Once the open rows are laid out; sooner, the scroll stops at the old end.
                                try? await Task.sleep(for: .milliseconds(60))
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                    proxy.scrollTo(Self.pastHeaderID, anchor: .top)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, horizontalGutter)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                    // A new hero moves into place when the old one leaves (a cross-fade with Reduce Motion).
                    .animation(reduceMotion ? .easeInOut(duration: 0.2) : FlyMotion.emphasized, value: store.state.next?.card.flightId)
                    // The skeleton cross-fades into the real cards once (instant with Reduce Motion).
                    .motionAnimation(FlyMotion.standard, value: showsSkeleton(store.state))
                    .motionAnimation(FlyMotion.standard, value: shell.calendarImport.bannerEntries)
                }
                .pullToRefresh { await refreshFlights(store) }
            }
        }
    }

    private func currentHistoryOffer() -> HistoryShortcut? {
        guard let store else { return nil }
        return LocalCache.historyShortcut(in: shell.stack.context, proof: shell.flights.reconciliation.proof, session: shell.session,
                                          owner: shell.pickupOwner, state: store.state, now: shell.clock.now())
    }

    private func canOffer(_ offer: HistoryShortcut) -> Bool {
        guard scenePhase == .active, shell.historyOnline, shell.flights.reconciliation.proof == offer.proof,
              suggestionsLoaded, !refetching, !showsTour, shell.searchPath.isEmpty, shell.pickupOwner == offer.owner,
              let state = store?.state, !state.isLoading, !state.isRefreshing,
              state.next == nil, state.upcoming.isEmpty else { return false }
        return offer.available(owner: tourOwner, suggestions: hasBookingSuggestions, atRoot: atFlightsRoot,
                               hasDraft: shell.searchHasDraft)
    }

    private var hasBookingSuggestions: Bool {
        !(gmail?.state.suggestions.isEmpty ?? true) || !shell.calendarImport.bannerEntries.isEmpty
    }

    /// Found bookings show openly (the owner's call): each card has its own Track and Dismiss.
    private func bookingSuggestions(_ store: FlightsStore) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let gmail, !gmail.state.suggestions.isEmpty {
                FoundInGmailCard(shell: shell, store: gmail) { await store.reload(session: shell.session) }
                if !shell.calendarImport.bannerEntries.isEmpty { Divider() }
            }
            if !shell.calendarImport.bannerEntries.isEmpty { calendarBanner(store) }
        }
        .flyCard(padding: 12)
    }

    /// Only Past flights collapses (`expanded`); Today and Upcoming flights are plain titles, always open.
    @ViewBuilder
    private func flightSection(_ title: String, expanded: Binding<Bool>? = nil, next: NextFlight?,
                               cards: [FlightCard], isPast: Bool = false, onOpen: @escaping () -> Void = {}) -> some View {
        if next != nil || !cards.isEmpty {
            if let expanded {
                sectionToggle(title, expanded: expanded, onOpen: onOpen)
                    .id(Self.pastHeaderID)
            } else {
                Text(title)
                    .font(FlyFont.text(.title2, weight: .semibold))
                    .frame(minHeight: 44)
                    .accessibilityAddTraits(.isHeader)
            }
            if expanded?.wrappedValue ?? true {
                if let next {
                    let source = "card:\(next.card.flightId)"
                    NextFlightCard(next: next) { open(next.card.flightId, from: source) }
                        .flightZoomSource(id: source, cornerRadius: 20)
                        .heroScrollEffect()
                        .id(next.card.flightId)
                    if next.card.isToday { passButton(next.card) }
                }
                if !cards.isEmpty { rowGroup(cards, isPast: isPast) }
            }
        }
    }

    private static let pastHeaderID = "past-header"

    private func sectionToggle(_ title: String, expanded: Binding<Bool>, onOpen: @escaping () -> Void) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                expanded.wrappedValue.toggle()
            }
            if expanded.wrappedValue { onOpen() }
        } label: {
            HStack {
                Text(title).font(FlyFont.text(.title2, weight: .semibold))
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .semibold))
                    .rotationEffect(.degrees(expanded.wrappedValue ? 0 : -90))
                    .foregroundStyle(FlyColor.accent)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(expanded.wrappedValue ? String(localized: "Expanded") : String(localized: "Collapsed"))
    }

    private func refreshFlights(_ store: FlightsStore) async {
        guard !refetching else { return }
        refetching = true
        defer { refetching = false }
        refreshNeedsSource = false
        // The old message goes first, so a message after the refresh means this one failed.
        store.model.clearMessage()
        await store.refresh(session: shell.session)
        let flightsFailed = store.state.message == .offline || store.state.message == .refreshFailed
        await shell.providerStatus.checkIfDue()
        shell.calendarImport.reload()
        // Right after launch the first .task may not have loaded Gmail yet: a connected account must not read as missing.
        if AppConfig.isGmailImportEnabled {
            if gmail == nil { gmail = GmailImportStore(model: shell.gmailModel()) }
            await gmail?.refresh()
        }
        // Nothing to scan: say so on the result line; tapping it opens the import screen (no jump on its own).
        if gmail?.state.email == nil && !shell.calendarImport.hasSource {
            refreshSummary = flightsFailed
                ? String(localized: "Couldn't update flights. Connect Gmail or your calendar to find new bookings.")
                : String(localized: "Flights updated. Connect Gmail or your calendar to find new bookings.")
            refreshNeedsSource = true
            return
        }
        // The line never says the flights were updated when they were not.
        var results: [String] = flightsFailed ? [String(localized: "Couldn't update flights")] : []
        if let gmail, gmail.state.email != nil {
            if gmail.state.scan != .needsReconnect { await gmail.scan() }
            switch gmail.state.scan {
            case .needsReconnect: results.append(String(localized: "Reconnect Gmail"))
            case .offline: results.append(String(localized: "Gmail unavailable"))
            case .moreToRead: results.append(String(localized: "Gmail has more to scan"))
            case .results: results.append(String(localized: "Gmail: \(gmail.state.suggestions.count) to review"))
            case .noSuggestions: results.append(String(localized: "Gmail: no new flights"))
            default: results.append(String(localized: "Gmail scan pending"))
            }
        }
        if shell.calendarImport.hasSource {
            let outcome = await shell.calendarImport.appOpened(manual: true)
            for part in calendarRefetchParts(outcome, shell.calendarImport.bannerEntries.count) {
                switch part {
                case .toReview(let count): results.append(String(localized: "Calendar: \(count) to review"))
                case .nothingNew: results.append(String(localized: "Calendar: no new flights"))
                case .unavailable: results.append(String(localized: "Calendar unavailable"))
                case .pending: results.append(String(localized: "Calendar scan pending"))
                case .googleUnavailable: results.append(String(localized: "Google Calendar unavailable"))
                case .googleNeedsReconnect:
                    results.append(String(localized: "Reconnect Google Calendar"))
                    // Tapping the line opens "From your calendar", which has the button.
                    refreshNeedsSource = true
                }
            }
        }
        refreshSummary = results.joined(separator: " · ")
    }

    @State private var refreshSummary: String?
    /// The last re-fetch found neither Gmail nor calendar connected: the result line opens the import screen.
    @State private var refreshNeedsSource = false
    @State private var refetching = false

    private var refetchButton: some View {
        Button {
            if let store { Task { await refreshFlights(store) } }
        } label: {
            HStack(spacing: 8) {
                if refetching { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                Text(refetching ? String(localized: "Checking…") : String(localized: "Re-fetch"))
            }
            .font(FlyFont.text(.subheadline, weight: .semibold))
            .frame(minHeight: 44)
        }
        .accessibilityLabel(refetching ? String(localized: "Re-fetching flights…") : String(localized: "Re-fetch flights"))
        .disabled(refetching || store == nil)
    }

    /// Calendar import v2 section 6.4: Track one, Review many, or Dismiss.
    private func calendarBanner(_ store: FlightsStore) -> some View {
        CalendarPickupBanner(
            center: shell.calendarImport,
            openAdd: { prefill in shell.path.append(Route.add(prefill)) },
            review: { shell.path.append(Route.calendarImport) },
            tracked: { Task { await store.reload(session: shell.session) } },
            openPaywall: shell.hidesUpsells ? nil : { shell.path.append(Route.paywall) }
        )
    }

    /// Compact rows in one card, hairlines between them (inset past the plane badge). Each row zooms into its detail.
    private func rowGroup(_ cards: [FlightCard], isPast: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(cards.enumerated()), id: \.element.flightId) { index, card in
                let source = "card:\(card.flightId)"
                FlightRowView(card: card, isPast: isPast) { open(card.flightId, from: source) }
                    .flightZoomSource(id: source)
                if !isPast && card.isToday { passButton(card) }
                if index < cards.count - 1 {
                    Hairline().padding(.leading, 72)
                }
            }
        }
        .flyCard(padding: 0)
        .cardScrollEffect()
    }

    private func passButton(_ card: FlightCard) -> some View {
        OfflinePassButton(session: shell.session, flightId: card.flightId, allowManage: false)
    }

    /// 16 pt, or 20 pt on wide phones (400 pt and up).
    private var horizontalGutter: CGFloat { screenWidth >= 400 ? 20 : 16 }

    /// "No server address" is a developer note: DEBUG builds only.
    private var showsDeveloperBanner: Bool {
        #if DEBUG
        return shell.session == .notConfigured
        #else
        return false
        #endif
    }

    /// Opens the detail zooming out of the tapped card; a plain push with Reduce Motion.
    private func open(_ flightId: String, from source: String) {
        shell.openFlight(flightId, zoomFrom: zoomNamespace != nil && !reduceMotion ? source : nil)
    }

    private func showsSkeleton(_ state: FlightsState) -> Bool {
        state.isLoading && state.next == nil && state.upcoming.isEmpty && state.past.isEmpty
    }

    /// The empty state (docs/UI_LIVELY_SPEC.md 5.6): a still route arc, the headline, one primary button and
    /// two equal secondary ones.
    private var empty: some View {
        VStack(spacing: 16) {
            RouteArc(progress: 0.55, depCode: "", arrCode: "", height: 120, showsCodes: false)
                .frame(maxWidth: 260)
                .padding(.bottom, 8)
            Text(String(localized: "No tracked flights yet"))
                .font(FlyFont.text(.title3, weight: .semibold))
            Text(String(localized: "Re-fetch your bookings above or use Search to add a flight."))
                .font(FlyFont.text(.subheadline))
                .foregroundStyle(FlyColor.muted)
                .multilineTextAlignment(.center)
        }
        .padding(24)
    }

    /// docs/UI_FRIENDLY_PASS.md 7.3: once per install, only with no tracked flights and not on a launch from a link.
    private func decideTour() async -> TourDecision {
        if tourShownThisSession { return .none }
        guard let owner = tourOwner, !shell.needsProfileName else { return .wait }
        let seen = await shell.settings.firstRunTourSeen()
        var count: Int?
        if store?.state.isLoading == false { count = await shell.flights.trackedFlights().count }
        let decision = tourDecision(seen: seen, trackedFlightCount: count, openedFromLink: shell.openedFromLink)
        switch decision {
        case .show:
            guard !Task.isCancelled, !tourShownThisSession, owner == tourOwner, atFlightsRoot else { return .wait }
            presentation.begin(owner: owner)
            tourShownThisSession = true
            showsTour = true
        case .markSeenSilently: await shell.settings.setFirstRunTourSeen(true)
        case .wait, .none: break
        }
        return decision
    }

    private var tourOwner: String? {
        guard case let .signedIn(id, false, _) = shell.session else { return nil }
        return id
    }

    private var atFlightsRoot: Bool {
        shell.tab == .flights && shell.flightsPath.isEmpty && !shell.openedFromLink &&
            shell.sharedFlightLink == nil && !shell.needsProfileName
    }

    private func tourClosed() {
        guard let exit = presentation.consume(currentOwner: tourOwner, atFlightsRoot: atFlightsRoot) else {
            tourShownThisSession = false
            return
        }
        let user = shell.stack.client?.auth.currentSession?.user
        let newAccount = user.map { !$0.isAnonymous && $0.createdAt >= shell.startedAt && $0.createdAt <= Date() } ?? false
        let token = shell.flights.firstAlerts.begin(exit: exit, owner: shell.pickupOwner,
            newAccount: newAccount && shell.pickupOwner == tourOwner?.lowercased(),
            priorChoice: shell.settings.priorAlertChoice)
        switch exit {
        case .addByNumber:
            if let token { shell.flightsPath.append(Route.firstManual(token)) }
            else { shell.flightsPath.append(Route.add(AddFlightPrefill())) }
        case .findMyFlights:
            shell.calendarImport.setPromoDone()
            shell.flightsPath.append(Route.calendarImport)
        case .dismissed:
            shell.settings.deferFirstAlerts()
        }
        Task { await shell.settings.setFirstRunTourSeen(true) }
    }
}

struct AddFlightScreen: View {
    @ObservedObject var shell: AppShell
    let prefill: AddFlightPrefill
    var historySearch: HistorySearchContext? = nil
    var rootGeneration: Int? = nil
    var firstManual: UUID? = nil

    private var hasSearchDraft: Bool {
        guard let number = store?.state, let routeState = route?.state else { return false }
        return HistoryShortcut.hasDraft(number: number, route: routeState) || tab == .route
    }

    private var currentSearch: Bool {
        guard let historySearch else { return true }
        return shell.tab == .search && historySearch.matches(
            session: shell.session, verifiedOwner: shell.pickupOwner, generation: shell.searchSession
        )
    }
    @State private var store: AddStore?
    // P3 B5: "By route" tab; B6: past flights for Passport.
    @State private var tab: AddFlightTab = .number
    @State private var route: RouteStore?
    @State private var airports: AirportList = .empty
    /// The leg whose Track was tapped, and the leg just tracked (checkmark and success tap before the detail opens).
    @State private var trackTapped: String?
    @State private var justTracked: String?

    var body: some View {
        PaperScreen {
            if let store {
                ScrollViewReader { scroll in
                    Form {
                        Section {
                            Picker(String(localized: "Search by"), selection: $tab) {
                                // By route on the left, Flight number on the right.
                                Text(String(localized: "By route")).tag(AddFlightTab.route)
                                Text(String(localized: "Flight number")).tag(AddFlightTab.number)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }
                        .listRowBackground(FlyColor.paperRaised)
                        if tab == .route, let route {
                            RouteSearchSection(
                                store: route, airports: airports, scroll: scroll,
                                openPaywall: shell.hidesUpsells ? nil : { shell.path.append(Route.paywall) }
                            )
                        } else {
                            numberTab(store)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
        }
        .navigationTitle(String(localized: "Add flight"))
        .toolbar {
            if !prefill.isEmpty == false {
                ToolbarItem(placement: .topBarTrailing) {
                    ImportTicketButton(shell: shell).hitTarget()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "Scan boarding pass"), systemImage: "barcode.viewfinder") { shell.path.append(Route.scanBoardingPass) }
                        .hitTarget()
                }
            }
        }
        .task {
            if store == nil {
                let session = await shell.auth.session()
                let anonymous = if case .signedIn(_, true, _) = session { true } else { false }
                let model = AddFlightModel(
                    prefill: prefill.forNumberTab, flights: shell.flights, clock: shell.clock, homeTimeZone: TimeZone.current.identifier,
                    backendConfigured: shell.session != .notConfigured, googleConfigured: AppConfig.isGoogleConfigured,
                    isAnonymous: anonymous, defaultAlerts: shell.settings,
                    gmailStore: shell.gmailStore, gmailSystem: LiveGmailSystem(auth: shell.gmailAuth),
                    past: shell.p3.search
                )
                let routeModel = RouteSearchModel(
                    prefill: prefill, routes: shell.p3.search, flights: shell.flights, clock: shell.clock,
                    homeTimeZone: TimeZone.current.identifier, backendConfigured: shell.session != .notConfigured,
                    defaultAlerts: shell.settings
                )
                // Pro tiers: the profile picks the free-plan upsell or the "stop tracking one" notice at the tracking limit.
                let profile = await shell.profiles.profile()
                model.noteProfile(profile)
                routeModel.noteProfile(profile)
                let wrapped = AddStore(model: model)
                route = RouteStore(model: routeModel)
                tab = prefill.isRoute ? .route : .number
                store = wrapped
                airports = await shell.p3.airports.load()
                await model.start()
                wrapped.pull()
                await routeModel.start()
            }
        }
        .onChange(of: hasSearchDraft, initial: true) { _, draft in
            guard rootGeneration == shell.searchSession else { return }
            shell.searchHasDraft = draft
        }
        .onChange(of: store?.state.finishedFlightId) { _, id in
            guard currentSearch, let id else { return }
            // A past flight counts in Air Time at once: the numbers kept from earlier are out of date.
            if store?.state.pastMode == true { shell.airTimeStore.invalidate() }
            guard trackTapped == id else {
                shell.openFlight(id)
                return
            }
            // Tracked: a success tap and the bouncing checkmark on the card, then the flight opens.
            justTracked = id
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                guard currentSearch else { return }
                shell.openFlight(id, firstManual: firstManual)
                // Back on this screen the row reads "Open" again instead of keeping the tick under "Track".
                trackTapped = nil
                justTracked = nil
            }
        }
        .sensoryFeedback(.success, trigger: justTracked) { _, new in new != nil }
        .onChange(of: route?.state.finishedFlightId) { _, id in
            if currentSearch, let id { shell.openFlight(id) }
        }
    }

    // MARK: flight-number tab

    @ViewBuilder
    private func numberTab(_ store: AddStore) -> some View {
        Section {
            Text(String(localized: "Which flight do you want to track?"))
                .font(FlyFont.text(.largeTitle, weight: .bold))
                .foregroundStyle(FlyColor.ink)
                .accessibilityAddTraits(.isHeader)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
        }
        Section {
            if let notice = store.state.prefillNotice {
                Text(prefillText(notice)).font(FlyFont.text(.headline, weight: .semibold))
            }
            LabeledInput(
                label: String(localized: "Flight number"),
                helper: String(localized: "Airline code and number, as printed on your ticket: BA 117 or SQ 321."),
                error: store.state.flightError.map(flightErrorText),
                confirmation: store.state.normalisedFlight.map { String(localized: "We'll look for \($0).") }
            ) {
                TextField(String(localized: "Flight number"), text: Binding(
                    get: { store.state.flightInput },
                    set: { store.setFlight($0) }
                ), prompt: Text(verbatim: "BA 117"))
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { Task { await store.search() } }
            }
            dateInput(store)
            LabeledInput(
                label: String(localized: "PNR (optional)"),
                helper: String(localized: "Booking reference, 5 to 8 letters and numbers"),
                error: store.state.pnrInvalid ? String(localized: "A PNR is 5 to 8 letters and numbers.") : nil
            ) {
                TextField(String(localized: "PNR (optional)"), text: Binding(get: { store.state.pnrInput }, set: { store.setPnr($0) }),
                          prompt: Text(verbatim: "QX7RTL"))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
            }
        }
        .listRowBackground(FlyColor.paperRaised)
        // Seat is edited on the flight in My flights. The field shows only when a scanned boarding pass filled it (or it
        // was rejected), so that seat can still be changed or cleared.
        if !store.state.seatInput.isEmpty || store.state.seatInvalid {
            Section {
                LabeledInput(
                    label: String(localized: "Seat (optional)"),
                    helper: String(localized: "Like 12A"),
                    error: store.state.seatInvalid ? String(localized: "A seat is at most \(TrackExtras.maxSeatLength) characters.") : nil
                ) {
                    TextField(String(localized: "Seat (optional)"), text: Binding(get: { store.state.seatInput }, set: { store.setSeat($0) }),
                              prompt: Text(verbatim: "12A"))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                }
            } header: {
                FlyCaption(text: String(localized: "On your ticket"), color: FlyColor.muted)
            }
            .listRowBackground(FlyColor.paperRaised)
        }
        Section {
            SearchActionButton(
                title: String(localized: "Search flight"),
                busy: store.state.isSearching,
                disabled: store.state.normalisedFlight == nil || store.state.isSearching || store.state.isTracking
            ) {
                Task { await store.search() }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            // The past-flight switch, quiet and right under the button: it moves the date range to the past year.
            if store.state.canAddPastFlights {
                Toggle(isOn: Binding(
                    get: { store.state.pastMode },
                    set: { store.model.setPastMode($0); store.pull() }
                )) {
                    Text(String(localized: "Already flew? Add a past flight"))
                        .font(FlyFont.sans(14, relativeTo: .subheadline))
                        .foregroundStyle(FlyColor.muted)
                }
                .disabled(store.state.isTracking)
                .hitTarget()
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 0, trailing: 4))
                .listRowSeparator(.hidden)
            }
        }
        searchResults(store)
        if prefill.isEmpty && !store.state.pastMode {
            Section {
                Text(String(localized: "Have a PDF ticket or a boarding pass? Use Import a ticket or Scan boarding pass at the top."))
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            }
        }
    }

    /// "Departure date": the picker, Yesterday / Today / Tomorrow shortcuts and what the date means.
    private func dateInput(_ store: AddStore) -> some View {
        let today = store.state.today
        let shortcuts = [
            DateShortcut(title: String(localized: "Yesterday"), day: today.adding(days: -1)),
            DateShortcut(title: String(localized: "Today"), day: today),
            DateShortcut(title: String(localized: "Tomorrow"), day: today.adding(days: 1)),
        ].filter { store.state.isSelectable($0.day) }
        return VStack(alignment: .leading, spacing: 8) {
            DatePicker(selection: Binding(
                get: { store.state.date.startOfDayUTC() },
                set: { store.setDate(FlightTimeFormat.localDate($0, tz: "UTC")) }
            ), in: store.state.firstSelectableDate.startOfDayUTC()...store.state.lastSelectableDate.startOfDayUTC(), displayedComponents: .date) {
                Text(String(localized: "Departure date"))
                    .font(FlyFont.sans(13, weight: .medium, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
            }
            // The binding and its bounds represent calendar days at UTC midnight.
            // Keep the picker in the same zone regardless of the phone's location.
            .environment(\.timeZone, TimeZone.gmt)
            if !shortcuts.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { dateShortcuts(shortcuts, store) }
                    VStack(alignment: .leading, spacing: 8) { dateShortcuts(shortcuts, store) }
                }
            }
            if store.state.dateRejected {
                Label(String(localized: "We can't search that date. Pick another day."), systemImage: "exclamationmark.circle")
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.cancelled)
            } else {
                Text(String(localized: "The day the flight takes off, in local time at the departure airport."))
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
            }
        }
        .padding(.vertical, 4)
    }

    private func dateShortcuts(_ shortcuts: [DateShortcut], _ store: AddStore) -> some View {
        ForEach(shortcuts, id: \.day) { shortcut in
            DayChip(title: shortcut.title, selected: store.state.date == shortcut.day, disabled: store.state.isTracking) {
                store.setDate(shortcut.day)
            }
        }
    }

    @ViewBuilder
    private func searchResults(_ store: AddStore) -> some View {
        switch store.state.search {
        case .idle:
            EmptyView()
        case .searching(let query):
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(String(localized: "Looking up \(query.flight)…"))
                        .font(FlyFont.sans(15, relativeTo: .body))
                }
                .padding(.vertical, 6)
            }
            .listRowBackground(FlyColor.paperRaised)
        case .results(let query, let legs):
            Section {
                ForEach(Array(legs.enumerated()), id: \.element.id) { index, leg in
                    let tracked = store.state.trackedFlightIds.contains(leg.id)
                    SearchResultCard(
                        leg: leg,
                        actionTitle: tracked && justTracked != leg.id ? String(localized: "Open")
                            : (store.state.pastMode ? String(localized: "Add to Air Time") : String(localized: "Track")),
                        actionImage: tracked ? "arrow.right" : "plus",
                        busy: store.state.trackingFlightId == leg.id,
                        disabled: store.state.isTracking,
                        problem: store.state.trackNotice?.flightId == leg.id
                            ? trackText(store.state.trackNotice?.problem, upsellsHidden: shell.hidesUpsells) : nil,
                        openPaywall: store.state.trackNotice?.flightId == leg.id && store.state.trackNotice?.problem.offersPro == true
                            && !shell.hidesUpsells ? { shell.path.append(Route.paywall) } : nil,
                        done: justTracked == leg.id
                    ) {
                        trackTapped = tracked ? nil : leg.id
                        Task {
                            guard currentSearch else { return }
                            if tracked { await store.open(leg.id) }
                            else {
                                let token = store.state.pastMode ? nil : firstManual
                                await LiveFlightRepository.$firstManualToken.withValue(token) {
                                    await store.track(leg.id)
                                }
                            }
                        }
                    }
                    // Results spring up 40 pt one after another (instant with Reduce Motion).
                    .riseIn(delay: Double(min(index, 4)) * 0.06)
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    FlyCaption(text: "\(query.flight) · \(FlightTimeFormat.weekdayDayMonth(query.date))")
                    // One plain string per case (docs/UI_FRIENDLY_PASS.md 3.6).
                    Group {
                        if legs.count == 1 {
                            Text(String(localized: "Is this your flight?"))
                        } else {
                            Text(String(localized: "Which one is yours?"))
                        }
                    }
                    .font(FlyFont.text(.title, weight: .bold))
                    .foregroundStyle(FlyColor.ink)
                    .accessibilityAddTraits(.isHeader)
                    if legs.count > 1 {
                        Text(String(localized: "One flight number can have several parts. Track the one you're on."))
                            .font(FlyFont.sans(14, relativeTo: .subheadline))
                            .foregroundStyle(FlyColor.muted)
                    }
                }
                .textCase(nil)
                .padding(.bottom, 4)
            } footer: {
                Text(String(localized: "Times are local to each airport."))
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
            }
            .listRowBackground(FlyColor.paperRaised)
        case .notFound(let query):
            noticeSection(
                String(localized: "No \(query.flight) on \(FlightTimeFormat.weekdayDayMonth(query.date))"),
                String(localized: "Check the flight number and date on your ticket. The date is the day it takes off."),
                systemImage: "magnifyingglass"
            )
        case .rateLimited:
            noticeSection(
                String(localized: "Search limit reached"),
                String(localized: "You've used today's fresh searches. Your limit resets at 18:30 UTC. Cached searches are still free."),
                systemImage: "hourglass", color: FlyColor.delayed
            )
        case .providerBudget:
            // Launch core A.9: lookups are paused on the server. Not the user's limit: no paywall, one Try again.
            Section {
                InlineNotice(
                    title: String(localized: "Flight lookups are paused"),
                    message: String(localized: "We can't look up flights right now. Please try again in a little while."),
                    systemImage: "pause.circle", color: FlyColor.muted
                )
                Button(String(localized: "Try again")) { Task { await store.search() } }
                    .hitTarget()
            }
            .listRowBackground(FlyColor.paperRaised)
        case .providerError:
            noticeSection(
                String(localized: "We can't get flight details right now"),
                String(localized: "Your search is fine. Our flight information service isn't answering. Try again in a minute.")
            )
        case .offline:
            noticeSection(
                String(localized: "You're offline"),
                String(localized: "Connect to the internet, then search again."),
                systemImage: "wifi.slash", color: FlyColor.muted
            )
        case .notConfigured:
            noticeSection(
                String(localized: "Live flight data isn't switched on yet"),
                String(localized: "This build isn't connected to the flight-data service, so searches can't run. Everything else still works."),
                systemImage: "bolt.horizontal.circle", color: FlyColor.delayed
            )
        case .rejected:
            noticeSection(
                String(localized: "The server rejected that search."),
                String(localized: "Check the flight number and date, then try again.")
            )
        }
    }

    private func noticeSection(
        _ title: String, _ message: String, systemImage: String = "exclamationmark.circle", color: Color = FlyColor.cancelled
    ) -> some View {
        Section {
            InlineNotice(title: title, message: message, systemImage: systemImage, color: color)
        }
        .listRowBackground(FlyColor.paperRaised)
    }
}

/// A date chip of Add flight: "Yesterday" / "Today" / "Tomorrow" (Flight number), "Today" / "Tomorrow" (By route).
struct DateShortcut: Hashable {
    let title: String
    let day: LocalDate
}

private func flightErrorText(_ error: FlightInputError) -> String {
    switch error {
    case .required: String(localized: "Enter a flight number such as BA 117.")
    case .notAFlightNumber: String(localized: "That is not a flight number. Use the airline code and the number, like BA 117 or SQ 321.")
    }
}

struct DetailScreen: View {
    @ObservedObject var shell: AppShell
    let flightId: String
    var firstSave: FirstSaveAlerts.Receipt? = nil
    @Environment(\.scenePhase) private var alertPhase
    @State private var alertVisible = false
    @State private var offerAlerts = false
    @State private var managementScreen = UUID()
    @State private var managementVisible = false
    @State private var managementBusy = false
    @State private var managementHealth: NotificationHealth?
    @State private var managementTarget: SavedAlertTarget?
    @State private var arrivalOverrides = ArrivalForm.cached
    @State private var arrivalAirports: AirportList = .empty
    @State private var journey: [Flight] = []
    @State private var journeyExpanded = false
    @State private var store: DetailStore?
    /// P3 intel (timeline tree and insights) and wave 2 extras (prepare, Add to calendar, friends): owned here so the
    /// sections they feed can sit anywhere in the phase's order and still share one load.
    @State private var intel: FlightIntelStore?
    @State private var extras: FlightExtrasStore?
    @State private var live: Bool? // nil = Live Activity not offered for this flight
    @State private var activity: ActivityText?
    /// docs/UI_FRIENDLY_PASS.md 5: Stop tracking asks first.
    @State private var confirmStop = false
    @Environment(\.dismiss) private var dismiss

    private func stable(_ item: FirstSaveAlerts.Receipt) -> Bool {
        guard alertVisible, alertPhase == .active, UIApplication.shared.applicationState == .active,
              shell.tab == .flights, shell.flightsPath.count == 2, !shell.openedFromLink,
              shell.sharedFlightLink == nil, !shell.needsProfileName,
              case let .signedIn(owner, false, _) = shell.session, owner.lowercased() == item.owner,
              shell.pickupOwner == item.owner, shell.flights.firstAlerts.receipt == item,
              flightId == item.flight, let state = store?.state, !state.isClosed, !state.isRefreshing,
              !state.isLoading, !state.isWorking, !state.isSharing, state.message == nil,
              state.detail?.card.flightId == item.flight, state.detail?.trackingState == .tracked,
              state.editor == nil, activity == nil, !confirmStop, !shell.settings.priorAlertChoice,
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                  .flatMap({ $0.windows }).first(where: { $0.isKeyWindow }),
              let root = window.rootViewController, root.presentedViewController == nil,
              let flight = LocalCache.flight(id: flightId, in: shell.stack.context),
              FirstSaveAlerts.upcoming(flight, now: Date()) else { return false }
        let rows = LocalCache.trackingRows(in: shell.stack.context)
        return rows.count == 1 && rows.first?.id == item.tracking &&
            rows.first?.userId.lowercased() == item.owner && rows.first?.flightId == item.flight &&
            rows.first?.isArchived == false
    }

    @ViewBuilder private func firstAlertChoice(_ item: FirstSaveAlerts.Receipt) -> some View {
        let gate = shell.flights.firstAlerts
        let center = UNUserNotificationCenter.current()
        VStack(alignment: .leading, spacing: 8) {
            if offerAlerts && stable(item) {
                Text(String(localized: "Get alerts for delays and gate changes."))
                Button(String(localized: "Enable alerts")) {
                    Task {
                        await gate.enable(item, valid: { stable(item) }, undecided: {
                            guard await shell.flights.confirmedOnlyRow(item) else { return false }
                            return await center.notificationSettings().authorizationStatus == .notDetermined
                        }, persist: {
                            shell.settings.consumeAlertRequest()
                            offerAlerts = false
                        }, request: {
                            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge, .timeSensitive])
                            _ = await center.notificationSettings()
                        })
                        offerAlerts = false
                    }
                }.buttonStyle(.borderedProminent).hitTarget()
                Button(String(localized: "Not now")) {
                    gate.deferOffer(item) { shell.settings.deferFirstAlerts() }
                    offerAlerts = false
                }.hitTarget()
            }
        }
        .onAppear { alertVisible = true }
        .onDisappear { alertVisible = false; offerAlerts = false; gate.invalidate() }
        .task(id: stable(item)) {
            guard stable(item), !offerAlerts else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard stable(item), await shell.flights.confirmedOnlyRow(item) else { return }
            let status = await center.notificationSettings().authorizationStatus
            guard !Task.isCancelled else { return }
            offerAlerts = gate.show(item, stable: stable(item), undecided: status == .notDetermined,
                                    priorChoice: shell.settings.priorAlertChoice)
        }
    }

    var body: some View {
        PaperScreen {
            if let store, let detail = store.state.detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let item = firstSave, detail.trackingState == .tracked, detail.card.flightId == item.flight {
                            firstAlertChoice(item)
                        }
                        // Launch core A.9: times may be out of date while live updates are slower or paused.
                        if shell.providerStatus.state != .ok {
                            ProviderStatusNotice(state: shell.providerStatus.state)
                        }
                        if let message = store.state.message {
                            HStack(alignment: .top) {
                                Text(detailMessage(message, freePlan: !shell.pro.state.isPro, upsellsHidden: shell.hidesUpsells)).font(FlyFont.sans(14, relativeTo: .footnote))
                                Spacer()
                                // Offline or a failed update: one clear way to try again (docs/UI_FRIENDLY_PASS.md 6.2).
                                if message == .offline || message == .refreshFailed {
                                    Button(String(localized: "Try again")) { Task { await store.refresh() } }
                                        .buttonStyle(.borderless)
                                        .font(FlyFont.text(.subheadline, weight: .semibold))
                                        .disabled(store.state.isRefreshing)
                                        .hitTarget()
                                }
                                Button(String(localized: "Dismiss"), systemImage: "xmark") { store.clearMessage() }
                                    .labelStyle(.iconOnly)
                                    .hitTarget()
                            }
                            .flyCard(padding: 12)
                        }
                        header(detail, trial: store.state.proAccess == .trial)
                        if journey.count > 1 { journeyCard }
                        if detail.trackingState == .tracked {
                            OfflinePassButton(session: shell.session, flightId: flightId, allowManage: true)
                        }
                        // docs/UI_LIVELY_SPEC.md 7.1: the order follows the phase; the belt hero leads after landing.
                        let card = detail.card
                        let order = detailSectionOrder(
                            phase: card.phase, arrivalActive: card.arrivalMoment.isActive, isCancelled: card.phase == .cancelled
                        )
                        ForEach(order, id: \.self) { section in
                            self.section(section, detail: detail, store: store)
                        }
                        if detail.trackingState == .tracked {
                            if shell.billing.isAvailable {
                                SingleFlightOffer(shell: shell, store: store).id(flightId)
                            }
                            Button(String(localized: "Stop tracking"), role: .destructive) { confirmStop = true }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            // PaperScreen's ink foreground would otherwise hide the destructive red.
                            .foregroundStyle(FlyColor.cancelled)
                            .frame(maxWidth: .infinity)
                            .hitTarget()
                            .padding(.top, 4)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    // A new phase reorders the sections (instant with Reduce Motion).
                    .motionAnimation(FlyMotion.standard, value: detail.card.phase)
                    .motionAnimation(FlyMotion.standard, value: detail.card.arrivalMoment.isActive)
                }
                // "Pull down to try again" (docs/UI_FRIENDLY_PASS.md 6.2).
                .pullToRefresh { await store.refresh() }
                .confirmationDialog(
                    String(localized: "Stop tracking this flight?"), isPresented: $confirmStop, titleVisibility: .visible
                ) {
                    Button(String(localized: "Stop tracking"), role: .destructive) {
                        Task {
                            await FlightLiveActivities.stop(flightId)
                            await store.untrack()
                        }
                    }
                    Button(String(localized: "Cancel"), role: .cancel) {}
                } message: {
                    Text(String(localized: "You won't get alerts for it any more, and the PNR and seat you saved for it are removed."))
                }
            } else if store?.state.isLoading == false {
                FlyStateView(
                    title: String(localized: "This flight is not on this phone."),
                    message: String(localized: "It may have been removed on another device. Go back to see the flights you track."),
                    systemImage: "airplane",
                    actionTitle: String(localized: "Back to my flights"),
                    action: { dismiss() }
                )
            } else {
                ScrollView {
                    FlightDetailSkeleton()
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }
                .scrollDisabled(true)
            }
        }
        // The skeleton cross-fades into the flight once it has loaded (instant with Reduce Motion).
        .motionAnimation(FlyMotion.standard, value: store?.state.detail == nil)
        .navigationTitle(store?.state.detail?.card.designator ?? String(localized: "Flight"))
        // The header in the page shows the route large; the bar keeps the flight number small for context.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Share in the bar, always in reach: a link family can open in any browser, no app needed.
            if let store, store.state.detail?.trackingState == .tracked {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "Share"), systemImage: "square.and.arrow.up") {
                        Task { await store.share() }
                    }
                    .disabled(store.state.isSharing)
                    .hitTarget()
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { store?.state.editor != nil },
            set: { presented in if !presented { store?.cancelEditing() } }
        )) {
            if let store { BookingEditorSheet(store: store) }
        }
        .sheet(item: $activity) { item in
            ActivitySheet(text: item.text).ignoresSafeArea()
        }
        .onChange(of: store?.state.shareReady) { _, ready in
            guard let ready else { return }
            store?.shareHandled()
            // The system share sheet: WhatsApp, Messages, Mail and Copy are all in it.
            activity = ActivityText(text: composeShareText(ready))
        }
        .onChange(of: shell.pro.state) {
            // After a purchase everything Pro is asked again.
            intel?.proChanged()
            extras?.proChanged()
            Task { await store?.reload() }
        }
        .task {
            if store == nil {
                store = DetailStore(model: FlightDetailScreenModel(
                    flightId: flightId, flights: shell.flights, profiles: shell.profiles, clock: shell.clock,
                    pro: shell.pro.service, sharing: shell.sharing,
                    shareBaseURL: AppConfig.shareBaseURL, airportHealth: shell.airportHealth
                ))
            }
            await store?.load()
            arrivalAirports = await shell.p3.airports.load()
            live = await FlightLiveActivities.offer(flightId, flights: shell.flights)
            // Unstructured: the status check must not hold up the minute loop below, and it is asked at most once per
            // ten minutes per app session (launch core A.9).
            if shell.session != .notConfigured {
                let status = shell.providerStatus
                Task { await status.checkIfDue() }
            }
            // Keeps the trip-pass expiry, the plane on the map and the offline estimate
            // current while the screen is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { break }
                await store?.reload()
            }
        }
        // P3 intel and wave 2 extras follow every re-render of the flight (refresh, push, the minute tick).
        .task(id: ExtrasKey(revision: store?.state.detail?.card.asOf, access: proAccess)) {
            guard store?.state.detail != nil else { return }
            journey = flightJourney(containing: flightId, tracked: await shell.flights.trackedFlights())
            if intel == nil { intel = FlightIntelStore(shell: shell, flightId: flightId) }
            if extras == nil { extras = FlightExtrasStore(shell: shell, flightId: flightId) }
            await intel?.update(access: proAccess)
            await extras?.update(access: proAccess)
        }
        .onChange(of: store?.state.isClosed) { _, closed in if closed == true { dismiss() } }
    }

    private var journeyCard: some View {
        DisclosureGroup(isExpanded: $journeyExpanded) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(journey.enumerated()), id: \.element.id) { index, leg in
                    if index > 0, let arrival = journey[index - 1].bestArrival, let departure = leg.bestDeparture {
                        let minutes = Int(departure.timeIntervalSince(arrival) / 60)
                        Text(minutes < 0 ? "Departure before arrival at \(leg.depIata)" : "\(minutes) min layover at \(leg.depIata)")
                            .font(FlyFont.text(.footnote)).foregroundStyle(FlyColor.muted)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(leg.designator) · \(leg.depIata) → \(leg.arrIata)")
                            .font(FlyFont.text(.headline))
                        if let dep = leg.bestDeparture, let arr = leg.bestArrival {
                            Text("\(journeyTime(dep, zone: leg.depTz)) → \(journeyTime(arr, zone: leg.arrTz))")
                                .font(FlyFont.text(.subheadline))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Trip view").font(FlyFont.text(.headline))
                Text(([journey.first?.depIata].compactMap { $0 } + journey.map(\.arrIata)).joined(separator: " → "))
                    .font(FlyFont.text(.subheadline)).foregroundStyle(FlyColor.muted)
            }
            .frame(minHeight: 44)
        }
        .flyCard(padding: 16)
    }

    private func journeyTime(_ instant: Date, zone: String?) -> String {
        let tz = zone.flatMap(TimeZone.init(identifier:)) ?? .gmt
        var style = Date.FormatStyle().day().month(.abbreviated).hour().minute()
        style.timeZone = tz
        let stamp = instant.formatted(style)
        return zone == nil ? stamp + " UTC" : stamp
    }

    /// Pro on this flight; nil while the detail screen has not worked it out.
    private var proAccess: FlightProAccess? {
        guard let store, !store.state.isLoading else { return nil }
        return store.state.proAccess
    }

    private struct ExtrasKey: Equatable {
        var revision: Date?
        var access: FlightProAccess?
    }

    @ViewBuilder
    private func section(_ section: DetailSection, detail: FlightDetailModel, store: DetailStore) -> some View {
        let crew = shell.p3.crewMode
        switch section {
        case .arrival:
            ArrivalHeroContent(card: detail.card, moment: detail.card.arrivalMoment) {
                shell.path.append(Route.terminalMap(TerminalMapRequest(
                    iata: detail.arrival.code,
                    belt: info(detail.arrival, .baggageBelt),
                    terminal: info(detail.arrival, .arrTerminal),
                    flightID: store.state.proAccess.unlocked ? flightId : nil
                )))
            }
            .heroCard(tint: .landed)
        case .status:
            statusCard(detail)
            if [.upcoming, .checkIn, .boarding, .inAir].contains(detail.card.phase),
               let from = arrivalAirports[detail.departure.code]?.country, !from.isEmpty,
               let to = arrivalAirports[detail.arrival.code]?.country, !to.isEmpty, from != to {
                let form = arrivalOverrides[to] ?? ArrivalForm.directory[to]
                VStack(alignment: .leading, spacing: 8) {
                    Text("Entering \(to)").font(.headline)
                    Text(form?.note ?? "Check which arrival forms apply to your nationality, airport and transit plans.")
                    if let name = form?.name, let url = form?.url, url.scheme == "https" {
                        Link(name, destination: url)
                    }
                    if let url = URL(string: "https://www.iatatravelcentre.com/") {
                        Link("Check requirements with IATA", destination: url)
                    }
                }
                .flyCard()
                .task {
                    if let data = await shell.stack.arrivalOverrides() {
                        arrivalOverrides = ArrivalForm.decodeRows(data)
                    }
                }
            }
        case .timeline:
            FlightIntelView(
                shell: shell, flightId: flightId, part: .timeline, store: intel, proAccess: proAccess,
                revision: detail.card.asOf
            )
        case .map:
            if let map = store.state.map {
                FlightMapCard(model: map).flyCard(padding: 12)
            }
        case .legs:
            VStack(alignment: .leading, spacing: 16) {
                LegCard(title: String(localized: "Departure"), end: detail.departure, isDeparture: true)
                LegCard(title: String(localized: "Arrival"), end: detail.arrival, isDeparture: false)
                Text(String(localized: "Times are local to each airport."))
                    .font(FlyFont.sans(12, relativeTo: .caption))
                    .foregroundStyle(FlyColor.muted)
                    .padding(.top, -8)
            }
        case .airportLinks:
            // P4: terminal maps and ground radar for both airports, planes near the flight.
            P4AirportLinksView(shell: shell, flightId: flightId, revision: detail.card.asOf, flightUnlocked: store.state.proAccess.unlocked)
        case .airportHealth:
            if !store.state.airportHealth.isEmpty {
                AirportHealthCard(
                    rows: store.state.airportHealth,
                    showProUpsell: !store.state.proAccess.unlocked && !shell.hidesUpsells
                ) { shell.path.append(Route.paywall) }
            }
        case .prepare:
            // P2 wave 2: when to leave and the arrival forecast.
            // In the air the forecast sits right under the header: no Pro teaser there.
            if detail.card.statusWord != .arrivalUnconfirmed {
                FlightExtrasView(shell: shell, store: extras, showTeasers: !shell.hidesUpsells && ![.inAir, .diverted].contains(detail.card.phase))
            }
        case .insights:
            VStack(alignment: .leading, spacing: 16) {
                proInsight(detail.proInsight)
                // P3 B12: crew see block time (off-block to on-block).
                if crew {
                    CrewBlockTimeView(shell: shell, flightId: flightId, revision: detail.card.asOf)
                }
                // P3: delay and gate prediction, taxi times, aircraft, connections, trends.
                FlightIntelView(
                    shell: shell, flightId: flightId, part: .insights, store: intel, proAccess: proAccess,
                    revision: detail.card.asOf
                )
            }
        case .yourTrip:
            yourTripCard(detail, store: store)
        case .alerts:
            alertsCard(detail, store: store)
        }
    }

    private func info(_ end: EndpointModel, _ field: FlightField) -> String? {
        end.info.first { $0.field == field }?.value
    }

    /// Airline and date, then the route in bold (the flight number is in the bar); the trial badge and the tracking
    /// state under it.
    private func header(_ detail: FlightDetailModel, trial: Bool) -> some View {
        let card = detail.card
        let route = String(localized: "\(card.depCity) to \(card.arrCity)")
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: ([card.airlineName, flightDateText(card.departureDate, card.departureDay)] as [String?]).compactMap { $0 }.joined(separator: " · "))
                .font(FlyFont.sans(15, relativeTo: .subheadline))
                .foregroundStyle(FlyColor.muted)
            Text(verbatim: "\(card.depCity) → \(card.arrCity)")
                .font(FlyFont.text(.title2, weight: .semibold))
                .foregroundStyle(FlyColor.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text(verbatim: "\(card.designator), \(route)"))
                .accessibilityAddTraits(.isHeader)
            if let boarding = boardingSummary(card: card, timeline: intel?.state.timeline ?? []) {
                boardingHeader(boarding, gate: info(detail.departure, .depGate))
                    .padding(.vertical, 8)
            }
            if let pnr = detail.booking?.pnr {
                Text(String(localized: "PNR \(pnr)"))
                    .font(FlyFont.sans(15, relativeTo: .subheadline))
                    .foregroundStyle(FlyColor.muted)
                    .textSelection(.enabled)
            }
            if trial {
                TrialBadge().padding(.top, 6)
            }
            switch detail.trackingState {
            case .tracked: EmptyView()
            case .archived:
                trackingNote(String(localized: "This flight is hidden from your list, and its alerts are off."))
            case .notTracked:
                trackingNote(String(localized: "You're not tracking this flight, so you won't get alerts for it."))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func boardingHeader(_ boarding: BoardingSummary, gate: String?) -> some View {
        let label: String
        let value: String
        switch boarding {
        case .expected(let time):
            label = String(localized: "Expected boarding")
            value = time.label(locale: .current)
        case .reported(let time):
            label = String(localized: "Boarding reported")
            value = time.label(locale: .current)
        case .boarding:
            label = String(localized: "Boarding")
            value = String(localized: "Now")
        case .gateClosed:
            label = String(localized: "Boarding")
            value = String(localized: "Gate closed")
        case .unknown:
            label = String(localized: "Boarding time")
            value = String(localized: "Not announced")
        }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                boardingField(label, value: value)
                boardingField(String(localized: "Gate"), value: gate ?? "—")
            }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) {
                boardingField(label, value: value)
                boardingField(String(localized: "Gate"), value: gate ?? "—")
            }
        }
    }

    private func boardingField(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(FlyFont.text(.subheadline)).foregroundStyle(FlyColor.muted)
            Text(value).font(FlyFont.text(.title2, weight: .bold)).foregroundStyle(FlyColor.ink)
        }
        .accessibilityElement(children: .combine)
    }

    private func trackingNote(_ text: String) -> some View {
        Text(text)
            .font(FlyFont.sans(14, relativeTo: .footnote))
            .foregroundStyle(FlyColor.muted)
            .padding(.top, 6)
    }

    /// The status word, what it means, the progress while airborne, flight time and distance. On the
    /// detail screen the timeline's "now" group has the one live pulse, so the progress chip stays still.
    private func statusCard(_ detail: FlightDetailModel) -> some View {
        let card = detail.card
        return VStack(alignment: .leading, spacing: 12) {
            FlightStatusBlock(card: card, wordSize: 34)
            if let reason = detail.delayReason {
                Text(String(localized: "Reason given: \(reason)"))
                    .font(FlyFont.sans(14, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
            }
            if let progress = card.progress {
                FlightProgressLine(
                    progress: progress, source: card.progressSource,
                    remaining: card.progressArrival.map { max(0, $0.timeIntervalSince(card.asOf)) },
                    livePulse: false
                )
            }
            if let updatedAt = card.updatedAt {
                let updated = updatedText(updatedAt, asOf: card.asOf)
                Text(updated)
                    .font(FlyFont.sans(12, relativeTo: .caption))
                    .foregroundStyle(FlyColor.muted)
                    .monospacedDigit()
                    .rollingDigits(value: updated)
            }
            if card.duration != nil || detail.distanceKm != nil {
                Hairline()
                HStack(alignment: .top, spacing: 28) {
                    if let duration = card.duration {
                        FlightStat(value: durationParts(duration).format(), label: String(localized: "Flight time"))
                    }
                    if let km = detail.distanceKm {
                        FlightStat(value: "\(km.formatted()) km", label: String(localized: "Distance"))
                    }
                }
            }
        }
        .flyCard()
    }

    /// Pro: is the inbound aircraft late? A teaser without Pro.
    @ViewBuilder
    private func proInsight(_ insight: ProInsight) -> some View {
        switch insight {
        case .none:
            EmptyView()
        case .teaser where shell.hidesUpsells:
            EmptyView()
        case .teaser:
            VStack(alignment: .leading, spacing: 8) {
                FlyCaption(text: String(localized: "Where's my plane"))
                Text(String(localized: "Pro can see whether your plane's earlier flight is running late."))
                    .font(FlyFont.text(.headline, weight: .semibold))
                Button(String(localized: "See Pro plans")) { shell.path.append(Route.paywall) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(FlyColor.primary)
                    .hitTarget()
            }
            .flyCard()
        case .details(let flight, let from, _, let landed, let late, let predicted, let reason):
            VStack(alignment: .leading, spacing: 6) {
                FlyCaption(text: String(localized: "Where's my plane"))
                Text(late >= 10 ? String(localized: "Your plane looks about \(late) min late.") : String(localized: "Your plane is on time."))
                    .font(FlyFont.text(.title3, weight: .semibold))
                    .foregroundStyle(late >= 10 ? FlyColor.delayed : FlyColor.onTime)
                Group {
                    if let flight, let from { Text("\(flight) from \(from)") }
                    if let predicted { Text(String(localized: "Expected departure \(predicted)")) }
                    if landed { Text(String(localized: "Your plane has landed here.")) }
                    if let reason { Text(reason).foregroundStyle(FlyColor.muted) }
                }
                .font(FlyFont.sans(15, relativeTo: .body))
            }
            .flyCard()
        }
    }

    private enum TripRow: Hashable {
        case booking, calendar, friends, share
    }

    /// "YOUR TRIP" (docs/UI_LIVELY_SPEC.md 7.2): booking, Add to calendar, the friends switch and Share, each a
    /// full-width row with hairlines between. Nothing new: the same actions as before, in one place.
    @ViewBuilder
    private func yourTripCard(_ detail: FlightDetailModel, store: DetailStore) -> some View {
        let tracked = detail.trackingState == .tracked
        let candidates: [TripRow?] = [
            tracked || detail.booking.map { !$0.isEmpty } == true ? TripRow.booking : nil,
            extras?.flight?.bestDeparture != nil ? TripRow.calendar : nil,
            extras?.share.share != nil ? TripRow.friends : nil,
            tracked ? TripRow.share : nil,
        ]
        let rows = candidates.compactMap { $0 }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                FlyCaption(text: String(localized: "Your trip"))
                    .padding(.bottom, 6)
                ForEach(Array(rows.enumerated()), id: \.element) { index, row in
                    tripRow(row, detail: detail, store: store, tracked: tracked)
                    if index < rows.count - 1 { Hairline().padding(.leading, 36) }
                }
            }
            .flyCard()
        }
    }

    @ViewBuilder
    private func tripRow(_ row: TripRow, detail: FlightDetailModel, store: DetailStore, tracked: Bool) -> some View {
        switch row {
        case .booking:
            let summary = detail.booking.flatMap { $0.isEmpty ? nil : bookingSummary($0) }
            if tracked {
                Button {
                    Task { await store.beginEditing() }
                } label: {
                    TripRowLabel(
                        title: String(localized: "Your booking"), systemImage: "ticket",
                        detail: summary ?? String(localized: "Add PNR, seat and cabin")
                    )
                }
                .buttonStyle(PressableCardStyle())
                .accessibilityHint(String(localized: "Edit booking details"))
            } else if let summary {
                TripRowLabel(title: String(localized: "Your booking"), systemImage: "ticket", detail: summary, showsChevron: false)
                    .accessibilityElement(children: .combine)
            }
        case .calendar:
            if let flight = extras?.flight {
                AddToCalendarRow(flight: flight)
            }
        case .friends:
            if let extras {
                FriendsCanSeeRow(store: extras)
            }
        case .share:
            Button {
                Task { await store.share() }
            } label: {
                HStack(spacing: 8) {
                    TripRowLabel(
                        title: String(localized: "Share flight"), systemImage: "square.and.arrow.up",
                        detail: String(localized: "Family can follow this flight live in the browser, no app needed. Your PNR and seat are never shared."),
                        showsChevron: !store.state.isSharing
                    )
                    if store.state.isSharing { ProgressView() }
                }
            }
            .buttonStyle(PressableCardStyle())
            .disabled(store.state.isSharing)
        }
    }

    private func savedTarget() -> SavedAlertTarget? {
        guard managementVisible, alertPhase == .active, shell.tab == .flights,
              UIApplication.shared.applicationState == .active,
              let state = store?.state, !state.isClosed, !state.isLoading, !state.isWorking,
              state.detail?.trackingState == .tracked, state.detail?.card.flightId == flightId,
              state.editor == nil, !state.isSharing, activity == nil, !confirmStop, !offerAlerts,
              let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                  .flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController,
              root.presentedViewController == nil else { return nil }
        return SavedAlertTarget(session: shell.session, verifiedOwner: shell.pickupOwner, flight: flightId,
            rows: LocalCache.trackingRows(in: shell.stack.context), epoch: shell.flights.firstAlerts.managementEpoch,
            screen: managementScreen)
    }

    private func endManagement() {
        managementScreen = UUID()
        managementTarget = nil
        managementHealth = nil
        managementBusy = false
    }

    /// Opening the controls only reads OS settings. Flight mutes remain on the existing switches.
    @ViewBuilder private var savedAlertControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let target = managementTarget, let health = managementHealth, target == savedTarget() {
                Text(healthText(health)).font(.footnote)
                if health.authorization == .notDetermined && !shell.settings.alertRequestAttempted {
                    Text(String(localized: "Enable alerts opens the iOS permission request. Your flight alert choices stay the same."))
                        .font(.footnote)
                    Button(String(localized: "Enable alerts")) {
                        guard !managementBusy, target == savedTarget() else { return }
                        managementBusy = true
                        Task {
                            await shell.flights.firstAlerts.enableManaged(target,
                                current: { savedTarget() },
                                priorChoice: { shell.settings.alertRequestAttempted },
                                read: { await LiveHealth().read().authorization },
                                persist: { shell.settings.consumeAlertRequest() },
                                request: {
                                    _ = try? await UNUserNotificationCenter.current().requestAuthorization(
                                        options: [.alert, .sound, .badge, .timeSensitive])
                                })
                            if managementTarget == target { endManagement() }
                        }
                    }.hitTarget()
                    Button(String(localized: "Not now")) {
                        guard !managementBusy, target == savedTarget() else { return }
                        shell.settings.deferFirstAlerts()
                        endManagement()
                    }.hitTarget()
                } else {
                    Button(String(localized: "Open notification settings")) {
                        guard !managementBusy, savedTarget() == target,
                              let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
                        endManagement()
                        UIApplication.shared.open(url)
                    }.hitTarget()
                }
            } else {
                Button(String(localized: "Manage flight alerts")) {
                    guard !managementBusy, let target = savedTarget() else { return }
                    managementBusy = true
                    managementTarget = target
                    Task {
                        let health = await LiveHealth().read()
                        guard managementTarget == target else { return }
                        managementBusy = false
                        if target == savedTarget() { managementHealth = health } else { endManagement() }
                    }
                }.hitTarget().disabled(savedTarget() == nil)
            }
        }
        .disabled(managementBusy)
        .onAppear { managementVisible = true }
        .onDisappear { managementVisible = false; endManagement() }
        .onChange(of: alertPhase) { _, phase in if phase != .active { endManagement() } }
        .onChange(of: shell.session) { _, _ in endManagement() }
    }

    /// The alert switches, grouped by where they happen on the journey, with the Lock Screen (Live Activity) control.
    @ViewBuilder
    private func alertsCard(_ detail: FlightDetailModel, store: DetailStore) -> some View {
        let showsLive = detail.trackingState == .tracked && live != nil
        let canManage = detail.trackingState == .tracked && shell.tab == .flights && !offerAlerts &&
            shell.hasAccount && shell.pickupOwner != nil
        if !detail.alerts.isEmpty || showsLive || canManage {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 8) {
                    if canManage { savedAlertControls }
                    ForEach(alertJourneySections(detail.alerts)) { section in
                        Text(journeyTitle(section.journey))
                            .font(FlyFont.sans(12, weight: .medium, relativeTo: .caption))
                            .foregroundStyle(FlyColor.muted)
                            .padding(.top, 8)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(section.toggles, id: \.group) { toggle in
                            AlertToggleRow(
                                toggle: toggle,
                                set: { value in Task { await store.setAlert(toggle.group, value) } },
                                openPaywall: shell.hidesUpsells ? nil : { shell.path.append(Route.paywall) }
                            )
                            if toggle.group != section.toggles.last?.group { Hairline() }
                        }
                    }
                    if !shell.hidesUpsells && detail.alerts.contains(where: \.locked) {
                        Button(String(localized: "See Pro plans")) { shell.path.append(Route.paywall) }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .tint(FlyColor.primary)
                            .hitTarget()
                    }
                    if showsLive, let live {
                        Hairline().padding(.vertical, 4)
                        Button(live ? String(localized: "Remove from Lock Screen") : String(localized: "Show on Lock Screen")) {
                            Task { await toggleLive(live) }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .tint(FlyColor.primary)
                        .hitTarget()
                    }
                }
            } label: {
                Text(String(localized: "Alerts for this flight"))
                    .font(FlyFont.sans(16, weight: .medium, relativeTo: .body))
                    .foregroundStyle(FlyColor.primary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .tint(FlyColor.muted)
            .flyCard()
        }
    }

    private func toggleLive(_ running: Bool) async {
        if running {
            await FlightLiveActivities.stop(flightId)
            live = false
        } else if let flight = await shell.flights.flight(id: flightId) {
            live = FlightLiveActivities.start(flight, client: shell.stack.client, push: shell.push, rules: shell.checkinRules)
        }
    }
}

/// "Pro free for this flight" / "Is flight pe Pro free" (P1 contract section 1).
private struct TrialBadge: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(localized: "Pro free for this flight"))
                .font(FlyFont.sans(13, weight: .medium, relativeTo: .footnote))
                .foregroundStyle(FlyColor.accent)
            Text(String(localized: "Is flight pe Pro free"))
                .font(FlyFont.sans(12, relativeTo: .caption))
                .foregroundStyle(FlyColor.muted)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(Capsule().stroke(FlyColor.accentLine, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

/// PNR, seat and cabin for this flight. Saves to `user_flights` through the detail model.
private struct BookingEditorSheet: View {
    var store: DetailStore

    var body: some View {
        NavigationStack {
            Form {
                if let editor = store.state.editor {
                    Section {
                        TextField(String(localized: "Booking reference (PNR)"), text: Binding(
                            get: { editor.pnr },
                            set: { store.setPnr($0) }
                        ))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        if editor.error == .pnr {
                            Text(String(localized: "A PNR is 5 to 8 letters and numbers."))
                                .foregroundStyle(FlyColor.cancelled)
                        }
                        TextField(String(localized: "Seat, for example 14C"), text: Binding(
                            get: { editor.seat },
                            set: { store.setSeat($0) }
                        ))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        if editor.error == .seat {
                            Text(String(localized: "A seat is at most \(TrackExtras.maxSeatLength) characters."))
                                .foregroundStyle(FlyColor.cancelled)
                        }
                        Picker(String(localized: "Cabin"), selection: Binding(
                            get: { editor.cabin },
                            set: { store.setCabin($0) }
                        )) {
                            Text(String(localized: "Not set")).tag(Cabin?.none)
                            ForEach(Cabin.allCases, id: \.self) { cabin in
                                Text(cabinName(cabin)).tag(Cabin?.some(cabin))
                            }
                        }
                    } footer: {
                        Text(String(localized: "Only you see these. They are never shared."))
                    }
                    .listRowBackground(FlyColor.paperRaised)
                }
            }
            .scrollContentBackground(.hidden)
            .background(FlyColor.paper)
            .navigationTitle(String(localized: "Booking details"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { store.cancelEditing() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save")) { Task { await store.saveEditor() } }
                        .disabled(store.state.editor?.isSaving == true)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The system share sheet for one message.
private struct ActivityText: Identifiable {
    let text: String
    var id: String { text }
}

private struct ActivitySheet: UIViewControllerRepresentable {
    let text: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// One line with the link (P1 contract section 2).
private func composeShareText(_ ready: FlightShareReady) -> String {
    let f = ready.flight
    return shareMessage(lines: [
        String(localized: "Track my flight \(f.carrierIata) \(f.flightNumber) \(f.depIata)→\(f.arrIata) live: \(ready.url)"),
    ])
}

private func bookingSummary(_ booking: BookingModel) -> String {
    var parts: [String] = []
    if let pnr = booking.pnr { parts.append(String(localized: "PNR \(pnr)")) }
    if let seat = booking.seat { parts.append(String(localized: "Seat \(seat)")) }
    if let cabin = booking.cabin { parts.append(cabinName(cabin)) }
    return parts.joined(separator: " · ")
}

private func cabinName(_ cabin: Cabin) -> String {
    switch cabin {
    case .economy: String(localized: "Economy")
    case .premiumEconomy: String(localized: "Premium economy")
    case .business: String(localized: "Business")
    case .first: String(localized: "First")
    }
}

/// `freePlan`: the user is not Pro and crew mode does not hide upsells (docs/PRO_TIERS.md section 4.2).
private func detailMessage(_ message: FlightDetailMessage, freePlan: Bool, upsellsHidden: Bool) -> String {
    switch message {
    case .offline: String(localized: "You're offline. Connect to the internet and try again.")
    case .refreshFailed: String(localized: "Couldn't update this flight. Pull down to try again.")
    case .actionFailed: String(localized: "Something went wrong on our side. Try again in a minute.")
    case .trackingLimitReached where freePlan:
        trackingLimitUpsellText(upsellsHidden: upsellsHidden)
    case .trackingLimitReached: String(localized: "You're tracking the most flights one account can track. Stop tracking one first.")
    case .shareFailed: String(localized: "Couldn't create the link. Please try again.")
    case .shareNotTracked: String(localized: "Track this flight first to share it.")
    }
}

/// FlightNudge Pro in Settings → Account & plan: the current plan, or a way to Pro.
struct ProSettingsSection: View {
    @ObservedObject var shell: AppShell

    var body: some View {
        Section(shell.billing.isAvailable ? String(localized: "FlightNudge Pro") : String(localized: "Account plan")) {
            let state = shell.pro.state
            if state.isPro {
                // "Pro via {owner}'s family" for family members (P3 B13) comes from the Pro state itself.
                ProStatusView(state: state)
            } else if !shell.billing.isAvailable {
                Text(String(localized: "Free plan: 5 live flights per month and 5 fresh searches per day. Cached searches are free."))
            } else if !shell.hidesUpsells {
                // Pro tiers (docs/PRO_TIERS.md section 4.4): the free plan includes five live flights per month.
                Text(String(localized: "Free plan: 5 live flights per month and 5 fresh searches per day. Cached searches are free. Pro adds 30 daily search units, faster updates, Where's my plane and delay predictions."))
                    .font(FlyFont.sans(14, relativeTo: .subheadline))
            }
            // P3 B12: crew mode hides Pro upsells.
            if shell.billing.isAvailable && (state.isPro || !shell.hidesUpsells) {
                Button(state.isPro ? String(localized: "See Pro plans") : String(localized: "Go Pro")) {
                    shell.path.append(Route.paywall)
                }
                .hitTarget()
            }
        }
        .task { await shell.pro.reload() }
    }
}

struct ImportScreen: View {
    @ObservedObject var shell: AppShell
    @State private var store: ImportStore?
    @State private var showFiles = false

    var body: some View {
        PaperScreen {
            VStack(alignment: .leading, spacing: 16) {
                Text(String(localized: "The ticket stays on this phone. Reading online sends only the words from it, never the file, and only if you allow it."))
                    .font(FlyFont.sans(15, relativeTo: .body))
                Button(String(localized: "Choose a PDF or screenshot")) { showFiles = true }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(FlyColor.paper)
                    .hitTarget()
                if let store {
                    if store.state.busy { ProgressView(String(localized: "Reading the ticket…")) }
                    if store.state.flights.count > 1 {
                        Text(String(localized: "Several flights were found. Choose one."))
                            .font(FlyFont.text(.title3, weight: .semibold))
                    }
                    ForEach(store.state.flights.indices, id: \.self) { index in
                        let flight = store.state.flights[index]
                        Button {
                            store.select(index)
                        } label: {
                            HStack {
                                Text(flight.flight.display).font(FlyFont.sans(17, weight: .medium, relativeTo: .headline))
                                if let date = flight.date { Text(FlightTimeFormat.fullDate(date)) }
                                if store.state.selected == index { Image(systemName: "checkmark") }
                            }
                        }
                        .hitTarget()
                        .accessibilityAddTraits(store.state.selected == index ? .isSelected : [])
                    }
                    if store.state.phase == .choose {
                        Button(String(localized: "Use this flight")) { store.continueSelection() }
                            .hitTarget()
                    }
                    if store.state.phase == .empty {
                        Text(String(localized: "No flight number was found."))
                        Toggle(String(localized: "Read tickets online"), isOn: Binding(
                            get: { store.state.consent },
                            set: { value in Task { await store.setConsent(value) } }
                        ))
                        Button(String(localized: "Try reading it online")) { Task { await store.tryCloud() } }
                            .disabled(!store.state.consent)
                            .hitTarget()
                    }
                    if let notice = store.state.notice { Text(importNotice(notice)) }
                }
                Spacer()
            }
            .padding(20)
        }
        .navigationTitle(String(localized: "Import a ticket"))
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.pdf, .image, .plainText], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                Task { await store?.picked(urls.map(\.absoluteString), mime: nil) }
            }
        }
        .task {
            if store == nil {
                let model = ImportTicketModel(shared: shell.shared, extractor: shell.extractor, cloud: shell.cloud, settings: shell.settings, today: shell.clock.today(tz: TimeZone.current.identifier))
                store = ImportStore(model: model)
            }
            await store?.start()
        }
        .onChange(of: store?.state.parsed?.flight) { _, flight in
            guard let parsed = store?.state.parsed, flight != nil || parsed.date != nil else { return }
            shell.path.append(Route.add(AddFlightPrefill(flight: parsed.flight, date: parsed.date, pnr: parsed.pnr, source: TrackSource.fromWire(parsed.source))))
        }
    }
}

// MARK: - rows

private func banner(_ text: String) -> some View {
    Text(text).font(FlyFont.sans(14, relativeTo: .footnote)).padding(.horizontal, 16).padding(.top, 8)
}

// MARK: - stores

@MainActor
@Observable
final class FlightsStore {
    var state: FlightsState
    let model: FlightsModel
    init(model: FlightsModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }
    func reload(session: SessionState) async { await model.reload(session: session); state = model.state }
    func refresh(session: SessionState) async { await model.refresh(session: session); state = model.state }
}

@MainActor
@Observable
final class AddStore {
    var state: AddFlightState
    let model: AddFlightModel
    init(model: AddFlightModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }
    func pull() { state = model.state }
    func setFlight(_ text: String) { model.setFlightInput(text); state = model.state }
    func setDate(_ date: LocalDate) { model.setDate(date); state = model.state }
    func setPnr(_ text: String) { model.setPnr(text); state = model.state }
    func setSeat(_ text: String) { model.setSeat(text); state = model.state }
    func search() async { await model.search(); state = model.state }
    func track(_ id: String) async { await model.track(flightId: id); state = model.state }
    func open(_ id: String) async { await model.openTracked(flightId: id); state = model.state }
}

@MainActor
@Observable
final class DetailStore {
    var state: FlightDetailState
    let model: FlightDetailScreenModel
    init(model: FlightDetailScreenModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }
    func load() async { await model.load(); state = model.state }
    func reload() async { await model.reload(); state = model.state }
    func untrack() async { await model.untrack(); state = model.state }
    /// Try again after an offline or failed update: the old message goes first, so success leaves none.
    func refresh() async { model.clearMessage(); await model.refresh(); state = model.state }
    func setAlert(_ group: AlertGroup, _ enabled: Bool) async { await model.setAlert(group, enabled: enabled); state = model.state }
    func beginEditing() async { await model.beginEditing(); state = model.state }
    func setPnr(_ text: String) { model.setEditorPnr(text); state = model.state }
    func setSeat(_ text: String) { model.setEditorSeat(text); state = model.state }
    func setCabin(_ cabin: Cabin?) { model.setEditorCabin(cabin); state = model.state }
    func cancelEditing() { model.cancelEditing(); state = model.state }
    func saveEditor() async { await model.saveEditor(); state = model.state }
    func share() async { await model.share(); state = model.state }
    func shareHandled() { model.shareHandled(); state = model.state }
    func clearMessage() { model.clearMessage(); state = model.state }
}

@MainActor
@Observable
final class SettingsStoreBox {
    var state: SettingsState
    let model: SettingsModel
    init(model: SettingsModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }
    func load() async { await model.load(); state = model.state }
    /// After the save flow changed the account.
    func reloadAccount() async { await model.reloadAccount(); state = model.state }
    func signOut() async { await model.signOut(); state = model.state }
    func setAlert(_ group: AlertGroup, _ enabled: Bool) async { await model.setAlert(group, enabled: enabled); state = model.state }
    func setConsent(_ granted: Bool) async { await model.setCloudConsent(granted); state = model.state }
}

@MainActor
@Observable
final class ImportStore {
    var state: ImportState
    let model: ImportTicketModel
    init(model: ImportTicketModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }
    func start() async { await model.start(); state = model.state }
    func picked(_ uris: [String], mime: String?) async { await model.picked(uris: uris, mimeType: mime); state = model.state }
    func select(_ index: Int) { model.select(index); state = model.state }
    func setConsent(_ granted: Bool) async { await model.setConsent(granted); state = model.state }
    func tryCloud() async { await model.tryCloud(); state = model.state }
    func continueSelection() { model.continueWithSelection(); state = model.state }
}

// MARK: - copy

func statusWord(_ word: FlightStatusWord) -> String {
    switch word {
    case .scheduleOnly: String(localized: "Timetable only")
    case .scheduled: String(localized: "Scheduled")
    case .onTime: String(localized: "On time")
    case .delayed: String(localized: "Delayed")
    case .early: String(localized: "Early")
    case .checkInOpen: String(localized: "Check-in open")
    case .boarding: String(localized: "Boarding")
    case .gateClosed: String(localized: "Gate closed")
    case .departed: String(localized: "Departed")
    case .arrivalUnconfirmed: String(localized: "Arrival unconfirmed")
    case .inTheAir: String(localized: "In the air")
    case .landingSoon: String(localized: "Landing soon")
    case .landed: String(localized: "Landed")
    case .arrived: String(localized: "Arrived")
    case .cancelled: String(localized: "Cancelled")
    case .diverted: String(localized: "Diverted")
    }
}

/// "in 35 min", "4 min ago", "now". Shared with FlightUI.swift.
func relative(_ time: RelativeTime) -> String {
    switch time.unit {
    case .now: String(localized: "now")
    case .minutes: time.isPast ? String(localized: "\(time.amount) min ago") : String(localized: "in \(time.amount) min")
    case .hours: time.isPast ? String(localized: "\(time.amount) hr ago") : String(localized: "in \(time.amount) hr")
    case .days: time.isPast ? String(localized: "\(time.amount) days ago") : String(localized: "in \(time.amount) days")
    }
}

/// "today", "in 3 days". Shared with FlightUI.swift.
func dayText(_ day: RelativeDay) -> String {
    switch day {
    case .today: String(localized: "today")
    case .tomorrow: String(localized: "tomorrow")
    case .yesterday: String(localized: "yesterday")
    case .inDays(let days): String(localized: "in \(days) days")
    case .daysAgo(let days): String(localized: "\(days) days ago")
    }
}

func alertTitle(_ group: AlertGroup) -> String {
    switch group {
    case .delays: String(localized: "Delays and schedule changes")
    case .gate: String(localized: "Gate and terminal")
    case .boarding: String(localized: "Boarding")
    case .takeoffAndLanding: String(localized: "Take-off and landing")
    case .baggage: String(localized: "Baggage belt")
    case .disruption: String(localized: "Cancellation and diversion")
    case .inboundAircraft: String(localized: "Where's my plane (Pro)")
    case .checkin: String(localized: "Web check-in reminders")
    case .weather: String(localized: "Fog and low visibility")
    case .aircraftSwap: String(localized: "Plane change (Pro)")
    case .connections: String(localized: "Connection at risk (Pro)")
    }
}

private func prefillText(_ notice: PrefillNotice) -> String {
    switch notice {
    case .checkDetails: String(localized: "Check these details from the ticket.")
    case .flightUnreadable: String(localized: "The flight number could not be read.")
    case .dateUnreadable: String(localized: "The date could not be read.")
    case .dateOutOfRange: String(localized: "That ticket date is outside the dates we can search.")
    }
}

/// Pro tiers (docs/PRO_TIERS.md section 4.1): the free plan's limit on a Track button, an upsell rather than an error.
/// Also used by the route search.
func trackingLimitUpsellText(upsellsHidden: Bool) -> String {
    if upsellsHidden { return String(localized: "You’ve used all 5 free flights this month. Try again next month.") }
    return String(localized: "You’ve used all 5 free flights this month. Try next month or go Pro.")
}

private func trackText(_ problem: TrackProblem?, upsellsHidden: Bool) -> String {
    switch problem {
    case .limitReached(_, let proLimit) where proLimit != nil: trackingLimitUpsellText(upsellsHidden: upsellsHidden)
    case .limitReached: String(localized: "You're tracking the most flights allowed. Stop tracking one you no longer need, then try again.")
    case .offline: FlyStateText.offline
    case .flightGone: String(localized: "That flight is no longer available. Search again.")
    case .notConfigured: String(localized: "Backend not configured.")
    case .invalidDetails, .detailsNotSaved: String(localized: "The booking reference or seat could not be saved.")
    case .failed: FlyStateText.error
    case nil: ""
    }
}

func accountText(_ account: AccountKind) -> String {
    switch account {
    case .loading: String(localized: "Loading…")
    case .notConfigured: String(localized: "Backend not configured.")
    case .signedOut: String(localized: "Signed out")
    case .anonymous: String(localized: "Guest on this phone")
    case .apple(let email): appleDisplayEmail(email) ?? String(localized: "Signed in with Apple")
    case .google(let email): email ?? String(localized: "FlightNudge account")
    }
}

func settingsMessage(_ message: SettingsMessage) -> String {
    switch message {
    case .notConfigured: String(localized: "Signing in isn't set up in this build.")
    case .offline: FlyStateText.offline
    case .failed: String(localized: "Couldn't change your account. Try again in a minute.")
    case .signedOut: String(localized: "Signed out. You're now a guest on this phone.")
    }
}

func pushText(_ push: PushAvailability) -> String {
    switch push {
    case .checking: String(localized: "Checking alerts…")
    case .notConfigured: String(localized: "Push is not configured. Add GoogleService-Info.plist from the Firebase project. The app still runs.")
    case .ready: String(localized: "Alerts can reach this phone.")
    }
}

func healthText(_ health: NotificationHealth) -> String {
    switch health.authorization {
    case .notDetermined: return String(localized: "Notifications have not been requested yet.")
    case .denied: return String(localized: "Notifications are off.")
    case .provisional: return String(localized: "Alerts arrive quietly. Turn on full alerts in Settings so you hear gate changes.")
    case .authorized:
        if !health.alertsAllowed {
            return String(localized: "Notifications are allowed, but visible alerts are off. Open notification settings to enable them.")
        }
        if health.timeSensitiveAllowed {
            return String(localized: "Alerts are allowed, including time-sensitive gate and delay alerts.")
        }
        return String(localized: "Alerts are allowed. Turn on Time-Sensitive Notifications so a gate change can break through Focus.")
    }
}

private func importNotice(_ notice: ImportNotice) -> String {
    switch notice {
    case .truncated: String(localized: "Only the first part of the ticket was read.")
    case .cloudFailed: String(localized: "Couldn't read the ticket online. Type the flight number instead.")
    case .rateLimited: String(localized: "You've used today's online readings. Type the flight number instead.")
    case .offline: FlyStateText.offline
    case .notConfigured: String(localized: "Reading tickets online isn't available yet. Type the flight number instead.")
    case .nothingFound: String(localized: "No flight number was found.")
    }
}

enum OfflinePassStorage {
    static var root: URL {
        URL.applicationSupportDirectory.appending(path: "BoardingPasses", directoryHint: .isDirectory)
    }

    static func location(session: SessionState, flightId: String) -> URL? {
        guard case .signedIn(let user, _, _) = session,
              let owner = UUID(uuidString: user), let flight = UUID(uuidString: flightId) else { return nil }
        return root.appending(path: owner.uuidString).appending(path: flight.uuidString)
    }
}

private enum PassPreview: Identifiable {
    case pdf(PDFDocument)
    case wallet(PKPass)

    var id: String {
        switch self {
        case .pdf: "pdf"
        case .wallet: "wallet"
        }
    }
}

private struct OfflinePassButton: View {
    let session: SessionState
    let flightId: String
    let allowManage: Bool
    @State private var choosing = false
    @State private var preview: PassPreview?
    @State private var problem: String?
    @State private var saved = false
    @Environment(\.openURL) private var openURL

    private var location: URL? { OfflinePassStorage.location(session: session, flightId: flightId) }

    var body: some View {
        Group {
            if let location, saved {
                HStack {
                    Button("Boarding pass", systemImage: "ticket") {
                        open(location)
                    }
                    .frame(minHeight: 44)
                    if allowManage {
                        Spacer()
                        Menu {
                            Button("Replace pass") { choosing = true }
                            Button("Remove pass", role: .destructive) {
                                do { try FileManager.default.removeItem(at: location); saved = false }
                                catch { problem = "Couldn’t remove this pass." }
                            }
                        } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                        .accessibilityLabel("Boarding pass options")
                    }
                }
                .font(FlyFont.text(.subheadline, weight: .semibold))
                .buttonStyle(.borderless)
            }
        }
        .onAppear { saved = location.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.pdf, UTType(filenameExtension: "pkpass") ?? .data]) { result in
            guard let destination = location else { return }
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                _ = try decode(data)
                let directory = destination.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var folder = directory
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try folder.setResourceValues(values)
                try data.write(to: destination, options: [.atomic, .completeFileProtection])
                saved = true
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError {
                return
            } catch { problem = "Choose a readable PDF or an airline-issued .pkpass file." }
        }
        .sheet(item: $preview) { item in
            switch item {
            case .pdf(let document):
                NavigationStack {
                    BoardingPDF(document: document)
                        .navigationTitle("Boarding pass")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Done") { preview = nil } }
                }
            case .wallet(let pass): BoardingWallet(pass: pass)
            }
        }
        .alert("Boarding pass", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    private func decode(_ data: Data) throws -> PassPreview {
        if data.starts(with: "%PDF-".utf8), let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.pageCount > 0 {
            return .pdf(pdf)
        }
        let pass = try PKPass(data: data)
        return .wallet(pass)
    }

    private func open(_ location: URL) {
        do {
            let item = try decode(Data(contentsOf: location))
            if case .wallet(let pass) = item {
                if PKPassLibrary().containsPass(pass), let url = pass.passURL { openURL(url); return }
                guard PKAddPassesViewController.canAddPasses() else { problem = "Wallet is unavailable on this device."; return }
            }
            preview = item
        } catch { problem = "Couldn’t open this pass. Replace it from flight details." }
    }
}

private struct BoardingPDF: UIViewRepresentable {
    let document: PDFDocument
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = document
        view.autoScales = true
        return view
    }
    func updateUIView(_ uiView: PDFView, context: Context) {}
}

private struct BoardingWallet: UIViewControllerRepresentable {
    let pass: PKPass
    func makeUIViewController(context: Context) -> UIViewController {
        PKAddPassesViewController(pass: pass) ?? UIViewController()
    }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}

private struct ArrivalForm: Decodable {
    let country: String?
    let name: String?
    let url: URL?
    let note: String?

    static func decodeRows(_ data: Data) -> [String: ArrivalForm] {
        let rows = (try? JSONDecoder().decode([ArrivalForm].self, from: data)) ?? []
        var result: [String: ArrivalForm] = [:]
        for row in rows { if let country = row.country { result[country] = row } }
        return result
    }

    static var cached: [String: ArrivalForm] {
        UserDefaults.standard.data(forKey: "arrivalRows").map(decodeRows) ?? [:]
    }

    static let directory: [String: ArrivalForm] = {
        guard let url = Bundle.main.url(forResource: "arrival-forms", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: ArrivalForm].self, from: data)) ?? [:]
    }()
}
