import MapKit
import UserNotifications
import EventKit
import EventKitUI
import FlyTrackCore
import SwiftUI
import UIKit

// P2 wave 2 UI besides Friends: the detail screen's forecast and when-to-leave cards, "Add to calendar" and the
// share-with-friends switch; the email forwarding screen; the calendar subscription in Settings.

// MARK: - detail screen extras

/// Wave 2's "prepare" block on the detail screen: when to leave and the arrival forecast. The detail screen owns the
/// store (shared with the "Your trip" card, which has Add to calendar and the friends switch) and updates it.
struct FlightExtrasView: View {
    @ObservedObject var shell: AppShell
    var store: FlightExtrasStore?
    var showTeasers = true
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let store {
            VStack(alignment: .leading, spacing: 16) {
                switch store.leave {
                case .hidden, .locked where !showTeasers: EmptyView()
                case .locked: ProTeaserCard(caption: String(localized: "When to leave"), text: String(localized: "Pro tells you when to leave for the airport, with fog and rush hour counted, and reminds you when it's time to leave.")) { shell.path.append(Route.paywall) }
                case .ready(let card):
                    WhenToLeaveCardView(
                        card: card,
                        changeTravel: { minutes in Task { await store.setTravelMinutes(minutes) } },
                        open: { url in openURL(url) }
                    )
                }
                switch store.forecast {
                case .hidden, .locked where !showTeasers: EmptyView()
                case .locked: ProTeaserCard(caption: String(localized: "Arrival forecast"), text: String(localized: "Pro shows when this flight usually lands and how often it runs on time.")) { shell.path.append(Route.paywall) }
                case .ready(let model): ForecastCardView(model: model)
                }
            }
        }
    }
}

/// "Add to calendar" for the "Your trip" card: the system's event editor with the flight filled in.
struct AddToCalendarRow: View {
    var flight: Flight
    @State private var eventSheet: CalendarEventItem?

    var body: some View {
        Button {
            eventSheet = calendarEventSpec(flight).map(CalendarEventItem.init(spec:))
        } label: {
            TripRowLabel(title: String(localized: "Add to calendar"), systemImage: "calendar.badge.plus")
        }
        .buttonStyle(.plain)
        .sheet(item: $eventSheet) { item in
            EventEditSheet(spec: item.spec) { eventSheet = nil }
                .ignoresSafeArea()
        }
    }

    private func calendarEventSpec(_ flight: Flight) -> CalendarEventSpec? {
        let notes = String(localized: "\(flight.designator), \(flight.depIata) to \(flight.arrIata). Gate, delay and belt updates are live in FlightNudge.")
        return FlyTrackCore.calendarEvent(
            for: flight,
            terminalLocation: { name, terminal in String(localized: "\(name), Terminal \(terminal)") },
            notes: notes
        )
    }
}

/// "Share with family" with its explanation as the footnote, for the "Your trip" card.
struct FriendsCanSeeRow: View {
    var store: FlightExtrasStore

    var body: some View {
        if let share = store.share.share {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: Binding(
                    get: { share },
                    set: { value in Task { await store.setShare(value) } }
                )) {
                    Label(String(localized: "Share with family"), systemImage: "person.2")
                        .font(FlyFont.sans(16, relativeTo: .body))
                }
                .tint(FlyColor.primary)
                .disabled(store.share.isSaving)
                .hitTarget()
                Text(store.share.failed
                     ? String(localized: "That didn't save. Try again.")
                     : (share ? String(localized: "Your connections can see this flight and choose to get alerts.")
                              : String(localized: "This flight is hidden from your connections.")))
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(store.share.failed ? FlyColor.cancelled : FlyColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 8)
        }
    }
}

