import FlyTrackCore
import SwiftUI
import UIKit

// Friends ("Mom's flight has landed"), P2 wave 2 contract section 1: invite, accept a code, the friends list with
// alert switches, and the flights friends share.

/// The friend's display name, or "Your connection" when they set none (contract: falls back to "Your connection").
func friendDisplayName(_ name: String?) -> String {
    name ?? String(localized: "Your connection")
}

/// The text sent with an invite: the code in its readable form and a link that opens the accept screen.
func inviteMessage(code: String) -> String {
    let readable = formatInviteCode(code)
    return String(localized: "✈️ Join me on FlightNudge!\nFollow my flights and get arrival updates.\n\nInvite code: \(readable)") + "\n\n" + inviteLink(code: code)
}

struct FriendsScreen: View {
    @ObservedObject var shell: AppShell
    /// True as the root of the Friends tab (docs/AIR_TIME_SPEC.md 1.5): it carries the profile button. False when
    /// pushed (`Route.friends`).
    var isTabRoot = false
    @State private var store: FriendsStore?
    @State private var flights: FriendsFlightsStore?
    @State private var shareText: ShareText?
    @State private var removing: Friend?
    @State private var dismissingFlight: FriendFlightRow?
    @State private var removalFailed = false
    @State private var removingFlight = false
    @Environment(\.scenePhase) private var scenePhase
    /// Bumped on each copy: a success tap goes with the "Code copied" pop-up.
    @State private var copyTicks = 0

