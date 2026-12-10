import FlyTrackCore
import Supabase
import SwiftUI
import UIKit
import UserNotifications

// Account deletion (docs/LAUNCH_CORE_SPEC.md B.4 and B.5): Settings → Account & plan → Delete account. The Edge
// Function `delete-account` does the deleting; this file asks it, resets this phone, and draws the screen.

// MARK: - backend and device

private struct DeleteAccountRequest: Encodable {
    var confirm: String
    var platform: String
}

/// The server and device side of account deletion. Never throws.
@MainActor
final class LiveAccountDeletion: AccountDeletionGateway {
    private let stack: SupabaseStack
    private let auth: LiveAuthRepository
    /// Set by `AppShell`: what belongs to the deleted account beyond the sign-out wipe, then back to My flights.
    var onLocalReset: (@MainActor () async -> Void)?

    init(stack: SupabaseStack, auth: LiveAuthRepository) {
        self.stack = stack
        self.auth = auth
    }

    func requestDeletion() async -> DeleteAccountAnswer {
        guard let client = stack.client else { return DeleteAccountAnswer(status: 503, errorCode: "not_configured") }
        do {
            try await client.functions.invoke(
                "delete-account",
                options: FunctionInvokeOptions(body: DeleteAccountRequest(confirm: deleteConfirmWord, platform: "ios"))
            )
            return DeleteAccountAnswer(status: 200)
        } catch let error as FunctionsError {
            guard case .httpError(let status, let data) = error else { return DeleteAccountAnswer(status: 500) }
            let body = try? JSONDecoder().decode(FunctionErrorBody.self, from: data)
            return DeleteAccountAnswer(status: status, errorCode: body?.error)
        } catch is URLError {
            return DeleteAccountAnswer(status: nil)
        } catch is AuthError {
            // The SDK could not renew the session before the call: what a retry gets once an earlier attempt deleted
            // the account but its answer was lost. Handled as the function's own 401, so `AccountDeletionService`
            // asks whether the session is really refused before anything on this phone is wiped.
            return DeleteAccountAnswer(status: 401, errorCode: deleteAccountUnauthorizedCode)
        } catch {
            return DeleteAccountAnswer(status: 500)
        }
    }

    func sessionStillValid() async -> Bool? { await auth.sessionStillValid() }

    /// The local reset of B.5. The server removed the device rows with the account, so the push token needs no
    /// server call; the fresh guest session registers this phone again (the shell's auth listener).
    func resetLocalData() async {
        await FlightLiveActivities.stopAll()
        // Drops the dead session, runs the sign-out wipe (Gmail, widgets, watch, calendar import, Air Time, the
        // local cache) and starts a fresh guest session.
        _ = await auth.resetAfterAccountDeletion()
        await onLocalReset?()
    }
}

extension AppShell {
    /// The signed-in user's id as the server writes it (lower-case uuid); nil without a backend or a session.
    var currentUserId: String? {
        stack.client?.auth.currentSession?.user.id.uuidString.lowercased()
    }

    /// After the account was deleted and the sign-out wipe ran: what sign-out leaves behind, then My flights.
    func finishAccountDeletion() async {
        settings.clearUserPreferences()
        // A merge ticket of this phone's old guest means nothing to the next user (A.3.4).
        saveAccount.forgetPendingMerge()
        providerStatus.reset()
        await cancelAllLeaveReminders()
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        session = await auth.session()
        await saveAccount.refreshAccount()
        await pro.identifyAndReload()
        await publishWidgets()
        // Every stack back to its root, on My flights.
        flightsPath = NavigationPath()
        friendsPath = NavigationPath()
        airTimePath = NavigationPath()
        searchPath = NavigationPath()
        searchSession += 1
        tab = .flights
        accountDeletedNotice = true
    }
}

// MARK: - the screen

@MainActor
@Observable
final class DeleteAccountStore {
    var state: DeleteAccountState
    let model: DeleteAccountModel

    init(model: DeleteAccountModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }
}

struct DeleteAccountScreen: View {
    @ObservedObject var shell: AppShell
    @State private var store: DeleteAccountStore?
    @Environment(\.openURL) private var openURL

    private var state: DeleteAccountState { store?.state ?? DeleteAccountState() }

