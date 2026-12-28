import FlyTrackCore
import SwiftUI

/// Read-only and memory-only. A recipient can open the link even before signing in.
struct SharedFlightScreen: View {
    let link: SharedFlightLink
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var shared: LinkedFlight?
    @State private var failed = false
    @State private var ended = false
    @State private var retry = 0

    var body: some View {
        NavigationStack {
            PaperScreen {
                if link.token == nil || ended {
                    ContentUnavailableView("Flight unavailable", systemImage: "airplane",
                        description: Text("This link is invalid, expired or no longer shared. Ask for a new link."))
                } else if let shared, phase == .active, shared.access.remaining > 0 {
                    ScrollView {
                        SharedFlightCard(flight: shared.flight).padding()
                    }
                } else if failed {
                    ContentUnavailableView {
                        Label("Couldn’t refresh the flight", systemImage: "wifi.slash")
                    } description: {
                        Text("Check your connection and try again.")
                    } actions: {
                        Button("Try again") { retry += 1 }
                    }
                } else {
                    ProgressView("Loading shared flight…")
                }
            }
            .navigationTitle("Shared flight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task(id: shared?.access.deadline) {
            guard let deadline = shared?.access.deadline else { return }
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            if shared?.access.deadline == deadline { shared = nil; ended = true }
        }
        .task(id: phase) {
            shared = nil
            if phase == .active { retry += 1 }
        }
        .task(id: retry) {
            guard retry > 0, phase == .active, !ended, let token = link.token else { return }
            failed = false
            guard let base = AppConfig.supabaseURL else { failed = true; return }
            let url = base.appending(path: "functions/v1/shared-flight").appending(queryItems: [.init(name: "t", value: token)])
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue(AppConfig.anonKey, forHTTPHeaderField: "apikey")
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            while !Task.isCancelled && !ended && phase == .active {
                do {
                    let start = ContinuousClock.now
                    let (data, response) = try await session.data(for: request)
                    guard !Task.isCancelled, !ended, phase == .active else { return }
                    let status = (response as? HTTPURLResponse)?.statusCode
                    if status == 404 || status == 410 { shared = nil; ended = true; return }
                    guard status == 200 else { throw URLError(.badServerResponse) }
                    guard let result = LinkedFlight(data: data, requestedAt: start) else {
                        shared = nil; ended = true; return
                    }
                    shared = result
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    guard !Task.isCancelled else { return }
                    shared = nil
                    failed = true
                    return
                }
            }
        }
    }
}

struct SharedFlightCard: View {
    let flight: Flight

    var body: some View {
        let card = flight.card(now: Date())
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: card.designator).font(FlyFont.text(.headline))
            Text(verbatim: "\(card.depCode) → \(card.arrCode)").font(FlyFont.text(.title, weight: .bold))
            Text(verbatim: "\(card.depCity) → \(card.arrCity)").foregroundStyle(FlyColor.muted)
            FlightStatusBlock(card: card)
            Hairline()
            FlightTimesRow(card: card)
            if InfoChipRow.hasChips(card.info) { InfoChipRow(info: card.info) }
            Text(verbatim: flightFootnote(card)).font(FlyFont.text(.footnote))
        }
        .flyCard()
    }
}
