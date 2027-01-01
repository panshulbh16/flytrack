import FlyTrackCore
import SwiftUI
import UIKit

// Calendar import v2 ("Find my flights", docs/CALENDAR_IMPORT_V2_CONTRACTS.md section 7) on iOS: the import screen
// (explainer, results with upcoming and past lists, the bulk run and the finish), the Flights banner and one-time
// card, the Settings section and the Passport "Added from your calendar" section. Free for everyone. Logic lives in
// FlyTrackCore (CalendarFinds / CalendarBulk / CalendarImport / CalendarPickup / CalendarLogbook).

@MainActor
@Observable
final class CalendarImportStore {
    var state: CalendarImportState
    let model: CalendarImportModel
    init(model: CalendarImportModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }
}

// MARK: - the import screen

struct CalendarImportScreen: View {
    @ObservedObject var shell: AppShell
    @State private var store: CalendarImportStore?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        PaperScreen {
            if let store {
                content(store)
            } else {
                ProgressView(String(localized: "Looking for flights…"))
                    .padding(.top, 40)
            }
        }
        // Back from iOS Settings with calendar access turned on: scan instead of still saying access is off.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, let store else { return }
            Task {
                await store.model.recheckAccess()
                shell.calendarImport.reload()
            }
        }
        // A scan may have found that Google needs reconnecting, or works again.
        .onChange(of: googleStatus) { _, _ in shell.calendarImport.reload() }
        .navigationTitle(String(localized: "From your calendar"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if store == nil {
                let model = shell.calendarImport.importModel(passport: shell.passport)
                store = CalendarImportStore(model: model)
                await model.start()
                shell.calendarImport.reload()
                await shell.calendarImport.refreshBanner()
            } else {
                // Back from Add flight: mark what was just added.
                await store?.model.refreshTracked()
            }
        }
        .onDisappear {
            Task {
                shell.calendarImport.reload()
                await shell.calendarImport.refreshBanner()
            }
        }
    }

    private var googleStatus: GoogleCalendarStatus? {
        if case .results(let results) = store?.state { return results.google }
        return nil
    }

    /// After Google is connected: list what both calendars hold.
    private func scan(_ store: CalendarImportStore) -> () -> Void {
        { Task { await store.model.scan() } }
    }

    @ViewBuilder
    private func content(_ store: CalendarImportStore) -> some View {
        switch store.state {
        case .intro:
            CalendarExplainer(center: shell.calendarImport, find: { Task { await store.model.scanTapped() } }, connected: scan(store))
        case .permissionDenied(let restricted):
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(String(localized: "Calendar access is off"))
                        .font(FlyFont.text(.title, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(restricted
                         ? String(localized: "Calendar access is restricted on this iPhone.")
                         : String(localized: "FlightNudge needs full access to your calendar to find flights. You can allow it in Settings."))
                        .font(FlyFont.sans(16, relativeTo: .body))
                    ManualFlightButton { shell.path.append(Route.add(AddFlightPrefill())) }
                    if !restricted {
                        Button(String(localized: "Open Settings")) {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                        .buttonStyle(.bordered)
                        .hitTarget()
                    }
                    GoogleCalendarConnect(center: shell.calendarImport, connected: scan(store))
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .scanning:
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label(String(localized: "Looking for flights…"), systemImage: "calendar")
                        .font(FlyFont.sans(16, weight: .medium, relativeTo: .headline))
                        .foregroundStyle(FlyColor.muted)
                    FlightListSkeleton()
                }
                .padding(16)
            }
            .scrollDisabled(true)
        case .unavailable:
            VStack(spacing: 16) {
                InlineNotice(title: String(localized: "The calendar could not be read. Try again later."))
                Button(String(localized: "Scan again")) { Task { await store.model.scan() } }
                    .hitTarget()
            }
            .padding(24)
        case .results(let results):
            if let finish = results.finish {
                CalendarFinishView(
                    finish: finish,
                    openPassport: { shell.openAirTime() },
                    done: { shell.showFlights() },
                    reviewRest: { store.model.reviewRest() },
                    openPaywall: shell.hidesUpsells ? nil : { shell.path.append(Route.paywall) }
                )
            } else {
                CalendarResultsView(shell: shell, store: store, results: results)
            }
        }
    }
}

/// "Find your flights": what happens, the privacy line, and the one button that asks for access.
private struct CalendarExplainer: View {
    @ObservedObject var center: CalendarImportCenter
    let find: () -> Void
    let connected: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "calendar.badge.clock")
                    .font(.system(size: 40))
                    .foregroundStyle(FlyColor.accent)
                    .frame(width: 72, height: 72)
                    .overlay(Circle().stroke(FlyColor.accentLine, lineWidth: 1))
                    .accessibilityHidden(true)
                Text(String(localized: "Find your flights"))
                    .font(FlyFont.text(.largeTitle, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(String(localized: "We look through your phone's calendar, one year back and one year ahead, and list the flights we find. You choose what to add."))
                    .font(FlyFont.sans(17, relativeTo: .body))
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 20))
                        .foregroundStyle(FlyColor.onTime)
                        .accessibilityHidden(true)
                    Text(String(localized: "Event text stays on your device. Flight lookups use flight numbers and dates. Saved flights include airports and times."))
                        .font(FlyFont.sans(15, relativeTo: .subheadline))
                        .foregroundStyle(FlyColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .flyCard(padding: 14)
                Button(action: find) {
                    Label(String(localized: "Find my flights"), systemImage: "calendar")
                        .font(FlyFont.sans(17, weight: .medium, relativeTo: .headline))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 6))
                .controlSize(.large)
                .foregroundStyle(FlyColor.paper)
                .hitTarget()
                GoogleCalendarConnect(center: center, connected: connected)
            }
            .padding(24)
        }
    }
}

