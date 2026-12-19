import FlyTrackCore
import SwiftUI
import UIKit

// Settings in subcategories (docs/UI_LIVELY_SPEC.md 7.3): a profile header, six rows with an icon and a one-line
// summary, and the version. Every option that was in the long list is in exactly one subscreen, which reuses the
// existing section views. Summaries come from stores the screen already has (no extra network calls).

enum SettingsPage: Hashable {
    case account, alerts, imports, privacy, travel, appearance
}

struct SettingsScreen: View {
    @ObservedObject var shell: AppShell
    @State private var store: SettingsStoreBox?
    @State private var gmail: GmailImportStore?
    @State private var alertPrefs: AlertPrefsStore?
    @AppStorage(Appearance.storageKey) private var appearance = Appearance.system

    var body: some View {
        PaperScreen {
            List {
                if let store {
                    Section {
                        NavigationLink(value: SettingsPage.account) { profileHeader(store) }
                    }
                    .listRowBackground(FlyColor.paperRaised)
                    Section {
                        ForEach(pages, id: \.self) { page in
                            NavigationLink(value: page) {
                                SettingsRowLabel(
                                    title: settingsPageTitle(page), systemImage: settingsPageIcon(page),
                                    summary: summary(page, store), isProblem: isProblem(page, store)
                                )
                            }
                        }
                    }
                    .listRowBackground(FlyColor.paperRaised)
                    Section {
                        Text(String(localized: "FlightNudge · \(store.state.versionName)"))
                            .font(FlyFont.sans(13, relativeTo: .footnote))
                            .foregroundStyle(FlyColor.muted)
                            .frame(maxWidth: .infinity)
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
        .navigationTitle(String(localized: "Settings"))
        .navigationDestination(for: SettingsPage.self) { page in
            if let store {
                SettingsPageScreen(shell: shell, page: page, store: store, gmail: gmail, alertPrefs: alertPrefs)
                    // Pushed screens hide the tab bar (docs/AIR_TIME_SPEC.md 1.1).
                    .toolbarVisibility(.hidden, for: .tabBar)
            }
        }
        .task {
            if store == nil {
                let model = SettingsModel(
                    auth: shell.auth, profiles: shell.profiles, settings: shell.settings, alerts: shell.settings,
                    health: LiveHealth(), push: shell.push, clock: shell.clock,
                    googleConfigured: AppConfig.isGoogleConfigured, versionName: AppConfig.versionName,
                    pendingMerges: shell.pendingMergeStore
                )
                store = SettingsStoreBox(model: model)
            }
            if AppConfig.isGmailImportEnabled, gmail == nil { gmail = GmailImportStore(model: shell.gmailModel()) }
            if alertPrefs == nil {
                alertPrefs = AlertPrefsStore(model: AlertPrefsModel(repository: shell.alertPrefs, deviceTz: { TimeZone.current.identifier }))
            }
            await gmail?.refresh()
            await store?.load()
            await alertPrefs?.load()
        }
    }

    private let pages: [SettingsPage] = [.account, .alerts, .imports, .privacy, .travel, .appearance]

    /// Avatar (first letter of the email), the account line and a PRO capsule. Opens Account & plan.
    private func profileHeader(_ store: SettingsStoreBox) -> some View {
        let account = accountText(store.state.account)
        let initial: String? = switch store.state.account {
        case .google(let email?): email.first.map { String($0).uppercased() }
        case .apple(let email): appleDisplayEmail(email)?.first.map { String($0).uppercased() }
        default: nil
        }
        return HStack(spacing: 14) {
            ZStack {
                Circle().fill(FlyColor.highlight)
                if let initial {
                    Text(verbatim: initial).font(FlyFont.text(.title, weight: .bold)).foregroundStyle(FlyColor.ink)
                } else {
                    Image(systemName: "person.fill").font(.system(size: 20)).foregroundStyle(FlyColor.ink)
                }
            }
            .frame(width: 52, height: 52)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(account)
                    .font(FlyFont.sans(17, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlyColor.ink)
                    .lineLimit(2)
                Text(String(localized: "Account & plan"))
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
            }
            Spacer(minLength: 8)
            if shell.pro.state.isPro { ProCapsule() }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func summary(_ page: SettingsPage, _ store: SettingsStoreBox) -> String {
        switch page {
        case .account:
            let plan = accountSummary(isPro: shell.pro.state.isPro) == .pro ? String(localized: "Pro") : String(localized: "Free plan")
            return "\(accountText(store.state.account)) · \(plan)"
        case .alerts:
            let toggles = store.state.alerts
            let prefs = alertPrefs?.state.prefs
            let quietOn = alertPrefs?.state.available == true && prefs?.quietHoursEnabled == true
            let summary = alertsSummary(
                enabled: toggles.filter(\.enabled).count, total: toggles.count,
                quietFrom: quietOn ? prefs?.quietStart.pg : nil, quietUntil: quietOn ? prefs?.quietEnd.pg : nil,
                notificationsOff: store.state.health.authorization == .denied
            )
            switch summary {
            case .off:
                return String(localized: "Notifications are off")
            case .on(let enabled, let total, let quiet):
                let on = String(localized: "\(enabled) of \(total) on")
                guard let quiet else { return on }
                return "\(on) · \(String(localized: "Quiet \(quiet.from)–\(quiet.until)"))"
            }
        case .imports:
            let center = shell.calendarImport
            let sources = importsSummary(
                calendarAutoCheck: center.pickup.autoPickup && center.hasSource,
                gmailConnected: gmail?.state.email != nil,
                tripItConnected: false,
                emailForwarding: false
            )
            if sources.isEmpty { return String(localized: "Calendar, Gmail, TripIt and email") }
            return String(localized: "Connected: \(sources.map(importSourceName).formatted(.list(type: .and)))")
        case .privacy:
            return String(localized: "Flight sharing, Pro and Air Time")
        case .travel:
            return shell.p3.crewMode ? String(localized: "Crew mode on") : String(localized: "Crew mode and planes near me")
        case .appearance:
            return appearanceName(appearance)
        }
    }

    private func isProblem(_ page: SettingsPage, _ store: SettingsStoreBox) -> Bool {
        page == .alerts && store.state.health.authorization == .denied
    }
}

/// One Settings row: a 28 pt pearl icon tile, the title, a one-line summary and the system chevron (from the link).
struct SettingsRowLabel: View {
    var title: String
    var systemImage: String
    var summary: String?
    var isProblem = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(FlyColor.ink)
                .frame(width: 28, height: 28)
                .background(FlyColor.highlight, in: .rect(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(FlyFont.sans(17, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlyColor.ink)
                if let summary {
                    Text(summary)
                        .font(FlyFont.sans(13, relativeTo: .footnote))
                        .foregroundStyle(isProblem ? FlyColor.cancelled : FlyColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(minHeight: 56, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// "PRO" on pearl.
struct ProCapsule: View {
    var body: some View {
        Text(String(localized: "Pro"))
            .font(FlyFont.sans(11, weight: .semibold, relativeTo: .caption2))
            .foregroundStyle(FlyColor.ink)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(FlyColor.highlight, in: Capsule())
    }
}

func settingsPageTitle(_ page: SettingsPage) -> String {
    switch page {
    case .account: String(localized: "Account & plan")
    case .alerts: String(localized: "Alerts & notifications")
    case .imports: String(localized: "Imports & calendar")
    case .privacy: String(localized: "Sharing & privacy")
    case .travel: String(localized: "Travel tools")
    case .appearance: String(localized: "Appearance")
    }
}

private func settingsPageIcon(_ page: SettingsPage) -> String {
    switch page {
    case .account: "person.crop.circle"
    case .alerts: "bell.badge"
    case .imports: "tray.and.arrow.down"
    case .privacy: "person.2"
    case .travel: "airplane.circle"
    case .appearance: "circle.lefthalf.filled"
    }
}

private func importSourceName(_ source: ImportSource) -> String {
    switch source {
    case .calendar: String(localized: "Calendar")
    case .gmail: String(localized: "Gmail")
    case .tripIt: "TripIt"
    case .email: String(localized: "Email")
    }
}

private func appearanceName(_ appearance: Appearance) -> String {
    switch appearance {
    case .system: String(localized: "System")
    case .light: String(localized: "Light")
    case .dark: String(localized: "Dark")
    }
}

// MARK: - subscreens

struct SettingsPageScreen: View {
    @ObservedObject var shell: AppShell
    let page: SettingsPage
    var store: SettingsStoreBox
    var gmail: GmailImportStore?
    var alertPrefs: AlertPrefsStore?
    @State private var testAlertSending = false
    @State private var testAlertText: String?
    /// docs/UI_FRIENDLY_PASS.md 5: Sign out asks first (a guest loses their flights).
    @State private var confirmSignOut = false
    @AppStorage(Appearance.storageKey) private var appearance = Appearance.system

    var body: some View {
        PaperScreen {
            Form {
                switch page {
                case .account: account
                case .alerts: alerts
                case .imports: imports
                case .privacy: privacy
                case .travel: travel
                case .appearance: appearanceSections
                }
            }
            .scrollContentBackground(.hidden)
        }
        .navigationTitle(settingsPageTitle(page))
        .navigationBarTitleDisplayMode(.inline)
        // P4 section 2: an `flightnudge://tripit/...` link while the TripIt rows are on screen refreshes them in place.
        .onAppear {
            if page == .imports { shell.p4.settingsVisible = true }
            if page == .account { shell.saveAccount.reload() }
        }
        .onDisappear { if page == .imports { shell.p4.settingsVisible = false } }
        // The save flow linked, switched or merged: redraw the account line, the rows and Sign out.
        .onChange(of: shell.saveAccount.revision) { Task { await store.reloadAccount() } }
    }

    // MARK: Account & plan

    @ViewBuilder
    private var account: some View {
        Section(String(localized: "Account")) {
            VStack(alignment: .leading, spacing: 4) {
                Text(accountText(store.state.account))
                if case .anonymous = store.state.account {
                    settingsFootnote(String(localized: "You're a guest. Your flights stay only on this account. Save it so you don't lose them."))
                }
            }
            // docs/ACCOUNTS_RELEASE_SPEC.md A.8: guests save their account here; everyone sees a waiting merge.
            SaveAccountSettingsRows(
                store: shell.saveAccount,
                isGuest: isGuestAccount,
                now: shell.clock.now()
            )
            if let message = store.state.message { Text(settingsMessage(message)) }
            // Guests get no Sign out: their flights stay only on this account (A.8).
            if signOutAllowed(store.state.account) {
                Button(store.state.linking ? String(localized: "Signing out…") : String(localized: "Sign out")) { confirmSignOut = true }
                    .disabled(store.state.linking)
                    .hitTarget()
                    .confirmationDialog(String(localized: "Sign out?"), isPresented: $confirmSignOut, titleVisibility: .visible) {
                        Button(String(localized: "Sign out"), role: .destructive) {
                            Task {
                                // SettingsModel.signOut() forgets the merge ticket once the phone is off the account;
                                // the shared save store re-reads it.
                                await store.signOut()
                                shell.saveAccount.reload()
                                await shell.saveAccount.refreshAccount()
                                // The login screen replaces the tabs once the session is gone.
                                shell.session = await shell.auth.session()
                                await gmail?.refresh()
                            }
                        }
                        Button(String(localized: "Cancel"), role: .cancel) {}
                    } message: {
                        switch signOutWarning(store.state.account) {
                        case .guestLosesFlights:
                            Text(String(localized: "Guests can't sign out: your flights stay only on this account. Save it first."))
                        case .linkedKeepsFlights:
                            if pendingMergeVisible(store: shell.saveAccount.state.pendingMerge, now: shell.clock.now()) {
                                // The guest's flights are reachable only through the waiting merge ticket.
                                Text(String(localized: "Your flights stay in your account. Sign in again to see them. Flights from this phone that you haven't brought over yet will be lost."))
                            } else {
                                Text(String(localized: "Your flights stay in your account. Sign in again to see them."))
                            }
                        }
                    }
            }
            // Launch core B.5: for guests and signed-in accounts alike; not without a backend.
            if let userId = accountUserId {
                // The account ID is what a deletion request by email quotes (web: /delete-account/).
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Account ID"))
                    Text(verbatim: userId)
                        .font(.footnote)
                        .foregroundStyle(FlyColor.muted)
                        .textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
                Button(String(localized: "Delete account"), role: .destructive) { shell.path.append(Route.deleteAccount) }
                    .foregroundStyle(FlyColor.cancelled)
                    .hitTarget()
            }
        }
        .listRowBackground(FlyColor.paperRaised)
        ProSettingsSection(shell: shell)
            .listRowBackground(FlyColor.paperRaised)
        GiftSettingsSection(shell: shell)
            .listRowBackground(FlyColor.paperRaised)
    }

    /// The signed-in user's id (guest or Google); nil without a backend or a session.
    private var accountUserId: String? {
        switch store.state.account {
        case .anonymous, .apple, .google: return shell.currentUserId
        case .loading, .notConfigured, .signedOut: return nil
        }
    }

    /// A guest (not saved): the save buttons and the "can't sign out" note.
    private var isGuestAccount: Bool {
        if case .anonymous = store.state.account { return true }
        return false
    }

    // MARK: Alerts & notifications

    @ViewBuilder
    private var alerts: some View {
        Section(String(localized: "Notifications")) {
            if showsPushRow { Text(pushText(store.state.push)) }
            VStack(alignment: .leading, spacing: 4) {
                Text(healthText(store.state.health))
                if store.state.health.authorization == .authorized {
                    settingsFootnote(String(localized: "Time-Sensitive alerts let gate changes reach you even in Focus or Do Not Disturb."))
                }
            }
            Button(String(localized: "Open notification settings")) {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .hitTarget()
            Button(testAlertSending ? String(localized: "Sending…") : String(localized: "Send a test alert")) {
                Task {
                    testAlertSending = true
                    testAlertText = await TestAlert.send(client: shell.stack.client, push: shell.push)
                    testAlertSending = false
                }
            }
            .disabled(testAlertSending)
            .hitTarget()
            settingsFootnote(String(localized: "Sends one alert to this phone so you can check sound and banners."))
            if let testAlertText { Text(testAlertText) }
        }
        .listRowBackground(FlyColor.paperRaised)
        let sections = alertJourneySections(store.state.alerts)
        ForEach(sections) { section in
            Section {
                ForEach(section.toggles, id: \.group) { toggle in
                    AlertToggleRow(
                        toggle: toggle,
                        set: { value in Task { await store.setAlert(toggle.group, value) } },
                        openPaywall: shell.hidesUpsells ? nil : { shell.path.append(Route.paywall) }
                    )
                }
            } header: {
                VStack(alignment: .leading, spacing: 6) {
                    // The old section title stays as the intro, above the first journey.
                    if section.id == sections.first?.id {
                        Text(String(localized: "Alerts for new flights"))
                            .font(FlyFont.text(.footnote, weight: .semibold))
                            .textCase(nil)
                        Text(String(localized: "New flights start with these alerts. You can change them for one flight on its page."))
                            .font(FlyFont.sans(13, relativeTo: .footnote))
                            .textCase(nil)
                    }
                    Text(journeyTitle(section.journey))
                }
            }
            .listRowBackground(FlyColor.paperRaised)
        }
        if let alertPrefs { AlertPrefsSection(store: alertPrefs) }
    }

    /// "Push is not configured" is a developer note: DEBUG builds only.
    private var showsPushRow: Bool {
        #if DEBUG
        return true
        #else
        return store.state.push != .notConfigured
        #endif
    }

    // MARK: Imports & calendar

    @ViewBuilder
    private var imports: some View {
        // Calendar import v2 section 7.6: auto-pickup, access and Scan again.
        CalendarImportSettingsSection(shell: shell, center: shell.calendarImport)
            .listRowBackground(FlyColor.paperRaised)
        CalendarSettingsSection(shell: shell)
            .listRowBackground(FlyColor.paperRaised)
        if let gmail {
            GmailSettingsSection(store: gmail)
                .listRowBackground(FlyColor.paperRaised)
        }
        Section {
            ImportByEmailRow(shell: shell)
        }
        .listRowBackground(FlyColor.paperRaised)
        TripItSettingsSection(shell: shell)
            .listRowBackground(FlyColor.paperRaised)
        Section(String(localized: "Ticket reading")) {
            Toggle(String(localized: "Read tickets online"), isOn: Binding(
                get: { store.state.cloudConsent },
                set: { value in Task { await store.setConsent(value) } }
            ))
            .tint(FlyColor.primary)
            settingsFootnote(String(localized: "If your phone can't read a ticket, we send only the words from it (never the file) to find the flight number. Off until you turn it on."))
        }
        .listRowBackground(FlyColor.paperRaised)
    }

    // MARK: Friends & privacy

    @ViewBuilder
    private var privacy: some View {
        Section {
            FriendsSettingsRow(shell: shell)
        }
        .listRowBackground(FlyColor.paperRaised)
        SharingSettingsSection(shell: shell)
            .listRowBackground(FlyColor.paperRaised)
    }

    // MARK: Travel tools

    @ViewBuilder
    private var travel: some View {
        CrewModeSettingsSection(shell: shell)
            .listRowBackground(FlyColor.paperRaised)
        Section {
            PlanesNearMeRow(shell: shell)
        }
        .listRowBackground(FlyColor.paperRaised)
    }

    // MARK: Appearance

    @ViewBuilder
    private var appearanceSections: some View {
        Section(String(localized: "Appearance")) {
            Picker(String(localized: "Appearance"), selection: $appearance) {
                Text(String(localized: "System")).tag(Appearance.system)
                Text(String(localized: "Light")).tag(Appearance.light)
                Text(String(localized: "Dark")).tag(Appearance.dark)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            settingsFootnote(String(localized: "Light, dark, or follow your phone."))
        }
        .listRowBackground(FlyColor.paperRaised)
    }
}

/// One alert switch. A locked Pro alert keeps its switch off with a PRO capsule, and the row opens the paywall
/// (not in crew mode, which hides Pro offers). The baggage row says it always makes a sound (BELT_* are critical).
struct AlertToggleRow: View {
    var toggle: AlertToggle
    var set: (Bool) -> Void
    var openPaywall: (() -> Void)?

    var body: some View {
        if toggle.locked, let openPaywall {
            Button(action: openPaywall) {
                HStack {
                    label
                    Spacer(minLength: 8)
                    Toggle(alertTitle(toggle.group), isOn: .constant(false))
                        .labelsHidden()
                        .disabled(true)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hitTarget()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(alertTitle(toggle.group)), \(String(localized: "Pro"))"))
            .accessibilityHint(String(localized: "See Pro plans"))
        } else {
            Toggle(isOn: Binding(get: { toggle.enabled }, set: set)) { label }
                .tint(FlyColor.primary)
                .disabled(toggle.locked)
                .hitTarget()
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(alertTitle(toggle.group))
                    .font(FlyFont.sans(16, relativeTo: .body))
                    .foregroundStyle(toggle.locked ? FlyColor.muted : FlyColor.ink)
                if toggle.locked { ProCapsule() }
            }
            if toggle.group == .baggage, toggle.group.types.allSatisfy(\.critical) {
                Text(String(localized: "Always makes a sound"))
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
            }
        }
    }
}

func journeyTitle(_ journey: AlertJourney) -> String {
    switch journey {
    case .beforeYouFly: String(localized: "Before you fly")
    case .inTheAir: String(localized: "In the air")
    case .afterLanding: String(localized: "After landing")
    case .disruptions: String(localized: "Disruptions")
    case .pro: String(localized: "Pro")
    }
}

/// The one-line explanation under a Settings row whose meaning isn't obvious (docs/UI_FRIENDLY_PASS.md 8.1).
func settingsFootnote(_ text: String) -> some View {
    Text(text)
        .font(.footnote)
        .foregroundStyle(FlyColor.muted)
        .fixedSize(horizontal: false, vertical: true)
}