/// One full-width row of the "Your trip" card: icon, title, optional detail, chevron.
struct TripRowLabel: View {
    var title: String
    var systemImage: String
    var detail: String?
    var showsChevron = true

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 16))
                .foregroundStyle(FlyColor.ink)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(FlyFont.sans(16, relativeTo: .body))
                    .foregroundStyle(FlyColor.ink)
                if let detail {
                    Text(detail)
                        .font(FlyFont.sans(13, relativeTo: .footnote))
                        .foregroundStyle(FlyColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FlyColor.faint)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

/// One "Add to calendar" sheet.
private struct CalendarEventItem: Identifiable {
    let id = UUID()
    let spec: CalendarEventSpec
}

/// A Pro feature the user does not have on this flight: one line and the way to Pro.
private struct ProTeaserCard: View {
    var caption: String
    var text: String
    var openPaywall: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlyCaption(text: caption)
            Text(text).font(FlyFont.sans(15, relativeTo: .body))
            Button(String(localized: "See Pro plans"), action: openPaywall)
                .font(FlyFont.sans(14, weight: .semibold, relativeTo: .subheadline))
                .tint(FlyColor.primary)
                .hitTarget()
        }
        .flyCard()
    }
}

/// "Leave by 05:40" (contract section 5).
struct WhenToLeaveCardView: View {
    var card: WhenToLeaveCard
    var changeTravel: (Int) -> Void
    var open: (URL) -> Void

    var body: some View {
        let plan = card.plan
        VStack(alignment: .leading, spacing: 8) {
            FlyCaption(text: String(localized: "When to leave"))
            Text(String(localized: "Leave by \(plan.leaveByTime)"))
                .font(FlyFont.text(.title, weight: .bold))
                .foregroundStyle(FlyColor.accent)
            Text(String(localized: "\(plan.travelMinutes) min to reach \(card.depCity) airport, then \(plan.bufferMinutes) min there before the \(plan.departureTime) departure."))
                .font(FlyFont.sans(15, relativeTo: .body))
            if plan.fog {
                reason(String(localized: "Includes 30 min for fog or disruption at the airport."))
            }
            if plan.peak {
                reason(String(localized: "Includes 20 min for rush-hour traffic."))
            }
            if plan.international {
                reason(String(localized: "International: 3 hours at the airport."))
            }
            Stepper(
                String(localized: "Travel time: \(plan.travelMinutes) min"),
                value: Binding(get: { plan.travelMinutes }, set: changeTravel),
                in: LeaveRules.minTravelMin...LeaveRules.maxTravelMin,
                step: 5
            )
            .font(FlyFont.sans(15, relativeTo: .body))
            .hitTarget()
            Text(card.reminderAhead
                 ? String(localized: "We'll remind you when it's time to leave.")
                 : String(localized: "Times are at the departure airport."))
                .font(FlyFont.sans(13, relativeTo: .footnote))
                .foregroundStyle(FlyColor.muted)
            Menu {
                if let apple = card.appleMapsURL {
                    Button(String(localized: "Apple Maps")) { open(apple) }
                }
                if let google = card.googleMapsURL {
                    Button(String(localized: "Google Maps")) { open(google) }
                }
            } label: {
                Label(String(localized: "Get directions"), systemImage: "arrow.triangle.turn.up.right.diamond")
            }
            .hitTarget()
        }
        .flyCard()
    }

    private func reason(_ text: String) -> some View {
        Text(text).font(FlyFont.sans(13, relativeTo: .footnote)).foregroundStyle(FlyColor.muted)
    }
}

