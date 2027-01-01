import FlyTrackCore
import SwiftUI
import UIKit

// Edit profile (docs/AIR_TIME_SPEC.md section 7): the display name friends see, and the avatar made from it.

@MainActor
@Observable
final class EditProfileStore {
    var state: EditProfileState
    let model: EditProfileModel

    init(model: EditProfileModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }

    func setText(_ text: String) { model.setText(text) }
    func save() async -> Bool { await model.save() }
}

struct EditProfileScreen: View {
    @ObservedObject var shell: AppShell
    @State private var store: EditProfileStore?
    /// Bumped when a save succeeded: one success tap.
    @State private var savedTicks = 0
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PaperScreen {
            if let store {
                ScrollView {
                    form(store)
                        .padding(20)
                }
            }
        }
        .navigationTitle(String(localized: "Edit profile"))
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: savedTicks)
        .onChange(of: shell.suggestedName) { _, name in
            if let name, let store, store.state.text.isEmpty, !focused { store.setText(name) }
        }
        .task {
            if store == nil {
                // The field is filled from the cached profile at once.
                store = EditProfileStore(model: EditProfileModel(stored: shell.storedName, suggestion: shell.suggestedName, saver: shell.displayNames))
            }
        }
    }

    private func form(_ store: EditProfileStore) -> some View {
        let state = store.state
        return VStack(alignment: .center, spacing: 20) {
            // The avatar follows the text as it is typed. VoiceOver reads the name from the field.
            ProfileAvatar(name: state.text, size: 72)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Your name"))
                    .font(FlyFont.caption)
                    .foregroundStyle(FlyColor.accent)
                TextField(String(localized: "Your name"), text: Binding(get: { store.state.text }, set: { store.setText($0) }))
                    .font(FlyFont.text(.body))
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .textContentType(.name)
                    .submitLabel(.done)
                    .focused($focused)
                    .onSubmit { save(store) }
                    .padding(12)
                    .frame(minHeight: 44)
                    .background(FlyColor.paperRaised, in: .rect(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(state.isTooLong ? FlyColor.cancelledLine : FlyColor.outline, lineWidth: 1))
                if state.cleaned.isEmpty {
                    Text("A name is required for Family flights.")
                        .font(FlyFont.text(.footnote))
                        .foregroundStyle(FlyColor.cancelled)
                } else if state.isTooLong {
                    Text(String(localized: "Use 40 characters or fewer"))
                        .font(FlyFont.text(.footnote))
                        .foregroundStyle(FlyColor.cancelled)
                } else {
                    Text(String(localized: "People you connect with see this name on shared flights."))
                        .font(FlyFont.text(.footnote))
                        .foregroundStyle(FlyColor.muted)
                }
            }
            if state.failed {
                InlineNotice(title: String(localized: "Couldn't save your name. Try again."))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                save(store)
            } label: {
                HStack(spacing: 8) {
                    if state.isSaving { ProgressView() }
                    if state.saved {
                        Label(String(localized: "Saved"), systemImage: "checkmark")
                    } else {
                        Text(String(localized: "Save"))
                    }
                }
                .font(FlyFont.text(.headline, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(FlyColor.primary)
            .foregroundStyle(FlyColor.paper)
            .disabled(!state.canSave)
        }
    }

    /// Saves, shows "Saved" for a moment and goes back. A failure stays here and keeps the typed text.
    private func save(_ store: EditProfileStore) {
        guard store.state.canSave else { return }
        focused = false
        Task {
            guard await store.save() else { return }
            // The avatar on every tab updates at once.
            shell.didSaveName(store.state.stored)
            savedTicks += 1
            UIAccessibility.post(notification: .announcement, argument: String(localized: "Saved"))
            try? await Task.sleep(for: .milliseconds(600))
            dismiss()
        }
    }
}