// MARK: - Google Calendar

/// "Connect Google Calendar" (or Reconnect) with what it reads. Nothing in a build without the switch, or while a
/// working account is connected.
struct GoogleCalendarConnect: View {
    @ObservedObject var center: CalendarImportCenter
    /// A plain row in Settings, as its neighbours; a full-width button elsewhere.
    var inSettings = false
    let connected: () -> Void
    @State private var failed = false

    var body: some View {
        if AppConfig.isGoogleCalendarEnabled && (center.googleEmail == nil || center.googleNeedsReconnect) {
            VStack(alignment: .leading, spacing: 8) {
                if center.googleNeedsReconnect {
                    Text(String(localized: "FlightNudge can no longer read this Google Calendar."))
                        .font(FlyFont.sans(15, relativeTo: .subheadline))
                }
                if inSettings {
                    button
                } else {
                    button
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: 6))
                        .controlSize(.large)
                        .tint(FlyColor.primary)
                }
                Text(String(localized: "Read-only. Your events are read on this phone and never sent to FlightNudge."))
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if failed {
                    Text(String(localized: "Google Calendar could not be connected. Try again."))
                        .font(FlyFont.sans(14, relativeTo: .footnote))
                        .foregroundStyle(FlyColor.cancelled)
                }
            }
        }
    }

    private var button: some View {
        Button {
            Task {
                failed = false
                let result = await center.connectGoogle()
                failed = result == .failed
                if result == .connected { connected() }
            }
        } label: {
            HStack(spacing: 8) {
                if center.googleBusy { ProgressView() }
                Text(title)
            }
            .frame(maxWidth: inSettings ? nil : .infinity)
        }
        .disabled(center.googleBusy)
        .hitTarget()
    }

    private var title: String {
        if center.googleBusy { return String(localized: "Connecting…") }
        return center.googleNeedsReconnect ? String(localized: "Reconnect Google Calendar") : String(localized: "Connect Google Calendar")
    }
}

/// Settings → Imports & calendar: connect, or the connected address with Disconnect.
private struct GoogleCalendarSettings: View {
    @ObservedObject var shell: AppShell
    @ObservedObject var center: CalendarImportCenter
    @State private var confirmDisconnect = false

    var body: some View {
        if let email = center.googleEmail {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Google Calendar"))
                Text(email)
                    .font(FlyFont.sans(14, relativeTo: .subheadline))
                    .foregroundStyle(FlyColor.muted)
            }
            .accessibilityElement(children: .combine)
        }
        GoogleCalendarConnect(center: center, inSettings: true) { shell.path.append(Route.calendarImport) }
        if center.googleEmail != nil {
            Button(String(localized: "Disconnect Google Calendar"), role: .destructive) { confirmDisconnect = true }
                // PaperScreen's ink foreground would otherwise hide the destructive red.
                .foregroundStyle(FlyColor.cancelled)
                .disabled(center.googleBusy)
                .hitTarget()
                .confirmationDialog(
                    String(localized: "Disconnect Google Calendar?"), isPresented: $confirmDisconnect, titleVisibility: .visible
                ) {
                    Button(String(localized: "Disconnect Google Calendar"), role: .destructive) { Task { await center.disconnectGoogle() } }
                    Button(String(localized: "Cancel"), role: .cancel) {}
                } message: {
                    Text(String(localized: "Flights you already added stay. Google access also ends on your other devices."))
                }
        }
    }
}

// MARK: - results