    var body: some View {
        PaperScreen {
            if let store, let flights {
                content(store, flights)
            } else {
                ProgressView(String(localized: "Loading family flights…"))
            }
        }
        .navigationTitle(String(localized: "Family flights"))
        .toolbar {
            if isTabRoot {
                ToolbarItem(placement: .topBarTrailing) {
                    ProfileMenuButton(shell: shell)
                }
            }
        }
        .sheet(item: $shareText) { item in TextShareSheet(text: item.text).ignoresSafeArea() }
        .sensoryFeedback(.success, trigger: copyTicks)
        .alert("Couldn’t remove shared flight. Try again.", isPresented: $removalFailed) {
            Button("OK", role: .cancel) {}
        }
        .confirmationDialog(
            "Remove \(dismissingFlight?.card.designator ?? "") from Shared flights?",
            isPresented: Binding(get: { dismissingFlight != nil }, set: { if !$0 { dismissingFlight = nil } }),
            titleVisibility: .visible, presenting: dismissingFlight
        ) { row in
            Button("Remove from my list", role: .destructive) {
                guard let owner = shell.pickupOwner, let flights, !removingFlight else { return }
                removingFlight = true
                Task {
                    defer { removingFlight = false }
                    guard await flights.model.dismiss(row) else { removalFailed = true; return }
                    shell.pickupReminders.remove(FamilyPickupKey(owner: owner, friend: row.friendId, flight: row.card.flightId))
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This stops alerts and pickup reminders for this shared flight. Your connection and the traveler’s flight stay unchanged.")
        }
        .confirmationDialog(
            String(localized: "Remove \(friendDisplayName(removing?.displayName))?"),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button(String(localized: "Remove connection"), role: .destructive) {
                if let friend = removing {
                    Task {
                        await store?.remove(friend.id)
                        await flights?.load()
                    }
                }
                removing = nil
            }
            Button(String(localized: "Cancel"), role: .cancel) { removing = nil }
        } message: {
            Text(String(localized: "You will stop seeing each other's flights."))
        }
        .onChange(of: store?.state.inviteShare) { _, request in
            guard let request else { return }
            store?.inviteHandled(request)
            handle(request)
        }
        .onDisappear { flights?.model.clear() }
        .task(id: scenePhase) {
            flights?.model.clear()
            guard scenePhase == .active else { return }
            if store == nil { store = FriendsStore(model: FriendsModel(repository: shell.friends)) }
            if flights == nil { flights = FriendsFlightsStore(model: FriendsFlightsModel(repository: shell.friends, clock: shell.clock)) }
            await store?.load()
            guard !Task.isCancelled else { return }
            await flights?.load()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { break }
                if store?.state.load == .offline || store?.state.message == .offline { await store?.load() }
                await flights?.load()
            }
        }
    }

    @ViewBuilder
    private func content(_ store: FriendsStore, _ flights: FriendsFlightsStore) -> some View {
        List {
            if let message = store.state.message {
                Section {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(friendsMessageText(message)).font(FlyFont.sans(14, relativeTo: .footnote))
                            if message == .offline {
                                Button("Refresh family flights") {
                                    Task { await store.load(); await flights.load() }
                                }
                                .buttonStyle(.borderless)
                                .disabled(store.state.isRefreshing)
                            }
                        }
                        Spacer()
                        Button(String(localized: "Dismiss"), systemImage: "xmark") { store.messageShown(message) }
                            .labelStyle(.iconOnly)
                            .hitTarget()
                    }
                }
                .listRowBackground(FlyColor.paperRaised)
            }
            // Friends' flights come first: the tab is about where friends are flying.
            flightsSection(store, flights)
            inviteSection(store)
            if !store.state.friends.isEmpty || store.state.load != .loaded { friendsSection(store) }
        }
        .scrollContentBackground(.hidden)
        .pullToRefresh {
            await store.load()
            await flights.load()
        }
    }

    /// Friends' flights, or what to do when there are none (docs/AIR_TIME_SPEC.md 1.5).
    @ViewBuilder
    private func flightsSection(_ store: FriendsStore, _ flights: FriendsFlightsStore) -> some View {
        if !flights.state.rows.isEmpty {
            Section(String(localized: "Shared flights")) {
                ForEach(flights.state.rows, id: \.self) { row in
                    HStack {
                        FriendFlightRowView(row: row) {
                            guard let owner = shell.pickupOwner else { return }
                            shell.path.append(Route.familyPickup(FamilyPickupKey(owner: owner, friend: row.friendId, flight: row.card.flightId)))
                        }
                        .buttonStyle(.plain)
                        Menu {
                            Button("Remove from my list", systemImage: "trash", role: .destructive) { dismissingFlight = row }
                        } label: {
                            Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Options for \(row.card.designator)")
                        .disabled(removingFlight)
                    }
                    .swipeActions(allowsFullSwipe: false) {
                        Button("Remove", systemImage: "trash", role: .destructive) { dismissingFlight = row }
                            .disabled(removingFlight)
                    }
                }
            }
            .listRowBackground(FlyColor.paperRaised)
        } else if flights.state.load == .loading {
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(String(localized: "Loading family flights…"))
                        .font(FlyFont.text(.subheadline))
                        .foregroundStyle(FlyColor.muted)
                }
                .accessibilityElement(children: .combine)
            }
            .listRowBackground(FlyColor.paperRaised)
        } else if flights.state.load == .offline || flights.state.load == .failed {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Couldn’t load family flights"))
                        .font(FlyFont.text(.headline, weight: .semibold))
                    Text(flights.state.load == .offline ? friendsMessageText(.offline) : FlyStateText.error)
                        .font(FlyFont.text(.subheadline))
                        .foregroundStyle(FlyColor.muted)
                }
                Button(String(localized: "Try again")) {
                    Task {
                        await store.load()
                        await flights.load()
                    }
                }
                .hitTarget()
            }
            .listRowBackground(FlyColor.paperRaised)
        } else if flights.state.load == .loaded {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(store.state.friends.isEmpty ? "Follow your family’s flights" : "No shared flights right now")
                        .font(FlyFont.text(.title3, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(store.state.friends.isEmpty
                         ? "Connect with the person flying to see when they take off and land."
                         : "Flights appear here for 24 hours after someone shares them with you.")
                        .font(FlyFont.text(.subheadline))
                        .foregroundStyle(FlyColor.muted)
                }
                .padding(.vertical, 4)
            }
            .listRowBackground(FlyColor.paperRaised)
        }
    }

    @ViewBuilder
    private func inviteSection(_ store: FriendsStore) -> some View {
        Section {
            Text("Connecting keeps your flights private. Turn on Share with family for a flight to share it with your current connections for 24 hours.")
                .font(FlyFont.text(.subheadline))
            Button {
                Task { await store.invite(.shareSheet) }
            } label: {
                Label("Invite someone", systemImage: "person.badge.plus")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(FlyColor.primary)
            .foregroundStyle(FlyColor.paper)
            .disabled(store.state.isCreatingInvite)
            // Or the divider starts at the button's text.
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Button("Enter invite code") { shell.path.append(Route.acceptInvite(nil)) }
                .hitTarget()
            // Gets the open code (or a new one) and copies it; only a "Code copied" pop-up shows, never the code.
            Button {
                Task { await store.invite(.copy) }
            } label: {
                Label("Copy my code", systemImage: "doc.on.doc")
            }
            .disabled(store.state.isCreatingInvite)
            .hitTarget()
            if store.state.isCreatingInvite { ProgressView() }
        } header: {
            Text("Connect with someone")
        } footer: {
            Text(String(localized: "Each code connects one person and expires after 7 days. Your PNR and seat stay private."))
                .font(FlyFont.sans(12, relativeTo: .caption))
                .foregroundStyle(FlyColor.muted)
        }
        .listRowBackground(FlyColor.paperRaised)
    }

    @ViewBuilder
    private func friendsSection(_ store: FriendsStore) -> some View {
        Section(String(localized: "People you’re connected to")) {
            switch store.state.load {
            case .loading:
                ProgressView()
            case .offline:
                Text(String(localized: "Couldn’t refresh your connections."))
                Button(String(localized: "Try again")) { Task { await store.load() } }
                    .hitTarget()
            case .notConfigured:
                Text(String(localized: "This build has no server address."))
            case .failed:
                // What happened, then one button (docs/UI_FRIENDLY_PASS.md 6.2).
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Couldn’t load family flights"))
                        .font(FlyFont.text(.headline, weight: .semibold))
                    Text(FlyStateText.error)
                        .font(FlyFont.text(.subheadline))
                        .foregroundStyle(FlyColor.muted)
                }
                Button(String(localized: "Try again")) { Task { await store.load() } }
                    .hitTarget()
            case .loaded:
                ForEach(store.state.friends) { friend in
                    FriendRowView(
                        friend: friend,
                        busy: store.state.busy.contains(friend.id),
                        setAlerts: { enabled in Task { await store.setAlerts(friend.id, enabled: enabled) } },
                        remove: { removing = friend },
                        compare: { shell.path.append(Route.friendCompare(friend.id, friend.displayName)) }
                    )
                }
            }
        }
        .listRowBackground(FlyColor.paperRaised)
    }

    private func handle(_ request: InviteShareRequest) {
        let text = inviteMessage(code: request.code)
        switch request.target {
        case .whatsApp, .shareSheet:
            shareText = ShareText(text: text)
        case .copy:
            UIPasteboard.general.string = formatInviteCode(request.code)
            // The app-wide pop-up (FlyTrackApp): closes itself and is read out by VoiceOver.
            shell.saveAccount.toast = String(localized: "Code copied")
            copyTicks += 1
        }
    }
}