/// Arrival forecast and on-time history (contract section 4).
struct ForecastCardView: View {
    var model: ForecastCardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlyCaption(text: String(localized: "Arrival forecast"))
            if let p50 = model.p50Time {
                Text(String(localized: "Likely to land by \(p50)"))
                    .font(FlyFont.text(.title, weight: .bold))
                if let p80 = model.p80Time {
                    Text(String(localized: "Almost certainly by \(p80)"))
                        .font(FlyFont.sans(15, relativeTo: .body))
                }
                if let delta = model.p50VsScheduleMin {
                    Text(scheduleText(delta))
                        .font(FlyFont.sans(14, relativeTo: .subheadline))
                        .foregroundStyle(delta >= delayThresholdMinutes ? FlyColor.delayed : FlyColor.onTime)
                }
                Text(basisText)
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
            }
            if let history = model.history {
                if model.p50Time != nil { Divider().overlay(FlyColor.outlineVariant) }
                Text(String(localized: "Last \(history.windowDays) days, \(history.samples) flights"))
                    .font(FlyFont.sans(13, weight: .medium, relativeTo: .footnote))
                if let pct = history.onTimePct {
                    Text(String(localized: "On time \(pct)% of the time"))
                        .font(FlyFont.text(.title3, weight: .semibold))
                }
                if let dep = history.avgDepDelayMin, dep > 0 {
                    line(String(localized: "Leaves \(dep) min late on average"))
                }
                if let arr = history.medianArrDelayMin {
                    line(arr > 0 ? String(localized: "Usually lands \(arr) min late") : String(localized: "Usually lands on time"))
                }
                if history.cancelled > 0 {
                    line(String(localized: "\(history.cancelled) cancelled"))
                }
            }
        }
        .flyCard()
        .accessibilityElement(children: .combine)
    }

    private var basisText: String {
        let confidence: String = switch model.confidence ?? .low {
        case .high: String(localized: "high confidence")
        case .medium: String(localized: "medium confidence")
        case .low: String(localized: "low confidence")
        }
        if model.method == .history {
            return String(localized: "From past flights, \(confidence). Arrival airport time.")
        }
        return String(localized: "From the timetable only. Arrival airport time.")
    }

    private func scheduleText(_ delta: Int) -> String {
        if delta > 0 { return String(localized: "\(delta) min after schedule") }
        if delta < 0 { return String(localized: "\(-delta) min before schedule") }
        return String(localized: "On schedule")
    }

    private func line(_ text: String) -> some View {
        Text(text).font(FlyFont.sans(14, relativeTo: .subheadline))
    }
}

/// The system's new-event sheet with the flight filled in. EventKitUI runs it out of process, so adding one event
/// needs no calendar permission (iOS 17 and later); the user picks the calendar and saves.
struct EventEditSheet: UIViewControllerRepresentable {
    var spec: CalendarEventSpec
    var done: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let store = EKEventStore()
        let event = EKEvent(eventStore: store)
        event.title = spec.title
        event.startDate = spec.start
        event.endDate = spec.end
        event.location = spec.location
        event.notes = spec.notes
        event.timeZone = spec.timeZone.flatMap(TimeZone.init(identifier:))
        let controller = EKEventEditViewController()
        controller.eventStore = store
        controller.event = event
        controller.editViewDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: EKEventEditViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject {
        let done: () -> Void
        init(done: @escaping () -> Void) { self.done = done }
    }
}

extension EventEditSheet.Coordinator: @preconcurrency EKEventEditViewDelegate {
    func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
        done()
    }
}

@MainActor
@Observable
final class FlightExtrasStore {
    var forecast: ForecastCardState = .hidden
    var leave: WhenToLeaveState = .hidden
    var share = ShareWithFriendsState()
    /// The cached flight (tracked or not), for "Add to calendar".
    var flight: Flight?

    private let flightId: String
    private let flights: FlightRepository
    private let forecastModel: FlightForecastModel
    private let leaveModel: WhenToLeaveModel
    private let shareModel: ShareWithFriendsModel
    private var shareLoaded = false

    init(shell: AppShell, flightId: String) {
        self.flightId = flightId
        flights = shell.flights
        forecastModel = FlightForecastModel(flightId: flightId, source: shell.forecast)
        leaveModel = WhenToLeaveModel(
            flightId: flightId, travel: shell.travelTimes, scheduler: shell.leaveReminders,
            health: shell.airportHealth, clock: shell.clock
        )
        shareModel = ShareWithFriendsModel(flightId: flightId, repository: shell.friends)
        forecastModel.onChange = { [weak self] in self?.forecast = $0 }
        leaveModel.onChange = { [weak self] in self?.leave = $0 }
        shareModel.onChange = { [weak self] in self?.share = $0 }
    }

