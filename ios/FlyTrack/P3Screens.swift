import FlyTrackCore
import SwiftUI
import UIKit

// P3 screens of the search / social area: friend Passport compare (B10), crew mode and Passport
// sharing in Settings (B12, B10), family sharing (B13).

// MARK: - stores

@MainActor
@Observable
final class FriendCompareStore {
    var state: FriendCompareState
    let model: FriendCompareModel
    init(model: FriendCompareModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }
}

@MainActor
@Observable
final class ProfileFlagsStore {
    var state: ProfileFlagsState
    let model: ProfileFlagsModel
    init(model: ProfileFlagsModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }
}

@MainActor
@Observable
final class FamilyStore {
    var state: FamilyState
    let model: FamilyModel
    init(model: FamilyModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }
}

// The A3 calendar import screen moved to CalendarImportScreens.swift (calendar import v2).

// MARK: - B10 friend Passport compare

struct FriendCompareScreen: View {
    @ObservedObject var shell: AppShell
    let friendId: String
    let friendName: String?
    @State private var store: FriendCompareStore?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PaperScreen {
            ScrollView {
                if let store {
                    VStack(alignment: .leading, spacing: 20) {
                        Picker(String(localized: "Period"), selection: Binding(
                            get: { store.state.tab },
                            set: { tab in Task { await store.model.select(tab) } }
                        )) {
                            Text(String(localized: "Overview")).tag(PassportTab.overview)
                            Text(String(localized: "This year")).tag(PassportTab.year)
                        }
                        .pickerStyle(.segmented)
                        content(store.state)
                    }
                    .padding(16)
                }
            }
            .pullToRefresh { await store?.model.load() }
        }
        .navigationTitle(String(localized: "You vs \(name(store?.state.displayName ?? friendName))"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if store == nil {
                let model = FriendCompareModel(
                    friendId: friendId, friendName: friendName, mine: shell.passport, friends: shell.p3.friendPassports, clock: shell.clock
                )
                store = FriendCompareStore(model: model)
                await model.load()
            }
        }
    }

    private func name(_ value: String?) -> String {
        value ?? String(localized: "Your connection")
    }

    @ViewBuilder
    private func content(_ state: FriendCompareState) -> some View {
        if state.isLoading && state.rows.isEmpty {
            ProgressView(String(localized: "Loading…")).frame(maxWidth: .infinity)
        } else if let problem = state.problem, state.rows.isEmpty {
            // What happened, what to do, one button (docs/UI_FRIENDLY_PASS.md 6).
            if problem == .notShared {
                FlyStateView(
                    title: String(localized: "Can't compare Air Time"),
                    message: problemText(problem, friend: name(state.displayName)),
                    systemImage: "lock",
                    actionTitle: String(localized: "Back to family flights"),
                    action: { dismiss() }
                )
            } else {
                FlyStateView(
                    title: String(localized: "Couldn't load the comparison"),
                    message: problemText(problem, friend: name(state.displayName)),
                    systemImage: problem == .offline ? "wifi.slash" : "exclamationmark.triangle",
                    actionTitle: String(localized: "Try again"),
                    action: { Task { await store?.model.load() } }
                )
            }
        } else {
            HStack {
                Text(String(localized: "You")).font(FlyFont.text(.title2, weight: .semibold))
                Spacer()
                Text(verbatim: name(state.displayName)).font(FlyFont.text(.title2, weight: .semibold)).foregroundStyle(FlyColor.accent)
            }
            ForEach(state.rows, id: \.kind) { row in
                CompareRowView(row: row, label: rowLabel(row.kind), unit: row.kind == .distanceKm || row.kind == .longestKm ? "km" : nil)
            }
            if !state.sharedCountries.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Countries you have both flown to"))
                        .font(FlyFont.sans(11, weight: .medium, relativeTo: .caption2)).foregroundStyle(FlyColor.muted)
                    Text(verbatim: state.sharedCountries.map(countryName).joined(separator: ", "))
                        .font(FlyFont.sans(15, relativeTo: .body))
                }
            }
            if let mine = state.mine, let friend = state.friend {
                HStack(alignment: .top) {
                    airlines(String(localized: "Your airlines"), mine.side.airlines)
                    Spacer()
                    airlines(String(localized: "Their airlines"), friend.side.airlines)
                }
            }
            if state.limited {
                Text(String(localized: "Showing the last 12 months. FlightNudge Pro compares all time."))
                    .font(FlyFont.sans(13, relativeTo: .footnote)).foregroundStyle(FlyColor.muted)
            }
        }
    }

    private func airlines(_ title: String, _ list: [CountedAirline]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(FlyFont.sans(11, weight: .medium, relativeTo: .caption2)).foregroundStyle(FlyColor.muted)
            if list.isEmpty { Text(verbatim: "–") }
            ForEach(list, id: \.carrier) { airline in
                Text(verbatim: "\(airline.name ?? airline.carrier) · \(airline.count)").font(FlyFont.sans(14, relativeTo: .subheadline))
            }
        }
    }

    private func countryName(_ code: String) -> String {
        Locale.current.localizedString(forRegionCode: code) ?? code
    }

    private func rowLabel(_ kind: CompareKind) -> String {
        switch kind {
        case .flights: String(localized: "Flights")
        case .distanceKm: String(localized: "Distance")
        case .airports: String(localized: "Airports")
        case .countries: String(localized: "Countries")
        case .longestKm: String(localized: "Longest flight")
        }
    }

    private func problemText(_ problem: FriendCompareProblem, friend: String) -> String {
        switch problem {
        case .notShared: String(localized: "\(friend) doesn't share their Air Time.")
        case .offline: FlyStateText.offline
        case .notConfigured: String(localized: "Backend not configured.")
        case .failed: FlyStateText.error
        }
    }
}