private struct FriendRowView: View {
    var friend: Friend
    var busy: Bool
    var setAlerts: (Bool) -> Void
    var remove: () -> Void
    /// P3 B10: "You vs {friend}".
    var compare: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(friendDisplayName(friend.displayName)).font(FlyFont.sans(17, weight: .medium, relativeTo: .headline))
                Spacer()
                Button(String(localized: "Remove"), systemImage: "person.crop.circle.badge.minus", role: .destructive, action: remove)
                    .labelStyle(.iconOnly)
                    .foregroundStyle(FlyColor.cancelled)
                    .disabled(busy)
                    .hitTarget()
                    .accessibilityLabel(String(localized: "Remove \(friendDisplayName(friend.displayName))"))
            }
            if let since = friend.since {
                Text(String(localized: "Connected since \(since.formatted(date: .abbreviated, time: .omitted))"))
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
            }
            Toggle(String(localized: "Alerts for their flights"), isOn: Binding(get: { friend.alertsEnabled }, set: setAlerts))
                .disabled(busy)
                .hitTarget()
            Button(action: compare) {
                Label(String(localized: "Compare Air Time"), systemImage: "globe.asia.australia").hitTarget()
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }
}

private struct FriendFlightRowView: View {
    var row: FriendFlightRow
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: "airplane")
                    .frame(width: 44, height: 44)
                    .overlay(Circle().stroke(FlyColor.accentLine, lineWidth: 1))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(friendDisplayName(row.friendName))
                        .font(FlyFont.sans(11, weight: .medium, relativeTo: .caption2))
                        .foregroundStyle(FlyColor.accent)
                    Text("\(row.card.depCode) → \(row.card.arrCode)").font(FlyFont.sans(17, weight: .medium, relativeTo: .headline))
                    Text(verbatim: row.card.designator).font(FlyFont.sans(14, relativeTo: .subheadline))
                    Text(statusWord(row.card.statusWord))
                        .font(FlyFont.statusWordSmall)
                        .foregroundStyle(FlyColor.tone(row.card.tone))
                    if let progress = row.card.progress {
                        FlightProgressLine(
                            progress: progress, source: row.card.progressSource,
                            remaining: row.card.progressArrival.map { max(0, $0.timeIntervalSince(row.card.asOf)) }
                        )
                        .padding(.top, 4)
                    }
                }
                Spacer()
                if let time = row.card.departure?.time {
                    Text(time).numeralFont(22)
                }
            }
        }
        .hitTarget()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "\(friendDisplayName(row.friendName))'s flight \(row.card.designator), \(row.card.depCity) to \(row.card.arrCity), \(statusWord(row.card.statusWord))"))
    }
}