    func update(access: FlightProAccess?) async {
        let details = await flights.trackedFlight(flightId: flightId)
        let tracked = details.flatMap { $0.tracking.isArchived ? nil : $0.flight }
        let shown: Flight?
        if let details { shown = details.flight } else { shown = await flights.flight(id: flightId) }
        flight = shown
        await leaveModel.update(flight: tracked, pro: access.map(\.unlocked))
        await forecastModel.update(flight: shown)
        if tracked != nil, !shareLoaded {
            shareLoaded = true
            await shareModel.load()
        }
    }

    func setTravelMinutes(_ minutes: Int) async { await leaveModel.setTravelMinutes(minutes) }
    func setShare(_ value: Bool) async { await shareModel.set(value) }

    /// After a purchase the forecast is asked again on the next update.
    func proChanged() { forecastModel.invalidate() }
}

// MARK: - email forwarding (contract section 2; docs/LAUNCH_CORE_SPEC.md C.9)

/// The forwarding screen's state for SwiftUI.
@MainActor
@Observable
final class ForwardingStore {
    var load: ForwardingLoad
    var isRefreshing = false
    let model: ForwardingModel

    init(model: ForwardingModel) {
        self.model = model
        load = model.load
        model.onChange = { [weak self] in
            guard let self else { return }
            self.load = self.model.load
            self.isRefreshing = self.model.isRefreshing
        }
    }
}

/// What a row of "Recent imports" says (the table of C.9).
func forwardingOutcomeText(_ outcome: ForwardingOutcome) -> String {
    switch outcome {
    case .added(let flights): return String(localized: "\(flights) flights added")
    case .alreadyTracked: return String(localized: "Already in your flights")
    case .noFlights: return String(localized: "No flights found in this email")
    case .notPro: return String(localized: "Arrived while you weren't on Pro")
    case .trackingLimit: return String(localized: "Flight limit reached")
    case .tooLarge: return String(localized: "The email was too large")
    case .retry: return String(localized: "Couldn't check this one. Forward it again later.")
    }
}

private func forwardingOutcomeIcon(_ outcome: ForwardingOutcome) -> (name: String, color: Color) {
    switch outcome {
    case .added: return ("checkmark.circle.fill", FlyColor.onTime)
    case .alreadyTracked: return ("checkmark.circle", FlyColor.onTime)
    case .noFlights: return ("envelope.open", FlyColor.muted)
    case .notPro: return ("star.circle", FlyColor.accent)
    case .trackingLimit, .tooLarge: return ("exclamationmark.circle", FlyColor.delayed)
    case .retry: return ("arrow.clockwise", FlyColor.delayed)
    }
}

