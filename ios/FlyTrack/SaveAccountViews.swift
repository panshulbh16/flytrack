import FlyTrackCore
import SwiftUI
import UIKit

// "Save your account" screens (docs/ACCOUNTS_RELEASE_SPEC.md A.3.7 and A.8): the card on My flights, the sheet with
// the merge offer, the rows of Settings → Account & plan, and the toast. Wording: A.9.

func saveAccountText(_ message: SaveAccountMessage) -> String {
    switch message {
    case .saved: String(localized: "Account saved. Your flights stay with you.")
    case .noCredential: String(localized: "No account was found on this phone.")
    case .notConfigured: String(localized: "Signing in isn't set up in this build.")
    case .offline: String(localized: "You're offline. Connect and try again.")
    case .failed: String(localized: "Couldn't save your account. Please try again.")
    case .identityInUse: String(localized: "That account is already saved on FlightNudge. Sign out first to switch to it.")
    case .mergeLater: String(localized: "You can bring them over later in Settings → Account & plan.")
    case .merged(let summary):
        summary.addressChanged
            ? String(localized: "Done. Your flights are in your account.") + "\n"
                + String(localized: "Your forwarding address or calendar link changed. Check Settings → Imports.")
            : String(localized: "Done. Your flights are in your account.")
    case .mergeGone: String(localized: "Those guest flights can't be brought over any more.")
    case .mergeFailed: String(localized: "Couldn't bring your flights over. Try again in Settings → Account & plan.")
    }
}

/// The working line while a step runs.
private func workingText(_ state: SaveAccountState) -> String {
    state.isMergingVisibly ? String(localized: "Bringing your flights over…") : String(localized: "Saving your account…")
}

// MARK: - card

/// My flights, below the hero card: a guest who tracked a flight is asked once every 14 days at most.
struct SaveAccountCard: View {
    let open: () -> Void
    let notNow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.system(size: 24))
                    .foregroundStyle(FlyColor.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Save your account"))
                        .font(FlyFont.text(.title2, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(String(localized: "You're a guest. Save your account so your flights stay with you if you reinstall or change phones."))
                        .font(FlyFont.sans(14, relativeTo: .subheadline))
                        .foregroundStyle(FlyColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 16) {
                Button(action: open) {
                    Text(String(localized: "Save account"))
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

// MARK: - buttons

/// "Continue with Apple" and, when this build has a Google client id, "Continue with Google".
struct SaveAccountButtons: View {
    let store: SaveAccountStore

    var body: some View {
        VStack(spacing: 12) {
            AppleSaveButton(store: store)
            if AppConfig.isGoogleConfigured {
                Button {
                    Task { await store.continueWithGoogle() }
                } label: {
                    Label(String(localized: "Continue with Google"), systemImage: "globe")
                        .font(FlyFont.text(.body, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(FlyColor.ink)
                .disabled(store.state.isBusy)
                Text(String(localized: "Your Google name is used for Family flights unless you already have a display name. You can edit it in Profile."))
                    .font(FlyFont.text(.footnote))
                    .foregroundStyle(FlyColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - sheet

/// The save sheet; on `offerMerge` it turns into the merge offer.
struct SaveAccountSheet: View {
    let store: SaveAccountStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let offer = store.state.offer {
                    mergeOffer(offer)
                } else if store.state.isMergingVisibly {
                    working(store.state)
                } else {
                    save
                }
            }
            .padding(24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.medium, .large])
        .presentationBackground(FlyColor.paperRaised)
        // The offer and a running step must not be swiped away half way.
        .interactiveDismissDisabled(store.state.isBusy || store.state.offer != nil)
        .onDisappear { store.clearMessage() }
    }

    @ViewBuilder
    private var save: some View {
        Text(String(localized: "Save your account"))
            .font(FlyFont.text(.title2, weight: .bold))
            .foregroundStyle(FlyColor.ink)
            .accessibilityAddTraits(.isHeader)
        Text(String(localized: "Sign in to keep your flights, Air Time and Pro safe. Already saved it on another phone? Sign in with the same account and we'll bring this phone's flights along."))
            .font(FlyFont.text(.body))
            .foregroundStyle(FlyColor.ink)
            .fixedSize(horizontal: false, vertical: true)
        SaveAccountButtons(store: store)
        if store.state.isBusy { working(store.state) }
        if let message = store.state.message {
            Text(saveAccountText(message))
                .font(FlyFont.text(.subheadline))
                .foregroundStyle(FlyColor.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func mergeOffer(_ offer: PendingMerge) -> some View {
        Text(String(localized: "Bring your flights over?"))
            .font(FlyFont.text(.title2, weight: .bold))
            .foregroundStyle(FlyColor.ink)
            .accessibilityAddTraits(.isHeader)
        Text(String(localized: "You signed in to your saved account. This phone also has flights from when you were a guest. Add them to your account?"))
            .font(FlyFont.text(.body))
            .foregroundStyle(FlyColor.ink)
            .fixedSize(horizontal: false, vertical: true)
        Text(String(localized: "Flights from this phone: \(offer.flights)"))
            .font(FlyFont.text(.body, weight: .semibold))
            .foregroundStyle(FlyColor.ink)
        Button {
            Task { await store.acceptMerge() }
        } label: {
            Text(String(localized: "Bring them over"))
                .font(FlyFont.text(.body, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .foregroundStyle(FlyColor.paper)
        Button {
            store.notNow()
        } label: {
            Text(String(localized: "Not now"))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderless)
    }

    private func working(_ state: SaveAccountState) -> some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(workingText(state))
                .font(FlyFont.text(.subheadline))
                .foregroundStyle(FlyColor.muted)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Settings → Account & plan

/// The save rows of a guest (A.8 guest 2 and 4) and the pending-merge row (both kinds of account).
struct SaveAccountSettingsRows: View {
    let store: SaveAccountStore
    let isGuest: Bool
    let now: Date

    var body: some View {
        if isGuest {
            SaveAccountButtons(store: store)
                .padding(.vertical, 4)
            if store.state.isBusy && !store.state.isMergingVisibly {
                ProgressView(String(localized: "Saving your account…"))
            }
        }
        if pendingMergeVisible(store: store.state.pendingMerge, now: now) {
            Button(store.state.isMergingVisibly ? String(localized: "Bringing your flights over…") : String(localized: "Bring over flights from this phone")) {
                Task { await store.resumePendingMerge() }
            }
            .disabled(store.state.isBusy)
            .hitTarget()
        }
        if let message = store.state.message, !store.sheetShown {
            Text(saveAccountText(message))
        }
        if isGuest {
            Text(String(localized: "Guests can't sign out: your flights stay only on this account. Save it first."))
                .font(FlyFont.sans(13, relativeTo: .footnote))
                .foregroundStyle(FlyColor.muted)
        }
    }
}

// MARK: - toast

/// "Account saved…" once over the app. It leaves by itself; a tap closes it sooner.
struct SaveAccountToast: View {
    let text: String
    var close: () -> Void

    var body: some View {
        Button(action: close) {
            Text(verbatim: text)
                .font(FlyFont.text(.subheadline, weight: .semibold))
                .foregroundStyle(FlyColor.paper)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(minHeight: 44)
                .background(FlyColor.primary, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .padding(.horizontal, 16)
        .task(id: text) {
            UIAccessibility.post(notification: .announcement, argument: text)
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { close() }
        }
    }
}
