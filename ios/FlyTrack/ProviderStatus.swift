import FlyTrackCore
import SwiftUI

// The quiet "live updates are slower / paused" line (docs/LAUNCH_CORE_SPEC.md A.9, after the MVP line). The server
// decides: the app only reads the RPC `provider_status` and shows what it says. No numbers leave the server and the
// app counts nothing.

/// The last known state for the whole app session, for SwiftUI. One instance lives on `AppShell`.
@MainActor
@Observable
final class ProviderStatusStore {
    var state: ProviderState = .ok
    let model: ProviderStatusModel

    init(model: ProviderStatusModel) {
        self.model = model
        state = model.state
        model.onChange = { [weak self] in self?.state = $0 }
    }

    /// Asked when My flights refreshes and when a flight detail opens: at most one call per ten minutes.
    func checkIfDue() async { await model.checkIfDue() }
    func reset() { model.reset() }
}

/// One calm line: this is information, not an error. Draws nothing while the state is ok.
struct ProviderStatusNotice: View {
    let state: ProviderState

    var body: some View {
        if let text {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "info.circle")
                    .font(.system(size: 15))
                    .accessibilityHidden(true)
                Text(verbatim: text)
                    .font(FlyFont.text(.footnote))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(FlyColor.muted)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FlyColor.paperSunken, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(FlyColor.outlineVariant, lineWidth: 1))
            .accessibilityElement(children: .combine)
        }
    }

    private var text: String? {
        switch state {
        case .ok: return nil
        case .limited: return String(localized: "Live updates are slower than usual right now.")
        case .paused: return String(localized: "Live updates are paused for now. Times may be out of date.")
        }
    }
}