struct ForwardingScreen: View {
    @ObservedObject var shell: AppShell
    @State private var store: ForwardingStore?
    @State private var copied = false
    @State private var codeCopied = false
    @State private var shareText: ShareText?
    @State private var showsGmailSteps = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        let load = store?.load ?? .loading
        PaperScreen {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(String(localized: "Forward your booking emails"))
                        .font(FlyFont.text(.title, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(String(localized: "Send airline and travel-site confirmations to your own FlightNudge address. We find the flights and start tracking them, and tell you when they're added."))
                        .font(FlyFont.text(.body))
                        .fixedSize(horizontal: false, vertical: true)
                    if !shell.pro.state.isPro {
                        // Launch core C.9: free users keep the teaser; no address, no Gmail confirmation, no imports
                        // (as Android's Locked state). Forwarded mail is not read without Pro.
                        proTeaser
                        howItWorks
                    } else {
                        switch load {
                        case .loading:
                            addressSkeleton
                        case .ready(let status):
                            ready(status)
                        case .offline:
                            retry(String(localized: "You're offline. Your address will show when you're back online."))
                        case .notConfigured:
                            Text(String(localized: "This build has no server address."))
                        case .failed:
                            retry(String(localized: "Couldn't get your address."))
                        }
                    }
                    Text(String(localized: "We read each email only to find flights, and don't keep it. Emails over 5 MB are skipped."))
                        .font(FlyFont.text(.footnote))
                        .foregroundStyle(FlyColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(20)
            }
            .pullToRefresh { await store?.model.reload() }
        }
        .navigationTitle(String(localized: "Import by email"))
        .toolbar {
            if shell.pro.state.isPro {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "Refresh"), systemImage: "arrow.clockwise") {
                        Task { await store?.model.reload() }
                    }
                    .disabled(store?.isRefreshing == true || load == .loading)
                }
            }
        }
        .sheet(item: $shareText) { item in TextShareSheet(text: item.text).ignoresSafeArea() }
        .task {
            if store == nil { store = ForwardingStore(model: ForwardingModel(source: shell.forwarding)) }
            await store?.model.reload()
        }
    }

    // MARK: sections

    @ViewBuilder
    private func ready(_ status: ForwardingStatus) -> some View {
        addressCard(status.address)
        // A server without `my_forwarding_status` only gave the address: no confirmation, no recent imports.
        if status.detailsAvailable, let confirmation = status.confirmation {
            confirmationCard(confirmation)
        }
        gmailSteps
        howItWorks
        if status.detailsAvailable { recentImports(status.imports) }
    }

    /// The free user's teaser: what Pro adds here, and the way to the plans (hidden in crew mode, P3 B12).
    private var proTeaser: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Email import is part of FlightNudge Pro. Emails forwarded without Pro are not read."))
                .font(FlyFont.text(.subheadline))
                .fixedSize(horizontal: false, vertical: true)
            if !shell.p3.crewMode {
                Button(String(localized: "See Pro plans")) { shell.path.append(Route.paywall) }
                    .hitTarget()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(FlyColor.accentLine, lineWidth: 1))
    }

    /// The address, wrapping, with Copy and Share side by side.
    private func addressCard(_ address: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            FlyCaption(text: String(localized: "Your forwarding address"))
            Text(verbatim: address)
                .font(FlyFont.text(.body, weight: .medium).monospacedDigit())
                .foregroundStyle(FlyColor.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(String(localized: "Your forwarding address, \(address)"))
            HStack(spacing: 12) {
                Button {
                    UIPasteboard.general.string = address
                    copied = true
                } label: {
                    Label(copied ? String(localized: "Copied") : String(localized: "Copy address"),
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                        .labelStyle(.iconOnly)
                        .hitTarget()
                }
                .buttonStyle(.borderless)
                Button { shareText = ShareText(text: address) } label: {
                    Label("Share address", systemImage: "square.and.arrow.up")
                        .labelStyle(.iconOnly)
                        .hitTarget()
                }
                .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .flyCard()
    }

    private var addressSkeleton: some View {
        RoundedRectangle(cornerRadius: 14)
            .fill(FlyColor.paperSunken)
            .frame(height: 132)
            .shimmering()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Loading…"))
    }

    /// Gmail asked to forward to this address and waits for the user: the code, the link and "I've confirmed".
    private func confirmationCard(_ confirmation: ForwardingConfirmation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "Gmail is waiting for you to confirm"))
                .font(FlyFont.text(.headline))
                .foregroundStyle(FlyColor.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: confirmationBody(confirmation))
                .font(FlyFont.text(.subheadline))
                .foregroundStyle(FlyColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let code = confirmation.code {
                VStack(alignment: .leading, spacing: 2) {
                    FlyCaption(text: String(localized: "Confirmation code"))
                    Text(verbatim: code)
                        .numeralFont(30)
                        .foregroundStyle(FlyColor.ink)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        // Read digit by digit, not as one large number.
                        .accessibilityLabel(code.map { String($0) }.joined(separator: " "))
                }
                Button(codeCopied ? String(localized: "Code copied") : String(localized: "Copy code")) {
                    UIPasteboard.general.string = code
                    codeCopied = true
                }
                .buttonStyle(.bordered)
                .hitTarget()
            }
            // Only Google's own two mail hosts are ever opened.
            if confirmation.canOpenLink, let url = URL(string: confirmation.link) {
                Button {
                    openURL(url)
                } label: {
                    Text(String(localized: "Confirm in Gmail"))
                        .font(FlyFont.text(.headline))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .foregroundStyle(FlyColor.paper)
            }
            Button(String(localized: "I've confirmed")) {
                Task { await store?.model.dismissConfirmation() }
            }
            .font(FlyFont.text(.subheadline, weight: .semibold))
            .hitTarget()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FlyColor.paperRaised, in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(FlyColor.accentLine, lineWidth: 1))
    }

    private func confirmationBody(_ confirmation: ForwardingConfirmation) -> String {
        if let account = confirmation.account {
            return String(localized: "Gmail wants to forward mail from \(account). Open the link to confirm, or enter this code in Gmail settings.")
        }
        return String(localized: "Gmail wants to forward mail to FlightNudge. Open the link to confirm, or enter this code in Gmail settings.")
    }

    /// The five steps of Gmail's automatic forwarding, closed until asked for.
    private var gmailSteps: some View {
        DisclosureGroup(isExpanded: $showsGmailSteps) {
            VStack(alignment: .leading, spacing: 10) {
                step(1, String(localized: "On a computer, open Gmail settings and choose \"Forwarding and POP/IMAP\"."))
                step(2, String(localized: "Choose \"Add a forwarding address\" and paste your FlightNudge address."))
                step(3, String(localized: "Gmail sends a confirmation to FlightNudge. Come back to this screen and tap Confirm in Gmail."))
                step(4, String(localized: "In Gmail, create a filter for your booking emails, for example mail with \"itinerary\" or \"e-ticket\" in the subject."))
                step(5, String(localized: "In the filter, choose \"Forward it to\" and pick your FlightNudge address."))
            }
            .padding(.top, 8)
        } label: {
            Text(String(localized: "Forward automatically from Gmail"))
                .font(FlyFont.text(.headline))
                .foregroundStyle(FlyColor.ink)
                .multilineTextAlignment(.leading)
                .frame(minHeight: 44, alignment: .leading)
        }
        .tint(FlyColor.muted)
        .flyCard()
    }

    private var howItWorks: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlyCaption(text: String(localized: "How it works"))
            step(1, String(localized: "Open a booking confirmation from your airline or travel site in your email app."))
            step(2, String(localized: "Forward it to your address above. PDF tickets work too."))
            step(3, String(localized: "In a minute, the flights appear in FlightNudge with alerts turned on."))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .flyCard()
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "\(number).")
                .font(FlyFont.text(.subheadline, weight: .semibold))
                .foregroundStyle(FlyColor.muted)
                .monospacedDigit()
            Text(verbatim: text)
                .font(FlyFont.text(.subheadline))
                .foregroundStyle(FlyColor.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// Up to ten forwarded emails and what became of each.
    private func recentImports(_ imports: [ForwardingImport]) -> some View {
        let now = shell.clock.now()
        return VStack(alignment: .leading, spacing: 10) {
            FlyCaption(text: String(localized: "Recent imports"))
            if imports.isEmpty {
                Text(String(localized: "Nothing forwarded yet."))
                    .font(FlyFont.text(.subheadline))
                    .foregroundStyle(FlyColor.muted)
            } else {
                ForEach(imports) { row in
                    let outcome = row.outcome
                    let icon = forwardingOutcomeIcon(outcome)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: icon.name)
                            .font(.system(size: 15))
                            .foregroundStyle(icon.color)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: forwardingOutcomeText(outcome))
                                .font(FlyFont.text(.subheadline, weight: .medium))
                                .foregroundStyle(FlyColor.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            let detail = importDetail(row, now: now)
                            if !detail.isEmpty {
                                Text(verbatim: detail)
                                    .font(FlyFont.text(.footnote))
                                    .foregroundStyle(FlyColor.muted)
                                    .monospacedDigit()
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .flyCard()
    }

    /// "goindigo.in · 4 min ago".
    private func importDetail(_ row: ForwardingImport, now: Date) -> String {
        var parts: [String] = []
        if let domain = row.fromDomain { parts.append(domain) }
        if let received = row.receivedAt {
            // A clock a little behind the server never reads as "in 1 min".
            parts.append(relative(relativeTime(target: min(received, now), now: now)))
        }
        return parts.joined(separator: " · ")
    }

    private func retry(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text).font(FlyFont.text(.subheadline))
            Button(String(localized: "Try again")) { Task { await store?.model.reload() } }
                .hitTarget()
        }
    }
}

// MARK: - calendar subscription in Settings (contract section 3)

struct CalendarSettingsSection: View {
    @ObservedObject var shell: AppShell
    @State private var load: LinkLoad?
    @State private var confirmReset = false
    @State private var copied = false
    @State private var busy = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Button(String(localized: "Subscribe in Apple Calendar")) {
                Task { if let url = await feed().flatMap({ webcalURL(feedURL: $0) }) { openURL(url) } }
            }
            .hitTarget()
            Button(String(localized: "Subscribe in Google Calendar")) {
                Task { if let url = await feed().flatMap({ googleCalendarSubscribeURL(feedURL: $0) }) { openURL(url) } }
            }
            .hitTarget()
            Button(copied ? String(localized: "Link copied") : String(localized: "Copy calendar link")) {
                Task {
                    if let url = await feed() {
                        UIPasteboard.general.string = url
                        copied = true
                    }
                }
            }
            .hitTarget()
            Button(String(localized: "Reset calendar link"), role: .destructive) { confirmReset = true }
                .foregroundStyle(FlyColor.cancelled)
                .hitTarget()
            if busy { ProgressView() }
            if let load, let problem = problemText(load) {
                Text(problem).font(FlyFont.sans(13, relativeTo: .footnote)).foregroundStyle(FlyColor.cancelled)
            }
        } header: {
            Text(String(localized: "Calendar"))
        } footer: {
            Text(String(localized: "Your tracked flights appear in your calendar and update every hour. Anyone with the link can see them, so reset it if you shared it by mistake."))
        }
        .disabled(busy)
        .confirmationDialog(String(localized: "Reset calendar link?"), isPresented: $confirmReset, titleVisibility: .visible) {
            Button(String(localized: "Reset link"), role: .destructive) { Task { await rotate() } }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "Calendars subscribed to the old link stop updating. Subscribe again with the new one."))
        }
    }

    /// The feed URL, asked once per Settings visit.
    private func feed() async -> String? {
        if case .ready(let url) = load { return url }
        busy = true
        defer { busy = false }
        load = linkLoad(await shell.calendarFeed.feedURL())
        if case .ready(let url) = load { return url }
        return nil
    }

    private func rotate() async {
        busy = true
        defer { busy = false }
        let result = linkLoad(await shell.calendarFeed.rotate())
        if case .ready = result { copied = false }
        load = result
    }

    private func problemText(_ load: LinkLoad) -> String? {
        switch load {
        case .offline: String(localized: "You're offline. Try again when you're connected.")
        case .failed: String(localized: "Couldn't get your calendar link. Try again.")
        case .notConfigured: String(localized: "This build has no server address.")
        case .loading, .ready: nil
        }
    }
}