/// "Enter invite code". A code from an invite link arrives filled in and waits for Connect; typing or pasting a full
/// code connects at once.
struct AcceptInviteScreen: View {
    @ObservedObject var shell: AppShell
    var prefill: String?
    @State private var store: AcceptInviteStore?
    @FocusState private var focused: Bool

    var body: some View {
        PaperScreen {
            if let store {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let friend = store.state.accepted {
                            Text(String(localized: "You and \(friendDisplayName(friend.displayName)) are now connected."))
                                .font(FlyFont.text(.title, weight: .bold))
                            Text(String(localized: "Open Family flights to see their shared trips and manage alerts."))
                                .font(FlyFont.sans(16, relativeTo: .body))
                            Button("View family flights") { shell.showFriends() }
                                .buttonStyle(.borderedProminent)
                                .foregroundStyle(FlyColor.paper)
                                .hitTarget()
                        } else {
                            Text("Enter the invite code to connect. Each flight stays private until you choose to share it for 24 hours.")
                                .font(FlyFont.sans(16, relativeTo: .body))
                            InviteCodeBoxes(
                                code: store.state.input,
                                hasError: store.state.error != nil,
                                busy: store.state.isSubmitting,
                                focused: $focused,
                                set: {
                                    store.setInput($0)
                                    return store.state.input
                                },
                                submit: { Task { await store.submit() } }
                            )
                            if let error = store.state.error {
                                Text(acceptErrorText(error))
                                    .font(FlyFont.sans(14, relativeTo: .footnote))
                                    .foregroundStyle(FlyColor.cancelled)
                            }
                            Text(String(localized: "8 letters and numbers. Codes never use 0, O, 1, I or L."))
                                .font(FlyFont.sans(13, relativeTo: .footnote))
                                .foregroundStyle(FlyColor.muted)
                            // The system Paste button reads the clipboard without the "Allow Paste" prompt (precedent: gift
                            // redeem). A pasted invite message shrinks to its code.
                            PasteButton(payloadType: String.self) { strings in
                                let text = strings.first
                                Task { @MainActor in if let text { store.paste(text) } }
                            }
                            .buttonBorderShape(.capsule)
                            .tint(FlyColor.primary)
                            .disabled(store.state.isSubmitting)
                            Button {
                                Task { await store.submit() }
                            } label: {
                                HStack {
                                    if store.state.isSubmitting {
                                        ProgressView()
                                        Text("Connecting…")
                                    } else {
                                        Text("Connect")
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .tint(FlyColor.primary)
                            .foregroundStyle(FlyColor.paper)
                            .disabled(!store.state.canSubmit)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: store.state.error) { _, error in
                    // Typing a full code connects without a tap, so say what went wrong out loud.
                    if let error { UIAccessibility.post(notification: .announcement, argument: acceptErrorText(error)) }
                }
            }
        }
        .navigationTitle(String(localized: "Enter invite code"))
        .task {
            if store == nil {
                let model = AcceptInviteModel(repository: shell.friends)
                model.prefill(prefill)
                store = AcceptInviteStore(model: model)
                focused = prefill == nil
            }
        }
    }
}

/// The code as 8 boxes (4 – 4) drawn over one real, see-through text field, so the keyboard, paste, autofill and
/// VoiceOver all work on the field itself. The box where the next character goes carries the caret, and the field's own
/// text and cursor are kept the same as what the boxes show.
private struct InviteCodeBoxes: View {
    var code: String
    var hasError: Bool
    var busy: Bool
    var focused: FocusState<Bool>.Binding
    /// Takes the field's text and returns the code it became.
    var set: (String) -> String
    var submit: () -> Void
    @State private var text = ""
    @State private var selection: TextSelection?

    var body: some View {
        TextField("", text: $text, selection: $selection)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .keyboardType(.asciiCapable)
            .submitLabel(.go)
            .onSubmit(submit)
            .focused(focused)
            .foregroundStyle(.clear)
            .tint(.clear)
            .frame(maxWidth: .infinity, minHeight: 56)
            .overlay {
                HStack(spacing: 6) {
                    HStack(spacing: 6) { ForEach(0..<4, id: \.self, content: box) }
                    Text(verbatim: "–").foregroundStyle(FlyColor.muted)
                    HStack(spacing: 6) { ForEach(4..<InviteCode.length, id: \.self, content: box) }
                }
                .opacity(busy ? 0.5 : 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .accessibilityLabel(String(localized: "Invite code"))
            .onChange(of: text) { _, value in show(set(value)) }
            .onChange(of: code, initial: true) { _, value in show(value) }
            .onChange(of: selection) { if selection != nil { moveToEnd() } }
    }

    private func show(_ code: String) {
        guard text != code else { return }
        text = code
        moveToEnd()
    }

    private func moveToEnd() {
        guard selection?.indices != .selection(text.endIndex..<text.endIndex) else { return }
        selection = TextSelection(insertionPoint: text.endIndex)
    }

    private func box(_ index: Int) -> some View {
        let characters = Array(code)
        let current = focused.wrappedValue && index == min(characters.count, InviteCode.length - 1)
        let stroke = hasError ? FlyColor.cancelled : current ? FlyColor.primary : FlyColor.outline
        return ZStack {
            RoundedRectangle(cornerRadius: 8).fill(FlyColor.paperRaised)
            RoundedRectangle(cornerRadius: 8).stroke(stroke, lineWidth: current ? 2 : 1)
            if index < characters.count {
                Text(verbatim: String(characters[index]))
                    .numeralFont(24)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            } else if current {
                Rectangle().fill(FlyColor.primary).frame(width: 2, height: 24)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 56)
    }
}

func friendsMessageText(_ message: FriendsMessage) -> String {
    switch message {
    case .offline: String(localized: "Couldn’t reach Family flights. Please try again.")
    case .failed: FlyStateText.error
    case .removed: String(localized: "Connection removed.")
    }
}

func acceptErrorText(_ error: AcceptError) -> String {
    switch error {
    case .invalidCode: String(localized: "That code doesn't work. Check it, or ask for a new one: codes last 7 days.")
    case .ownCode: String(localized: "That’s your own code. Send it to the person you want to invite.")
    case .alreadyFriends: String(localized: "You’re already connected.")
    case .friendLimit: String(localized: "One of you has reached the limit of 50 connections.")
    case .rateLimited: String(localized: "Too many invite attempts. Please try again later.")
    case .offline: String(localized: "You're offline. Try again when you're connected.")
    case .failed: FlyStateText.error
    }
}

struct ShareText: Identifiable {
    let id = UUID()
    let text: String
}

struct TextShareSheet: UIViewControllerRepresentable {
    var text: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - stores

@MainActor
@Observable
final class FriendsStore {
    var state: FriendsState
    let model: FriendsModel
    init(model: FriendsModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }
    func load() async { await model.load() }
    func invite(_ target: InviteTarget) async { await model.invite(target) }
    func inviteHandled(_ request: InviteShareRequest) { model.inviteHandled(request) }
    func setAlerts(_ id: String, enabled: Bool) async { await model.setAlerts(id, enabled: enabled) }
    func remove(_ id: String) async { await model.remove(id) }
    func messageShown(_ message: FriendsMessage) { model.messageShown(message) }
}

@MainActor
@Observable
final class FriendsFlightsStore {
    var state: FriendsFlightsState
    let model: FriendsFlightsModel
    init(model: FriendsFlightsModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }
    func load() async { await model.load() }
}

@MainActor
@Observable
final class AcceptInviteStore {
    var state: AcceptInviteState
    let model: AcceptInviteModel
    init(model: AcceptInviteModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }
    /// Typing or pasting; a complete new code connects at once.
    func setInput(_ value: String) {
        if model.setInput(value) { Task { await model.submit() } }
    }
    func paste(_ text: String) {
        if model.paste(text) { Task { await model.submit() } }
    }
    func submit() async { await model.submit() }
}