private struct CalendarResultsView: View {
    @ObservedObject var shell: AppShell
    let store: CalendarImportStore
    let results: CalendarResults

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                summary
                googleNotice
                if results.finds.isEmpty {
                    noResults
                } else {
                    if !results.finds.upcoming.isEmpty {
                        section(.upcoming, String(localized: "Upcoming"), results.finds.upcoming)
                    }
                    if !results.finds.past.isEmpty {
                        section(.past, String(localized: "Past · for your Air Time"), results.finds.past)
                    }
                }
                if !results.finds.isEmpty {
                    Button(String(localized: "Scan again")) { Task { await store.model.scan() } }
                        .disabled(results.isRunning)
                        .hitTarget()
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom) {
            if !results.finds.isEmpty { bottomBar }
        }
        // Rows change status live during a run (instant with Reduce Motion).
        .motionAnimation(FlyMotion.standard, value: results.statuses)
    }

    /// Google was connected but not read: say so, or an empty list would look like "you have no flights".
    @ViewBuilder
    private var googleNotice: some View {
        switch results.google {
        case .notConnected, .ok:
            EmptyView()
        case .unavailable:
            InlineNotice(title: String(localized: "Google Calendar could not be read. Try again later."))
        case .needsReconnect:
            GoogleCalendarConnect(center: shell.calendarImport) { Task { await store.model.scan() } }
                // As "Scan again": the scan after connecting would not start during a run.
                .disabled(results.isRunning)
                .flyCard(padding: 14)
        }
    }

    /// Nothing found (docs/UI_LIVELY_SPEC.md 5.6): a centred block with what was read, then the ways forward.
    private var noResults: some View {
        VStack(spacing: 14) {
            // Google was not read: the notice above says so, and "no flights" would not be true.
            if results.google != .unavailable && results.google != .needsReconnect {
                Image(systemName: "calendar.badge.exclamationmark")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(FlyColor.accentLine)
                    .accessibilityHidden(true)
                Text(String(localized: "No flights in your calendar"))
                    .font(FlyFont.text(.title2, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(String(localized: "We read \(results.eventsRead) events from the last and next 12 months and none looked like a flight."))
                    .font(FlyFont.sans(15, relativeTo: .body))
                    .foregroundStyle(FlyColor.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ManualFlightButton { shell.path.append(Route.add(AddFlightPrefill())) }
                .padding(.top, 6)
            ImportTicketButton(shell: shell, expands: true)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(FlyColor.primary)
            Button {
                Task { await store.model.scan() }
            } label: {
                Text(String(localized: "Scan again"))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .tint(FlyColor.primary)
            .disabled(results.isRunning)
            if results.google == .notConnected {
                VStack(alignment: .leading, spacing: 14) {
                    GoogleCalendarConnect(center: shell.calendarImport) { Task { await store.model.scan() } }
                    Text(String(localized: "Using Outlook or another calendar? Add its account in iPhone Settings → Apps → Calendar → Calendar Accounts, then scan again."))
                        .font(FlyFont.sans(14, relativeTo: .footnote))
                        .foregroundStyle(FlyColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)
            }
        }
        .font(FlyFont.sans(15, weight: .medium, relativeTo: .subheadline))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    @ViewBuilder
    private var summary: some View {
        let up = results.finds.upcoming.count
        let past = results.finds.past.count
        VStack(alignment: .leading, spacing: 6) {
            if up > 0 || past > 0 {
                Text(summaryText(upcoming: up, past: past))
                    .font(FlyFont.text(.title, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
            }
            if results.truncated {
                Text(String(localized: "Your calendar is very full, so only the first 10,000 events were read."))
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
            }
        }
        .padding(.bottom, 4)
    }

    private func summaryText(upcoming: Int, past: Int) -> String {
        if upcoming > 0 && past > 0 {
            let u = String(localized: "\(upcoming) upcoming flights")
            let p = String(localized: "\(past) past flights")
            return String(localized: "We found \(u) and \(p)")
        }
        if upcoming > 0 { return String(localized: "We found \(upcoming) upcoming flights") }
        return String(localized: "We found \(past) past flights")
    }

    @ViewBuilder
    private func section(_ kind: CalendarFindKind, _ title: String, _ finds: [CalendarFind]) -> some View {
        let selectable = finds.filter { results.isSelectable($0) }
        HStack(alignment: .firstTextBaseline) {
            FlyCaption(text: title)
            Spacer()
            if !selectable.isEmpty {
                let allOn = selectable.allSatisfy(\.selected)
                Button(allOn ? String(localized: "Unselect all") : String(localized: "Select all")) {
                    store.model.setAll(kind, selected: !allOn)
                }
                .font(FlyFont.sans(14, weight: .medium, relativeTo: .subheadline))
                .disabled(results.isRunning)
                .hitTarget()
            }
        }
        .padding(.top, 12)
        ForEach(finds) { find in
            CalendarFindRow(
                find: find,
                status: results.statuses[find.id],
                selectable: results.isSelectable(find),
                prefill: results.tapPrefill(find),
                running: results.isRunning,
                toggle: { store.model.toggle(find.id) },
                openAdd: { prefill in shell.path.append(Route.add(prefill)) },
                upsellsHidden: shell.hidesUpsells
            )
        }
    }

    @ViewBuilder
    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let run = results.run {
                HStack(alignment: .firstTextBaseline) {
                    Text(run.stage == .past
                         ? String(localized: "Adding past flights to your Air Time…")
                         : String(localized: "Adding your flights…"))
                        .font(FlyFont.sans(15, weight: .medium, relativeTo: .headline))
                    Spacer()
                    if run.stage == .upcoming {
                        Text(String(localized: "\(run.done) of \(run.total)"))
                            .font(FlyFont.sans(15, relativeTo: .body))
                            .monospacedDigit()
                            .rollingDigits(value: run.done)
                    }
                }
                if run.stage == .upcoming {
                    ProgressView(value: run.fraction)
                        .tint(FlyColor.accent)
                        .motionAnimation(FlyMotion.standard, value: run.done)
                    Button(String(localized: "Stop")) { store.model.stop() }
                        .disabled(results.stopping)
                        .hitTarget()
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } else {
                if results.showsCapNote {
                    Text(String(localized: "We track up to \(calendarMaxTrackPerRun) flights at a time. Tap again for the rest."))
                        .font(FlyFont.sans(13, relativeTo: .footnote))
                        .foregroundStyle(FlyColor.muted)
                }
                Button {
                    Task { await store.model.addSelected() }
                } label: {
                    Text(primaryTitle(results.primaryAction))
                        .font(FlyFont.sans(17, weight: .medium, relativeTo: .headline))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .contentTransition(.numericText())
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 6))
                .controlSize(.large)
                .foregroundStyle(FlyColor.paper)
                .disabled(results.primaryAction == .nothingSelected)
                .motionAnimation(FlyMotion.standard, value: results.primaryAction)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func primaryTitle(_ action: CalendarPrimaryAction) -> String {
        switch action {
        case .trackAll(let n): String(localized: "Track all (\(n))")
        case .addPast(let n): String(localized: "Add \(n) past flights to Air Time")
        case .addAll(let n): String(localized: "Add all (\(n))")
        case .nothingSelected: String(localized: "Choose flights to add")
        }
    }
}

/// One find: a check circle when it can be ticked, the flight, the route and date, and what is going on with it.
private struct CalendarFindRow: View {
    let find: CalendarFind
    let status: CalendarRowStatus?
    let selectable: Bool
    let prefill: AddFlightPrefill?
    let running: Bool
    let toggle: () -> Void
    let openAdd: (AddFlightPrefill) -> Void
    /// Crew mode: no Pro mentions.
    var upsellsHidden = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            leading
            Button {
                if let prefill { openAdd(prefill) } else if selectable { toggle() }
            } label: {
                details
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(running || (prefill == nil && !selectable))
        }
        .flyCard(padding: 12)
        .opacity(find.state == .new ? 1 : 0.8)
    }

    @ViewBuilder
    private var leading: some View {
        if find.state == .tracked || find.state == .inPassport || status?.isDone == true {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 24))
                .foregroundStyle(FlyColor.onTime)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        } else if status == .searching {
            ProgressView()
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        } else if selectable {
            Button(action: toggle) {
                Image(systemName: find.selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 24))
                    .foregroundStyle(find.selected ? FlyColor.accent : FlyColor.outline)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(running)
            .sensoryFeedback(.selection, trigger: find.selected)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(find.selected ? String(localized: "Selected") : String(localized: "Not selected"))
            .accessibilityAddTraits(find.selected ? [.isSelected] : [])
        } else {
            Image(systemName: prefill != nil ? "square.and.pencil" : "minus.circle")
                .font(.system(size: 22))
                .foregroundStyle(FlyColor.muted)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        }
    }

    private var title: String {
        if let flight = find.flight { return flight }
        if let from = find.from, let to = find.to, from.iata != to.iata { return "\(from.iata) → \(to.iata)" }
        if let to = find.to { return String(localized: "Flight to \(to.city)") }
        if let from = find.from { return String(localized: "Flight from \(from.city)") }
        return String(localized: "Flight")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let leg = find.leg, let count = find.legCount {
                Text(String(localized: "Part \(leg) of \(count)"))
                    .font(FlyFont.sans(11, weight: .medium, relativeTo: .caption2))
                    .foregroundStyle(FlyColor.muted)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: title)
                    .font(FlyFont.sans(17, weight: .medium, relativeTo: .headline))
                Spacer(minLength: 8)
                Text(verbatim: FlightTimeFormat.weekdayDayMonth(find.date) + (find.departTime.map { " · \($0)" } ?? ""))
                    .font(FlyFont.sans(14, relativeTo: .subheadline))
                    .foregroundStyle(FlyColor.muted)
                    .monospacedDigit()
            }
            if find.flight != nil || find.from != nil || find.to != nil {
                Text(verbatim: "\(find.from?.iata ?? "?") → \(find.to?.iata ?? "?")")
                    .numeralFont(20)
                if let from = find.from, let to = find.to {
                    Text(verbatim: "\(from.city) – \(to.city)")
                        .font(FlyFont.sans(13, relativeTo: .footnote))
                        .foregroundStyle(FlyColor.muted)
                }
            }
            if let issue = shownIssue {
                Text(calendarIssueText(issue))
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.delayed)
            }
            stateLine
        }
        .accessibilityElement(children: .combine)
    }

    /// One issue line; the missing-airport ones are said by the state line already.
    private var shownIssue: CalendarReviewIssue? {
        let hidden: [CalendarReviewIssue] = find.confidence == .needsDetails ? [.noFrom, .noTo, .multiLeg] : []
        return find.issues.first { !hidden.contains($0) }
    }

    @ViewBuilder
    private var stateLine: some View {
        if find.state == .tracked {
            line(String(localized: "Tracking"), "checkmark.circle", FlyColor.onTime)
        } else if find.state == .inPassport {
            line(String(localized: "In your Air Time"), "checkmark.seal", FlyColor.onTime)
        } else if let status {
            statusLine(status)
        } else if find.confidence == .unsure {
            line(String(localized: "Check the details before adding"), "exclamationmark.circle", FlyColor.delayed)
        } else if find.confidence == .needsDetails {
            if prefill != nil {
                line(String(localized: "Needs details · tap to add"), "hand.tap", FlyColor.accent)
            } else {
                line(String(localized: "Not enough details to add"), "info.circle", FlyColor.muted)
            }
        }
    }

    @ViewBuilder
    private func statusLine(_ status: CalendarRowStatus) -> some View {
        switch status {
        case .searching: line(String(localized: "Looking it up…"), "magnifyingglass", FlyColor.muted)
        case .trackedNow: line(String(localized: "Tracking"), "checkmark.circle.fill", FlyColor.onTime)
        case .added: line(String(localized: "Added to Air Time"), "checkmark.seal.fill", FlyColor.onTime)
        case .inPassport: line(String(localized: "In your Air Time"), "checkmark.seal", FlyColor.onTime)
        case .pickOne: line(String(localized: "Pick one · tap to choose"), "hand.tap", FlyColor.accent)
        case .notFound: line(String(localized: "Not found for this date · tap to check"), "questionmark.circle", FlyColor.delayed)
        case .limit: line(String(localized: "Daily search limit reached. Try again tomorrow."), "clock", FlyColor.delayed)
        // Launch core A.9: lookups are paused on the server; the rows not checked wait. Never "limit", never Pro.
        case .budget: line(String(localized: "We couldn't check the rest right now. Try again later."), "pause.circle", FlyColor.muted)
        case .offline: line(String(localized: "You're offline. Try again."), "wifi.slash", FlyColor.delayed)
        case .failed: line(String(localized: "Couldn't check this one. Try again."), "exclamationmark.circle", FlyColor.cancelled)
        case .trackingLimit: line(String(localized: "You're tracking the most flights allowed. Stop tracking one first."), "exclamationmark.circle", FlyColor.cancelled)
        // Pro tiers: the free plan is full. Not an error: the accent colour (crew mode: the "stop tracking one" wording).
        case .needsPro:
            if upsellsHidden {
                line(String(localized: "You’ve used all 5 free flights this month. Try again next month."), "minus.circle", FlyColor.accent)
            } else {
                line(String(localized: "Monthly flight limit reached. Go Pro to track more."), "star.circle", FlyColor.accent)
            }
        case .failedPast: line(String(localized: "Couldn't add: check the airports"), "exclamationmark.circle", FlyColor.cancelled)
        }
    }

    private func line(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(FlyFont.sans(14, weight: .medium, relativeTo: .subheadline))
            .foregroundStyle(color)
            .contentTransition(.opacity)
    }
}

/// The parser's review notes (v1 wording).
func calendarIssueText(_ issue: CalendarReviewIssue) -> String {
    switch issue {
    case .noFrom: String(localized: "Departure airport not found: check it before adding.")
    case .noTo: String(localized: "Arrival airport not found: check it before adding.")
    case .sameAirport: String(localized: "The event names the same airport twice.")
    case .untimed: String(localized: "No departure time in the event.")
    case .conflict: String(localized: "The event mentions different routes.")
    case .multiLeg: String(localized: "This event covers several flights.")
    case .statedTimes: String(localized: "Times in the event are shown for checking only.")
    }
}

// MARK: - finish

/// "You're all set!": the counts, a Passport teaser that counts up, and where to go next. One success haptic; the
/// check scales in (300 ms) and the numbers count up (600 ms), both off with Reduce Motion.
private struct CalendarFinishView: View {
    let finish: CalendarFinish
    let openPassport: () -> Void
    let done: () -> Void
    let reviewRest: () -> Void
    /// Rows left because the free plan is full: "See Pro plans". Nil in crew mode (no Pro mentions).
    var openPaywall: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var celebrate = false
    @State private var countStart: Date?
    @State private var countDone = false

    private var counts: CalendarFinishCounts { finish.counts }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: counts.anything ? "checkmark.circle.fill" : "checkmark.circle")
                    .font(.system(size: 64))
                    .foregroundStyle(counts.anything ? FlyColor.onTime : FlyColor.muted)
                    .scaleEffect(appeared || reduceMotion ? 1 : 0.3)
                    .opacity(appeared || reduceMotion ? 1 : 0)
                    .accessibilityHidden(true)
                Text(counts.anything ? String(localized: "You're all set!") : String(localized: "Nothing new to add"))
                    .font(FlyFont.text(.largeTitle, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 8) {
                    if counts.tracked > 0 {
                        finishLine(String(localized: "Tracking \(counts.tracked) new flights"), "airplane", FlyColor.onTime)
                    }
                    if counts.added > 0 {
                        finishLine(String(localized: "\(counts.added) flights added to your Air Time"), "globe.asia.australia", FlyColor.onTime)
                    }
                    if counts.pick > 0 {
                        finishLine(String(localized: "\(counts.pick) flights need a quick pick"), "hand.tap", FlyColor.accent)
                    }
                    // Crew mode has no upsell: rows left by the free plan count as "not added yet".
                    let retry = counts.retry + (openPaywall == nil ? counts.needsPro : 0)
                    if retry > 0 {
                        finishLine(String(localized: "\(retry) flights couldn't be added yet"), "arrow.clockwise", FlyColor.delayed)
                    }
                }
                // Pro tiers: the free plan's limit is not an error. The existing notice in the accent colour.
                if counts.needsPro > 0, let openPaywall {
                    VStack(alignment: .leading, spacing: 8) {
                        InlineNotice(
                            title: String(localized: "\(counts.needsPro) flights not tracked yet"),
                            message: String(localized: "You’ve used all 5 free flights this month. Try next month or go Pro."),
                            systemImage: "star.circle",
                            color: FlyColor.accent
                        )
                        Button(String(localized: "See Pro plans"), action: openPaywall)
                            .hitTarget()
                    }
                    .flyCard(padding: 12)
                }
                if let teaser = finish.teaser {
                    teaserCard(teaser)
                        .transition(.opacity)
                }
                VStack(spacing: 12) {
                    Button(action: openPassport) {
                        Text(String(localized: "See my Air Time"))
                            .font(FlyFont.sans(17, weight: .medium, relativeTo: .headline))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 6))
                    .controlSize(.large)
                    .foregroundStyle(FlyColor.paper)
                    Button(action: done) {
                        Text(String(localized: "Done"))
                            .font(FlyFont.sans(17, weight: .medium, relativeTo: .headline))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: 6))
                    .controlSize(.large)
                    if counts.hasRest {
                        Button(String(localized: "Review the rest"), action: reviewRest)
                            .hitTarget()
                    }
                }
                .padding(.top, 8)
            }
            .padding(24)
            .motionAnimation(FlyMotion.standard, value: finish.teaser)
        }
        // The haptic is not motion: it plays with Reduce Motion too.
        .sensoryFeedback(.success, trigger: celebrate)
        .onAppear {
            if counts.anything { celebrate = true }
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.spring(duration: 0.3, bounce: 0.35)) { appeared = true }
            }
        }
        .onChange(of: finish.teaser) { _, teaser in
            if teaser != nil && countStart == nil { countStart = Date() }
        }
        .task(id: countStart) {
            guard countStart != nil else { return }
            try? await Task.sleep(for: .milliseconds(650))
            countDone = true
        }
    }

    private func finishLine(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label {
            Text(text).font(FlyFont.sans(17, relativeTo: .body))
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
    }

    private func teaserCard(_ teaser: CalendarPassportTeaser) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FlyCaption(text: String(localized: "Your Air Time"))
            if reduceMotion || countStart == nil || countDone {
                Text(teaserLine(teaser, fraction: 1))
                    .font(FlyFont.sans(20, weight: .medium, relativeTo: .title3))
                    .monospacedDigit()
            } else {
                // Counts up over 600 ms; then the static text above takes over.
                TimelineView(.animation) { context in
                    Text(teaserLine(teaser, fraction: countProgress(context.date)))
                        .font(FlyFont.sans(20, weight: .medium, relativeTo: .title3))
                        .monospacedDigit()
                }
                .accessibilityLabel(Text(teaserLine(teaser, fraction: 1)))
            }
        }
        .flyCard(padding: 14)
    }

    /// 0...1 over 600 ms, eased out.
    private func countProgress(_ now: Date) -> Double {
        guard let countStart else { return 1 }
        let t = min(1, max(0, now.timeIntervalSince(countStart) / 0.6))
        return 1 - pow(1 - t, 3)
    }

    /// "47 flights · 82,000 km · 19 airports"; numbers in the locale's grouping.
    private func teaserLine(_ teaser: CalendarPassportTeaser, fraction: Double) -> String {
        func part(_ value: Int) -> Int { Int((Double(value) * fraction).rounded()) }
        let flights = part(teaser.flights)
        let km = part(teaser.distanceKm)
        let airports = part(teaser.airports)
        return [
            String(localized: "\(flights) flights"),
            String(localized: "\(km) km"),
            String(localized: "\(airports) airports"),
        ].joined(separator: " · ")
    }
}