/// Settings → Imports & calendar: "Import by email" (split from the old "Friends and import").
struct ImportByEmailRow: View {
    @ObservedObject var shell: AppShell

    var body: some View {
        Button(String(localized: "Import by email"), systemImage: "envelope") { shell.path.append(Route.forwarding) }
            .hitTarget()
    }
}

/// Settings → Friends & privacy: "Family flights".
struct FriendsSettingsRow: View {
    @ObservedObject var shell: AppShell

    var body: some View {
        Button(String(localized: "Family flights"), systemImage: "person.2") { shell.path.append(Route.friends) }
            .hitTarget()
    }
}

struct AirportCabRow: View {
    @ObservedObject var shell: AppShell
    let id: String
    @State private var scheduled = false
    @State private var busy = false
    @State private var message: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Airport cab").font(FlyFont.text(.headline))
            Button(scheduled ? "Cancel cab reminder" : "Remind me to book a cab", systemImage: "bell") {
                if scheduled {
                    Task {
                        await AirportCab.cancel(id)
                        scheduled = false
                        message = nil
                    }
                } else { Task { await enable() } }
            }
            .disabled(busy)
            if busy { ProgressView("Estimating your drive…") }
            if let message { Text(message).font(FlyFont.text(.footnote)) }
            Button("Open Uber", systemImage: "arrow.up.right") {
                Task {
                    guard let flight = await shell.flights.trackedFlight(flightId: id)?.flight else {
                        message = "Airport location is unavailable."
                        return
                    }
                    await shell.openCab(for: flight)
                }
            }
        }
        .buttonStyle(.borderless)
        .frame(maxWidth: .infinity, alignment: .leading)
        .flyCard(padding: 16)
        .task(id: id) {
            let request = await AirportCab.pending(id)
            scheduled = request != nil
            message = nil
            // The trigger keeps only an interval, so the time comes from the stored leave time.
            if let leave = request?.content.userInfo["leave"] as? Double {
                let time = max(Date(), Date(timeIntervalSince1970: leave).addingTimeInterval(-airportCabBookingLead))
                message = "Reminder set for \(time.formatted(date: .abbreviated, time: .shortened))."
            }
        }
    }

    private func enable() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        guard let flight = await shell.flights.trackedFlight(flightId: id)?.flight,
              let airport = flight.depAirport, airportUberURL(airport) != nil else {
            message = "Airport location is unavailable."
            return
        }
        guard case .located(let fix) = await shell.p4.location.requestCoarseLocation() else {
            message = "Allow location access while using FlightNudge to estimate the drive."
            return
        }
        let request = MKDirections.Request()
        request.transportType = .automobile
        request.source = MKMapItem(location: CLLocation(latitude: fix.lat, longitude: fix.lon), address: nil)
        let dropoff = await AirportCab.terminalDropoff(flight) ?? GeoPoint(lat: airport.lat, lon: airport.lon)
        request.destination = MKMapItem(location: CLLocation(latitude: dropoff.lat, longitude: dropoff.lon), address: nil)
        if let departure = flight.bestDeparture, departure.timeIntervalSinceNow > 3 * 3600 {
            request.arrivalDate = departure.addingTimeInterval(-3 * 3600)
        }
        do {
            let eta = try await MKDirections(request: request).calculateETA()
            guard try await AirportCab.center.requestAuthorization(options: [.alert, .sound]) else {
                message = "Enable FlightNudge notifications in Settings for the cab reminder."
                return
            }
            guard shell.hasAccount, let current = await shell.flights.trackedFlight(flightId: id)?.flight else { return }
            let time = try await AirportCab.schedule(current, drive: eta.expectedTravelTime)
            scheduled = time.timeIntervalSinceNow > 1
            let leave = current.bestDeparture.map { AirportCab.leaveTime(current, departure: $0, drive: eta.expectedTravelTime) }
            message = "Estimated drive: \(Int(ceil(eta.expectedTravelTime / 60))) min. Leave by \(leave.map { FlightTimeFormat.time($0, tz: current.depTz) } ?? "–"). Reminder: \(time.formatted(date: .abbreviated, time: .shortened))."
        } catch AirportCab.CabError.unavailable {
            message = "It's already past the time to leave for this flight."
        } catch {
            message = "Couldn’t set a reminder. Check your connection and try again."
        }
    }
}