    var body: some View {
        let state = self.state
        PaperScreen {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(String(localized: "This deletes your FlightNudge account and everything in it. It can't be undone."))
                        .font(FlyFont.text(.body))
                        .foregroundStyle(FlyColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    deletedCard
                    if state.showsSubscriptionNotice { subscriptionCard }
                    if state.ownsFamily {
                        Text(String(localized: "Your family group is removed and its members lose Pro from your plan."))
                            .font(FlyFont.text(.subheadline))
                            .foregroundStyle(FlyColor.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .flyCard(padding: 12)
                    }
                    confirmField(state)
                    deleteButton(state)
                    if let problem = state.problem {
                        Text(verbatim: problemText(problem))
                            .font(FlyFont.text(.subheadline))
                            .foregroundStyle(FlyColor.cancelled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle(String(localized: "Delete account"))
        .navigationBarTitleDisplayMode(.inline)
        // While the request runs there is no way back.
        .navigationBarBackButtonHidden(state.working)
        .alert(
            String(localized: "Delete your account?"),
            isPresented: Binding(
                get: { store?.state.confirming == true },
                set: { open in if !open { store?.model.dialogDismissed() } }
            )
        ) {
            Button(String(localized: "Delete"), role: .destructive) {
                Task { await store?.model.deleteConfirmed() }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "Your flights and settings will be gone for good."))
        }
        .onChange(of: shell.pro.state) { _, pro in store?.model.setPro(pro) }
        .task {
            if store == nil {
                let family = shell.p3.family
                let model = DeleteAccountModel(deletion: shell.accountDeletion, pro: shell.pro.state) {
                    if case .ok(.family(let info)) = await family.myFamily() { return info.isOwner }
                    return false
                }
                store = DeleteAccountStore(model: model)
            }
            await store?.model.load()
        }
    }

    /// "What is deleted": four plain lines (one VoiceOver element each), then what stays.
    private var deletedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlyCaption(text: String(localized: "What is deleted"))
            ForEach(deletedItems, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "minus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FlyColor.faint)
                        .accessibilityHidden(true)
                    Text(verbatim: item)
                        .font(FlyFont.text(.body))
                        .foregroundStyle(FlyColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(String(localized: "Flight times that other people also track stay. Nothing in them points to you."))
                .font(FlyFont.text(.footnote))
                .foregroundStyle(FlyColor.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .flyCard()
    }

    private var deletedItems: [String] {
        [
            String(localized: "Your flights, your flight log and your Air Time numbers"),
            String(localized: "Your friends, family sharing and share links"),
            String(localized: "Your forwarding address, calendar link and TripIt connection"),
            String(localized: "Your alert settings and notifications on all your phones"),
        ]
    }

    /// A store subscription is not cancelled by deleting the account.
    private var subscriptionCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "Deleting your account does not cancel a subscription. Cancel it in the App Store first."))
                .font(FlyFont.text(.subheadline))
                .foregroundStyle(FlyColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Button(String(localized: "Manage subscription")) {
                if let url = URL(string: "https://apps.apple.com/account/subscriptions") { openURL(url) }
            }
            .font(FlyFont.text(.subheadline, weight: .semibold))
            .hitTarget()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(FlyColor.accentLine, lineWidth: 1))
    }

    private func confirmField(_ state: DeleteAccountState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Type DELETE to confirm"))
                .font(FlyFont.text(.footnote, weight: .medium))
                .foregroundStyle(FlyColor.muted)
                .accessibilityHidden(true) // the field's own label says the same
            TextField(
                String(localized: "Type DELETE to confirm"),
                text: Binding(get: { store?.state.confirmText ?? "" }, set: { store?.model.setConfirmText($0) }),
                prompt: Text(verbatim: deleteConfirmWord)
            )
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .font(FlyFont.text(.body))
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(FlyColor.paperRaised, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(FlyColor.outline, lineWidth: 1))
            .disabled(state.working)
        }
    }

    private func deleteButton(_ state: DeleteAccountState) -> some View {
        Button {
            store?.model.deleteTapped()
        } label: {
            HStack(spacing: 8) {
                if state.working { ProgressView().tint(Color.white) }
                Text(state.working ? String(localized: "Deleting your account…") : String(localized: "Delete my account"))
                    .font(FlyFont.text(.headline))
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(FlyColor.cancelledLine)
        .foregroundStyle(Color.white)
        .disabled(!state.canDelete)
        .accessibilityHint(state.canDelete || state.working ? "" : String(localized: "Type DELETE to confirm"))
    }

    private func problemText(_ problem: DeleteAccountProblem) -> String {
        switch problem {
        case .offline: return String(localized: "You're offline. Connect and try again.")
        case .failed: return String(localized: "Couldn't delete your account. Please try again.")
        }
    }
}

/// "Your account was deleted", once, over My flights. It leaves by itself; a tap closes it sooner.
struct AccountDeletedToast: View {
    var close: () -> Void

    var body: some View {
        let text = String(localized: "Your account was deleted")
        Button(action: close) {
            Text(verbatim: text)
                .font(FlyFont.text(.subheadline, weight: .semibold))
                .foregroundStyle(FlyColor.paper)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(FlyColor.primary, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .task {
            UIAccessibility.post(notification: .announcement, argument: text)
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { close() }
        }
    }
}