// MARK: - Flights screen: banner and one-time card

/// "New flight found: 6E 2341 on 12 Dec" with Track and Dismiss, or "3 new flights found in your calendar" with
/// Review and Dismiss (section 6.4). Placed under the Gmail card.
struct CalendarPickupBanner: View {
    @ObservedObject var center: CalendarImportCenter
    let openAdd: (AddFlightPrefill) -> Void
    let review: () -> Void
    let tracked: () -> Void
    /// The free plan is full: "See Pro plans". Nil in crew mode (no Pro mentions).
    var openPaywall: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "calendar.badge.plus")
                    .font(.system(size: 22))
                    .foregroundStyle(FlyColor.accent)
                    .accessibilityHidden(true)
                Text(title)
                    .font(FlyFont.sans(16, weight: .medium, relativeTo: .headline))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 16) {
                if center.bannerEntries.count == 1, let entry = center.bannerEntries.first {
                    Button {
                        Task {
                            if let prefill = await center.track(entry, upsellsHidden: openPaywall == nil) {
                                openAdd(prefill)
                            } else {
                                tracked()
                            }
                        }
                    } label: {
                        ZStack {
                            if center.trackingBannerId == entry.id {
                                ProgressView().tint(FlyColor.paper)
                            } else {
                                Text(String(localized: "Track"))
                            }
                        }
                        .frame(minWidth: 64)
                    }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(FlyColor.paper)
                    .disabled(center.trackingBannerId != nil)
                    .hitTarget()
                } else {
                    Button(String(localized: "Review"), action: review)
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(FlyColor.paper)
                        .hitTarget()
                }
                // The 44 pt frame sits on the label, so the whole of it is tappable on a borderless button.
                Button { center.dismiss(center.bannerEntries) } label: { Text(String(localized: "Dismiss")).hitTarget() }
                    .buttonStyle(.borderless)
                    .disabled(center.trackingBannerId != nil)
            }
            if let message = center.bannerMessage {
                Text(message)
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
                    .transition(.opacity)
                if center.bannerOffersPro, let openPaywall {
                    Button(String(localized: "See Pro plans"), action: openPaywall)
                        .font(FlyFont.sans(13, weight: .medium, relativeTo: .footnote))
                        .hitTarget()
                }
            }
        }
        .motionAnimation(FlyMotion.standard, value: center.bannerMessage)
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        if center.bannerEntries.count == 1, let entry = center.bannerEntries.first {
            return String(localized: "New flight found: \(entry.flight) on \(FlightTimeFormat.dayMonth(entry.date))")
        }
        return String(localized: "\(center.bannerEntries.count) new flights found in your calendar")
    }
}