private struct CompareRowView: View {
    let row: CompareRow
    let label: String
    let unit: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(FlyFont.sans(11, weight: .medium, relativeTo: .caption2)).foregroundStyle(FlyColor.muted)
            HStack(spacing: 12) {
                bar(row.mineFraction, color: FlyColor.primary, value: row.mine, leading: true)
                bar(row.friendFraction, color: FlyColor.accentLine, value: row.friend, leading: false)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(label): \(text(row.mine)) / \(text(row.friend))"))
    }

    private func text(_ value: Int) -> String {
        unit.map { "\(value.formatted()) \($0)" } ?? value.formatted()
    }

    private func bar(_ fraction: Double, color: Color, value: Int, leading: Bool) -> some View {
        VStack(alignment: leading ? .leading : .trailing, spacing: 2) {
            Text(verbatim: text(value)).numeralFont(20).lineLimit(1).minimumScaleFactor(0.6)
            GeometryReader { proxy in
                ZStack(alignment: leading ? .leading : .trailing) {
                    Capsule().fill(FlyColor.outlineVariant)
                    Capsule().fill(color).frame(width: max(fraction > 0 ? 4 : 0, proxy.size.width * fraction))
                }
            }
            .frame(height: 8)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Settings: crew mode (Travel tools), Passport sharing and family (Friends & privacy)

/// Settings → Travel tools: crew mode with its explanation (docs/UI_LIVELY_SPEC.md 7.3; split from the old
/// "Travel and sharing" section).
struct CrewModeSettingsSection: View {
    @ObservedObject var shell: AppShell
    @State private var store: ProfileFlagsStore?

    var body: some View {
        Section {
            if let store {
                Toggle(isOn: Binding(get: { store.state.flags.crewMode }, set: { on in Task { await store.model.setCrewMode(on) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Crew mode"))
                        Text(String(localized: "For pilots and cabin crew: check-in, boarding and when-to-leave alerts are muted, Pro offers are hidden, and times are counted gate to gate (block time)."))
                            .font(FlyFont.sans(13, relativeTo: .footnote)).foregroundStyle(FlyColor.muted)
                    }
                }
                .tint(FlyColor.primary)
                .disabled(store.state.saving)
                if let problem = store.state.problem {
                    Text(flagsProblemText(problem)).foregroundStyle(FlyColor.cancelled)
                }
            } else {
                ProgressView()
            }
        }
        .task {
            if store == nil {
                let model = ProfileFlagsModel(repository: shell.p3.profileFlags)
                store = ProfileFlagsStore(model: model)
                await model.load()
            }
        }
    }
}

/// Settings → Friends & privacy: comparing Passports and family sharing (split from "Travel and sharing").
struct SharingSettingsSection: View {
    @ObservedObject var shell: AppShell
    @State private var store: ProfileFlagsStore?

    var body: some View {
        Section {
            if let store {
                Toggle(isOn: Binding(get: { store.state.flags.sharePassportWithFriends }, set: { on in Task { await store.model.setSharePassport(on) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Let my connections compare Air Time"))
                        Text(String(localized: "Your totals only: flights, distance, airports, countries and top airlines."))
                            .font(FlyFont.sans(13, relativeTo: .footnote)).foregroundStyle(FlyColor.muted)
                    }
                }
                .tint(FlyColor.primary)
                .disabled(store.state.saving)
                if let problem = store.state.problem {
                    Text(flagsProblemText(problem)).foregroundStyle(FlyColor.cancelled)
                }
            }
            Button(String(localized: "Pro family plan"), systemImage: "person.3") { shell.path.append(Route.family(nil)) }
                .hitTarget()
        }
        .task {
            if store == nil {
                let model = ProfileFlagsModel(repository: shell.p3.profileFlags)
                store = ProfileFlagsStore(model: model)
                await model.load()
            }
        }
    }
}

private func flagsProblemText(_ problem: ProfileFlagsProblem) -> String {
    switch problem {
    case .offline: String(localized: "You're offline. The setting was not changed.")
    case .notConfigured: String(localized: "Backend not configured.")
    case .failed: String(localized: "The setting could not be saved. Try again.")
    }
}

// MARK: - B13 family sharing

struct FamilyScreen: View {
    @ObservedObject var shell: AppShell
    let prefillCode: String?
    @State private var store: FamilyStore?
    @State private var removing: FamilyMember?
    @State private var confirmLeave = false
    @State private var shareText: FamilyShareText?

    var body: some View {
        PaperScreen {
            List {
                if let store { content(store) }
            }
            .scrollContentBackground(.hidden)
            .pullToRefresh { await store?.model.load() }
        }
        .navigationTitle(String(localized: "Pro family plan"))
        .task {
            if store == nil {
                let pro = shell.pro
                let p3 = shell.p3
                let model = FamilyModel(repository: shell.p3.family, prefillCode: prefillCode) {
                    // The family grant first: Pro is resolved from it.
                    await p3.refresh()
                    await pro.reload()
                }
                store = FamilyStore(model: model)
                await model.load()
            }
        }
        .onChange(of: store?.state.newInvite) { _, code in
            if let code {
                shareText = FamilyShareText(text: familyInviteMessage(code))
                store?.model.inviteShared()
            }
        }
        .sheet(item: $shareText) { item in FamilyActivitySheet(text: item.text) }
        .confirmationDialog(String(localized: "Remove from your family?"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible) {
            Button(String(localized: "Remove"), role: .destructive) {
                if let member = removing { Task { await store?.model.remove(member.userId) } }
                removing = nil
            }
        } message: {
            Text(String(localized: "They lose the Pro they get through your family."))
        }
        .confirmationDialog(String(localized: "Leave the family?"), isPresented: $confirmLeave, titleVisibility: .visible) {
            Button(String(localized: "Leave"), role: .destructive) { Task { await store?.model.leave() } }
        } message: {
            if store?.state.family?.isOwner == true {
                Text(String(localized: "This ends the family for everyone in it."))
            } else {
                Text(String(localized: "You lose the Pro you get through this family."))
            }
        }
    }

    @ViewBuilder
    private func content(_ store: FamilyStore) -> some View {
        let state = store.state
        if let joined = state.joined {
            Section {
                Text(String(localized: "You joined \(joined.ownerName ?? String(localized: "your family"))'s family. Pro is on for you now."))
            }
            .listRowBackground(FlyColor.paperRaised)
        }
        switch state.phase {
        case .loading:
            Section { ProgressView(String(localized: "Loading…")) }.listRowBackground(FlyColor.paperRaised)
        case .noFamily:
            createSection(store)
            joinSection(store)
        case .family(let info):
            familySection(info, store: store)
        }
        if let problem = state.problem {
            Section {
                Text(familyProblemText(problem)).foregroundStyle(FlyColor.cancelled)
                if case .refused(.requiresYearly) = problem, !shell.hidesUpsells {
                    Button(String(localized: "See plans")) { shell.path.append(Route.paywall) }.hitTarget()
                } else if problem == .offline || problem == .failed {
                    Button(String(localized: "Try again")) { Task { await store.model.load() } }.hitTarget()
                }
            }
            .listRowBackground(FlyColor.paperRaised)
        }
    }

    private func createSection(_ store: FamilyStore) -> some View {
        Section {
            Text(String(localized: "Share FlightNudge Pro with your family"))
                .font(FlyFont.text(.title2, weight: .semibold))
            Text(String(localized: "With a Pro subscription you can add up to five people at no extra cost. They get Pro for as long as your plan runs."))
                .font(FlyFont.sans(15, relativeTo: .body))
            Button(String(localized: "Invite family")) { Task { await store.model.createInvite() } }
                .disabled(store.state.busy)
                .hitTarget()
        }
        .listRowBackground(FlyColor.paperRaised)
    }

    private func joinSection(_ store: FamilyStore) -> some View {
        Section(String(localized: "Join a family")) {
            TextField(String(localized: "Family code"), text: Binding(get: { store.state.codeInput }, set: { store.model.setCode($0) }))
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .numeralFont(20)
            Button(store.state.busy ? String(localized: "Joining…") : String(localized: "Join")) { Task { await store.model.join() } }
                .disabled(store.state.busy || store.state.normalizedCode == nil)
                .hitTarget()
        }
        .listRowBackground(FlyColor.paperRaised)
    }

    @ViewBuilder
    private func familySection(_ info: FamilyInfo, store: FamilyStore) -> some View {
        Section {
            if info.isOwner {
                Text(String(localized: "Your family")).font(FlyFont.text(.title2, weight: .semibold))
                Text(info.ownerPro
                     ? String(localized: "Everyone here has Pro through your plan.")
                     : String(localized: "Your Pro has ended, so your family's Pro is paused."))
                    .font(FlyFont.sans(14, relativeTo: .subheadline))
            } else {
                Text(String(localized: "\(info.ownerName ?? String(localized: "Your family owner"))'s family"))
                    .font(FlyFont.text(.title2, weight: .semibold))
                if info.proViaFamily {
                    Text(String(localized: "Pro via \(info.ownerName ?? String(localized: "your family owner"))'s family"))
                        .font(FlyFont.sans(14, relativeTo: .subheadline))
                } else if !info.ownerPro {
                    Text(String(localized: "The owner's Pro has ended, so the family's Pro is paused."))
                        .font(FlyFont.sans(14, relativeTo: .subheadline))
                }
            }
        }
        .listRowBackground(FlyColor.paperRaised)
        Section {
            ForEach(info.members) { member in
                HStack {
                    Text(member.displayName ?? String(localized: "Family member"))
                    Spacer()
                    if info.isOwner {
                        Button(String(localized: "Remove"), systemImage: "person.crop.circle.badge.minus", role: .destructive) { removing = member }
                            .labelStyle(.iconOnly)
                            .foregroundStyle(FlyColor.cancelled)
                            .disabled(store.state.busy)
                            .hitTarget()
                    }
                }
            }
            if info.members.isEmpty {
                Text(String(localized: "Nobody has joined yet.")).foregroundStyle(FlyColor.muted)
            }
        } header: {
            Text(String(localized: "Members (\(info.members.count) of \(info.maxMembers))"))
        }
        .listRowBackground(FlyColor.paperRaised)
        if info.isOwner {
            Section {
                if let invite = info.invite {
                    Text(verbatim: formatInviteCode(invite.code)).numeralFont(28)
                }
                if info.canInvite {
                    Button(String(localized: "Share invite")) { Task { await store.model.createInvite() } }
                        .disabled(store.state.busy)
                        .hitTarget()
                } else if info.seatsLeft == 0 {
                    Text(String(localized: "Your family is full."))
                }
            } header: {
                Text(String(localized: "Invite"))
            }
            .listRowBackground(FlyColor.paperRaised)
        }
        Section {
            Button(info.isOwner ? String(localized: "End family sharing") : String(localized: "Leave family"), role: .destructive) {
                confirmLeave = true
            }
            .disabled(store.state.busy)
            .hitTarget()
        }
        .listRowBackground(FlyColor.paperRaised)
    }

    private func familyInviteMessage(_ code: String) -> String {
        String(localized: "Join my FlightNudge family to get Pro: open \(familyInviteLink(code: code)) or enter the code \(formatInviteCode(code)) in Settings → Pro family plan.")
    }

    private func familyProblemText(_ problem: FamilyProblem) -> String {
        switch problem {
        case .offline: FlyStateText.offline
        case .notConfigured: String(localized: "Backend not configured.")
        case .failed: FlyStateText.error
        case .refused(let error):
            switch error {
            case .rateLimited: String(localized: "Too many invite attempts. Please try again later.")
            case .requiresYearly: String(localized: "Family sharing needs a Pro subscription or lifetime Pro.")
            case .alreadyInFamily: String(localized: "You're already in a family. Leave it first.")
            case .invalidCode: String(localized: "That code is not valid or has expired.")
            case .ownCode: String(localized: "That's your own code. Send it to your family instead.")
            case .full: String(localized: "That family is full.")
            case .inactive: String(localized: "That family's Pro has ended.")
            case .notMember: String(localized: "That person is no longer in your family.")
            case .notOwner: String(localized: "Only the family owner can do that.")
            }
        }
    }
}

private struct FamilyShareText: Identifiable {
    let id = UUID()
    let text: String
}

private struct FamilyActivitySheet: UIViewControllerRepresentable {
    let text: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - B12 crew block time on the detail screen

/// "Gate to gate (block) 2 h 16 min · left the gate 18:55 · reached the gate 21:11" for crew, from the cached flight.
struct CrewBlockTimeView: View {
    @ObservedObject var shell: AppShell
    let flightId: String
    let revision: Date
    @State private var flight: Flight?

    var body: some View {
        Group {
            if let flight {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Gate to gate (block)"))
                        .font(FlyFont.sans(11, weight: .medium, relativeTo: .caption2)).foregroundStyle(FlyColor.muted)
                    if let minutes = blockMinutes(flight) {
                        let parts = durationParts(TimeInterval(minutes * 60))
                        Text(String(localized: "\(parts.hours) h \(parts.minutes) min")).numeralFont(24)
                    } else {
                        Text(String(localized: "Shown once the plane has left and reached the gate."))
                            .font(FlyFont.sans(14, relativeTo: .subheadline))
                    }
                    HStack(spacing: 16) {
                        if let off = flight.depOffblockAt ?? flight.actDep {
                            Text(String(localized: "Left the gate \(FlightTimeFormat.time(off, tz: flight.depTz))"))
                        }
                        if let on = flight.arrOnblockAt ?? flight.actArr {
                            Text(String(localized: "Reached the gate \(FlightTimeFormat.time(on, tz: flight.arrTz))"))
                        }
                    }
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
                }
                .flyCard()
                .accessibilityElement(children: .combine)
            }
        }
        .task(id: revision) { flight = await shell.flights.flight(id: flightId) }
    }
}
