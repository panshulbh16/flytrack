import SwiftUI

// docs/UI_FRIENDLY_PASS.md 6: every empty, loading, offline and error state says what happened, what to do, and has
// one clear button that does it.

/// What happened (title), what to do (message) and one primary button. Built on `ContentUnavailableView`, so it is
/// centred, scales with Dynamic Type and reads as one VoiceOver element with the button after it.
struct FlyStateView: View {
    var title: String
    var message: String
    var systemImage: String
    var actionTitle: String?
    var action: (() -> Void)?

    init(title: String, message: String, systemImage: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.actionTitle = actionTitle
        self.action = action
    }

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(title)
                    .font(FlyFont.text(.title2, weight: .semibold))
                    .foregroundStyle(FlyColor.ink)
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(FlyColor.muted)
            }
        } description: {
            Text(message)
                .font(FlyFont.text(.body))
                .foregroundStyle(FlyColor.muted)
        } actions: {
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(FlyFont.text(.body, weight: .semibold))
                        .padding(.horizontal, 8)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .foregroundStyle(FlyColor.paper)
            }
        }
    }
}

/// The shared copy of these states, so every screen says the same thing in the same words.
enum FlyStateText {
    static var offline: String { String(localized: "You're offline. Connect to the internet and try again.") }
    static var error: String { String(localized: "Something went wrong on our side. Try again in a minute.") }
}