/// The one-time "Find your flights in your calendar" card (section 7.1, there is no onboarding flow).
struct CalendarPromoCard: View {
    let find: () -> Void
    let notNow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "calendar.badge.clock")
                    .font(.system(size: 24))
                    .foregroundStyle(FlyColor.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Find your flights in your calendar"))
                        .font(FlyFont.text(.title2, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(String(localized: "One tap and we list the flights in your calendar, past and upcoming. Your calendar stays on your phone."))
                        .font(FlyFont.sans(14, relativeTo: .subheadline))
                        .foregroundStyle(FlyColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 16) {
                Button(action: find) {
                    Label(String(localized: "Find my flights"), systemImage: "calendar")
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(FlyColor.paper)
                .hitTarget()
                Button(action: notNow) { Text(String(localized: "Not now")).hitTarget() }
                    .buttonStyle(.borderless)
            }
        }
    }
}

// MARK: - Settings

/// Settings → "Calendar import" (section 7.6): auto-pickup, when it last looked, access, and Scan again.
struct CalendarImportSettingsSection: View {
    @ObservedObject var shell: AppShell
    @ObservedObject var center: CalendarImportCenter
    @Environment(\.openURL) private var openURL

    @State private var connectingBoth = false
    @State private var connectionMessage: String?

    var body: some View {
        Section {
            Toggle("Automatically add flights", isOn: Binding(
                get: { center.pickup.automaticTracking == true },
                set: { enabled in
                    connectionMessage = nil
                    center.setAutomatic(enabled)
                    guard enabled else { return }
                    connectingBoth = true
                    Task {
                        defer { connectingBoth = false }
                        let device = await center.requestAccess()
                        guard shell.hasAccount, center.pickup.automaticTracking == true else { return }
                        if AppConfig.isGoogleCalendarEnabled && center.googleEmail == nil {
                            if await center.connectGoogle() != .connected {
                                connectionMessage = String(localized: "Google Calendar isn’t connected. You can retry below.")
                            }
                        } else if !device {
                            connectionMessage = String(localized: "Allow full calendar access in Settings to start importing.")
                        }
                    }
                }
            ))
            .disabled(connectingBoth || center.googleBusy)
            Text("Matching flight numbers and dates are sent for lookup. Verified flights use your tracking allowance. Other matches stay available for review. Background checks depend on iOS.")
                .font(.footnote).foregroundStyle(.secondary)
            if let connectionMessage { Text(connectionMessage) }
            LabeledContent("Apple Calendar", value: center.hasAccess ? "Connected" : "Not connected")
            if !AppConfig.isGoogleCalendarEnabled {
                Text("Google Calendar is available through accounts synced to Apple Calendar.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            LabeledContent("Automatically imported", value: String(center.pickup.importedCount ?? 0))
            if center.pickup.automaticTracking == true, let issue = center.pickup.importIssue {
                switch issue {
                case .quota: Text("Your tracking limit is full. We’ll retry when a slot opens.")
                case .retry: Text("Some flights couldn’t be checked. We’ll retry automatically.")
                case .review: Text("Some flights need your review before tracking.")
                }
            }
            if center.hasAccess {
                Button("Manage or disconnect Apple Calendar") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            if center.pickup.automaticTracking != true {
                Toggle(isOn: Binding(get: { center.pickup.autoPickup }, set: { center.setAutoPickup($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Check my calendar for new flights"))
                        Text(String(localized: "Checks while FlightNudge is open. Includes Google calendars synced to Apple Calendar. Review new flights on the Flights screen."))
                            .font(FlyFont.sans(13, relativeTo: .footnote))
                            .foregroundStyle(FlyColor.muted)
                    }
                }
            }
            if center.hasSource {
                Button("Sync Now") {
                    Task {
                        let outcome = await center.appOpened(manual: true)
                        connectionMessage = outcome == .unreadable ? String(localized: "Calendar unavailable. Check your access and retry.") : nil
                    }
                }
                Text(lastChecked)
                    .font(FlyFont.sans(14, relativeTo: .subheadline))
                    .foregroundStyle(FlyColor.muted)
            }
            if !center.hasAccess {
                Text(String(localized: "Calendar access is off"))
                    .font(FlyFont.sans(14, relativeTo: .subheadline))
                    .foregroundStyle(FlyColor.muted)
                Button(String(localized: "Allow calendar access")) {
                    Task {
                        if center.authorization == .notDetermined {
                            _ = await center.requestAccess()
                        } else if let url = URL(string: UIApplication.openSettingsURLString) {
                            // iOS asks only once; after a refusal only Settings can change it.
                            openURL(url)
                        }
                    }
                }
                .hitTarget()
            }
            GoogleCalendarSettings(shell: shell, center: center)
            Button(String(localized: "Review calendar flights"), systemImage: "calendar") { shell.path.append(Route.calendarImport) }
                .hitTarget()
        } header: {
            Text(String(localized: "Automatic Flight Import"))
        }
        .onAppear { center.reload() }
    }

    private var lastChecked: String {
        guard let last = center.pickup.lastScanAt else { return String(localized: "Not checked yet") }
        let when = Date(timeIntervalSince1970: TimeInterval(last)).formatted(.relative(presentation: .named))
        return String(localized: "Last checked \(when)")
    }
}

// MARK: - Passport: "Added from your calendar"

/// The calendar legs in the logbook (section 7.7): the first 20, "Show all (N)", a "From calendar" chip, and
/// "Remove from Air Time" from the row's menu.
struct LogbookSection: View {
    let legs: [LogbookLeg]
    let remove: (LogbookLeg) -> Void
    @State private var showAll = false
    @State private var pendingRemoval: LogbookLeg?

    private static let firstRows = 20

    var body: some View {
        if !legs.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(String(localized: "Added from your calendar"))
                    .font(FlyFont.text(.title2, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                ForEach(showAll ? legs : Array(legs.prefix(Self.firstRows))) { leg in
                    row(leg)
                }
                if !showAll && legs.count > Self.firstRows {
                    Button(String(localized: "Show all (\(legs.count))")) { showAll = true }
                        .hitTarget()
                }
                Text(String(localized: "Distances are worked out from the airports. Times and delays are not known for these flights."))
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
            }
            .confirmationDialog(
                String(localized: "Remove this flight from your Air Time?"),
                isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
                titleVisibility: .visible,
                presenting: pendingRemoval
            ) { leg in
                Button(String(localized: "Remove"), role: .destructive) { remove(leg) }
                Button(String(localized: "Cancel"), role: .cancel) {}
            }
        }
    }

    private func row(_ leg: LogbookLeg) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: leg.title)
                    .font(FlyFont.sans(16, weight: .medium, relativeTo: .headline))
                HStack(spacing: 8) {
                    Text(verbatim: "\(FlightTimeFormat.fullDate(leg.date)) · \(leg.distanceKm.formatted()) km")
                        .font(FlyFont.sans(13, relativeTo: .footnote))
                        .foregroundStyle(FlyColor.muted)
                        .monospacedDigit()
                    Text(String(localized: "From calendar"))
                        .font(FlyFont.sans(11, weight: .medium, relativeTo: .caption2))
                        .foregroundStyle(FlyColor.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .overlay(Capsule().stroke(FlyColor.accentLine, lineWidth: 1))
                }
            }
            Spacer(minLength: 8)
            Menu {
                Button(String(localized: "Remove from Air Time"), systemImage: "trash", role: .destructive) { pendingRemoval = leg }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(FlyColor.muted)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(String(localized: "Remove from Air Time"))
        }
        .flyCard(padding: 12)
        .contextMenu {
            Button(String(localized: "Remove from Air Time"), systemImage: "trash", role: .destructive) { pendingRemoval = leg }
        }
    }
}

private struct ManualFlightButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(String(localized: "Add a flight by number"))
                .font(FlyFont.sans(17, weight: .semibold, relativeTo: .headline))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(FlyColor.primary)
        .foregroundStyle(FlyColor.paper)
    }
}
