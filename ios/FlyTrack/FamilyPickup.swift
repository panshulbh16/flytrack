import FlyTrackCore
import MapKit
import SwiftUI
import UserNotifications

extension MKMapItem {
    var routeCoordinate: CLLocationCoordinate2D {
        if #available(iOS 26, *) { return location.coordinate }
        return placemark.coordinate
    }

    static func routePoint(latitude: Double, longitude: Double) -> MKMapItem {
        if #available(iOS 26, *) {
            return MKMapItem(location: CLLocation(latitude: latitude, longitude: longitude), address: nil)
        }
        return MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: latitude, longitude: longitude)))
    }
}

@MainActor
final class FamilyPickupReminders: ObservableObject {
    static let category = "FAMILY_AIRPORT_PICKUP"
    private let storageKey = "familyAirportPickups.v1"
    private let center = UNUserNotificationCenter.current()
    @Published private(set) var plans: [FamilyPickupKey: FamilyPickupPlan]
    @Published private(set) var failed: Set<FamilyPickupKey> = []
    private var writes: [FamilyPickupKey: UUID] = [:]

    init() {
        plans = UserDefaults.standard.data(forKey: storageKey).flatMap {
            try? JSONDecoder().decode([FamilyPickupKey: FamilyPickupPlan].self, from: $0)
        } ?? [:]
        // Pre-upgrade reminders carry no lifetime. Never reschedule one from an old snapshot.
        for (key, plan) in plans where (plan.accessUntil ?? .distantPast) <= Date() { remove(key) }
    }

    func schedule(_ plan: FamilyPickupPlan, for key: FamilyPickupKey, designator: String) {
        guard let expires = plan.accessUntil, expires > max(plan.reminderAt, Date().addingTimeInterval(1)) else {
            remove(key)
            return
        }
        let version = UUID()
        writes[key] = version
        failed.remove(key)
        plans[key] = plan
        save()
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = Self.category
        content.title = String(localized: "Time to leave for airport pickup")
        content.body = String(localized: "Meet flight \(designator) at \(plan.airport) Arrivals. Tap for pickup details.")
        content.sound = .default
        content.userInfo = ["owner": key.owner, "friend": key.friend, "flight": key.flight]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, plan.reminderAt.timeIntervalSinceNow), repeats: false)
        let request = UNNotificationRequest(identifier: key.identifier, content: content, trigger: trigger)
        center.add(request) { [weak self] error in
            let succeeded = error == nil
            Task { @MainActor in
                guard let self else { return }
                guard self.writes[key] == version else {
                    if self.plans[key] == nil { self.center.removePendingNotificationRequests(withIdentifiers: [key.identifier]) }
                    return
                }
                self.writes[key] = nil
                if !succeeded {
                    self.remove(key)
                    self.failed.insert(key)
                }
            }
        }
    }

    func reconcile(owner: String, flights: [FriendFlight]) {
        let now = Date()
        for (key, previous) in plans where key.owner == owner {
            let item = flights.first { $0.friendId.lowercased() == key.friend && $0.flight.id.lowercased() == key.flight }
            guard let item, let until = previous.accessUntil, until > now,
                  var updated = previous.refreshed(with: item.flight, now: now),
                  updated.reminderAt < min(until, now.addingTimeInterval(item.access.remaining)) else {
                remove(key)
                continue
            }
            updated.accessUntil = until
            let flight = item.flight
            guard updated != previous else { continue }
            if updated.reminderAt != previous.reminderAt {
                schedule(updated, for: key, designator: flight.designator)
            } else {
                // The original leave time has passed. Update the plan without sending a second prompt to a driver.
                plans[key] = updated
                save()
            }
        }
    }

    func remove(_ key: FamilyPickupKey) {
        writes[key] = nil
        failed.remove(key)
        plans[key] = nil
        center.removePendingNotificationRequests(withIdentifiers: [key.identifier])
        center.removeDeliveredNotifications(withIdentifiers: [key.identifier])
        save()
    }

    func retain(owner: String?) {
        for key in plans.keys where key.owner != owner { remove(key) }
        failed = failed.filter { $0.owner == owner }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(plans) { UserDefaults.standard.set(data, forKey: storageKey) }
    }
}

struct FamilyPickupScreen: View {
    @ObservedObject var shell: AppShell
    @ObservedObject var reminders: FamilyPickupReminders
    let key: FamilyPickupKey
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var shared: FriendFlight?
    @State private var unavailable: String?
    @State private var needsPickupConsent = false
    @State private var pickupAction: Task<Void, Never>?
    @State private var findingRoute = false
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        PaperScreen {
            if let shared, scenePhase == .active, shared.access.remaining > 0, shell.pickupOwner == key.owner {
                List {
                    Section {
                        LabeledContent("Flight", value: "\(shared.flight.designator) · \(shared.flight.depIata) → \(shared.flight.arrIata)")
                        if let arrival = shared.flight.bestArrival {
                            LabeledContent("Arrival", value: arrival.formatted(date: .abbreviated, time: .shortened))
                        }
                        if let terminal = cabTerminalCode(shared.flight.arrTerminal) {
                            LabeledContent("Arrival terminal", value: terminal)
                        }
                        SharedFlightCard(flight: shared.flight)
                    } header: { Text(friendDisplayName(shared.friendName)) }
                    .listRowBackground(FlyColor.paperRaised)
                    pickupSection(shared.flight)
                }
                .scrollContentBackground(.hidden)
                .pullToRefresh { await load() }
            } else if let unavailable {
                ContentUnavailableView {
                    Label("Family flight unavailable", systemImage: "airplane")
                } description: { Text(unavailable) } actions: {
                    Button("Try again") { Task { await load() } }
                }
            } else {
                ProgressView("Loading family flight…")
            }
        }
        .onDisappear { pickupAction?.cancel(); shared = nil }
        .task(id: shared?.access.deadline) {
            guard let deadline = shared?.access.deadline else { return }
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard shared?.access.deadline == deadline else { return }
            shared = nil
            unavailable = "This flight is no longer shared with you."
            reminders.remove(key)
        }
        .navigationTitle("Family flight")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase) {
            guard scenePhase == .active else { shared = nil; return }
            while !Task.isCancelled {
                await load()
                do { try await Task.sleep(for: .seconds(60)) } catch { break }
            }
        }
    }

    private func pickupSection(_ flight: Flight) -> some View {
        Section {
            if let plan = reminders.plans[key] {
                LabeledContent("Leave at", value: plan.leaveAt.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Meet at arrivals", value: plan.pickupAt.formatted(date: .omitted, time: .shortened))
                Text("Includes an estimated \(Int(ceil(plan.drive / 60))) min drive and 30 min for bags.")
                    .font(FlyFont.text(.footnote)).foregroundStyle(FlyColor.muted)
                Button("Cancel pickup reminder", role: .destructive) {
                    reminders.remove(key)
                    message = nil
                }
            } else if FamilyPickupPlan(flight: flight, drive: 1, now: Date()) != nil {
                Button {
                    let explicit = needsPickupConsent
                    pickupAction = Task { await enable(flight, explicit: explicit) }
                } label: {
                    if needsPickupConsent { Label("Enable alerts", systemImage: "bell") }
                    else { Label("I’ll pick them up", systemImage: "car.fill") }
                }
                .disabled(busy || findingRoute || unavailable != nil)
                if busy { ProgressView("Estimating your drive…") }
            } else {
                Text("A pickup reminder is unavailable for this flight.")
            }
            if let url = familyPickupMapsURL(flight: flight) {
                Button {
                    pickupAction = Task { await navigate(flight, fallback: url) }
                } label: { Label("Navigate to arrivals", systemImage: "location") }
                .disabled(findingRoute || busy)
                if findingRoute { ProgressView("Finding arrivals pickup…") }
                Text(cabTerminalCode(flight.arrTerminal) == nil
                     ? "Confirm the arrival terminal with your traveller and choose the pickup point in Maps."
                     : "If Maps can’t identify a single pickup point, choose the arrivals entrance for this terminal.")
                    .font(FlyFont.text(.footnote)).foregroundStyle(FlyColor.muted)
            }
            if reminders.failed.contains(key) {
                Text("The reminder couldn’t be saved. Check notification access and try again.")
            } else if let notice = message ?? unavailable {
                Text(notice).font(FlyFont.text(.footnote))
            }
        } header: { Label("Airport pickup", systemImage: "car") }
          footer: { Text("Times are local to this device. The leave time updates when FlightNudge receives a new arrival time.") }
        .listRowBackground(FlyColor.paperRaised)
    }

    private func load() async {
        guard shell.pickupOwner == key.owner else { shared = nil; unavailable = "This flight belongs to a different account."; return }
        let result = await shell.friends.friendsFlights()
        guard !Task.isCancelled, shell.pickupOwner == key.owner else { return }
        guard let list = result.value else {
            shared = nil
            unavailable = "Couldn’t refresh this shared flight. Check your connection."
            return
        }
        shared = list.first { $0.friendId.lowercased() == key.friend && $0.flight.id.lowercased() == key.flight }
        unavailable = shared == nil ? "This flight is no longer shared with you." : nil
    }

    private func pickupPoint(_ flight: Flight) async -> CLLocationCoordinate2D? {
        guard let airport = flight.arrAirport, airport.iata == flight.arrIata,
              let code = cabTerminalCode(flight.arrTerminal), airportUberURL(airport) != nil else { return nil }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = "\(airport.name) Terminal \(code) Arrivals pickup"
        request.region = MKCoordinateRegion(center: .init(latitude: airport.lat, longitude: airport.lon),
                                            latitudinalMeters: 16_000, longitudinalMeters: 16_000)
        guard let results = try? await MKLocalSearch(request: request).start() else { return nil }
        let points = Set(results.mapItems.compactMap { item -> GeoPoint? in
            let coordinate = item.routeCoordinate
            let point = GeoPoint(lat: coordinate.latitude, lon: coordinate.longitude)
            return matchesFamilyPickup(name: item.name ?? "", point: point, airport: airport, terminal: code) ? point : nil
        })
        guard points.count == 1, let point = points.first else { return nil }
        return CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon)
    }

    private func navigate(_ flight: Flight, fallback: URL) async {
        guard !findingRoute else { return }
        findingRoute = true
        defer { findingRoute = false }
        let point = await pickupPoint(flight)
        guard !Task.isCancelled, shell.pickupOwner == key.owner, let current = shared?.flight,
              familyPickupMapsURL(flight: current) == fallback else { return }
        if let point {
            let destination = MKMapItem.routePoint(latitude: point.latitude, longitude: point.longitude)
            destination.name = "\(flight.arrIata) Terminal \(cabTerminalCode(flight.arrTerminal) ?? "") Arrivals"
            if destination.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving]) { return }
        }
        openURL(fallback)
    }

    private func enable(_ flight: Flight, explicit: Bool) async {
        guard !busy, let airport = flight.arrAirport, airport.iata == flight.arrIata,
              CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: airport.lat, longitude: airport.lon)),
              airport.lat != 0 || airport.lon != 0 else { message = "Airport coordinates are unavailable."; return }
        busy = true
        message = nil
        defer { busy = false }
        guard case .located(let fix) = await shell.p4.location.requestCoarseLocation() else {
            message = "Location access is needed to estimate your drive to arrivals."
            return
        }
        guard !Task.isCancelled, shell.pickupOwner == key.owner else { return }
        let request = MKDirections.Request()
        request.transportType = .automobile
        request.source = MKMapItem.routePoint(latitude: fix.lat, longitude: fix.lon)
        let point = await pickupPoint(flight) ?? CLLocationCoordinate2D(latitude: airport.lat, longitude: airport.lon)
        request.destination = MKMapItem.routePoint(latitude: point.latitude, longitude: point.longitude)
        if let pickup = flight.bestArrival?.addingTimeInterval(FamilyPickupPlan.baggageTime), pickup > Date() {
            request.arrivalDate = pickup
        }
        do {
            let drive = try await MKDirections(request: request).calculateETA().expectedTravelTime
            guard !Task.isCancelled, shell.pickupOwner == key.owner else { return }
            let center = UNUserNotificationCenter.current()
            let allowed = try await shell.flights.firstAlerts.pickup {
                let status = await center.notificationSettings().authorizationStatus
                guard !Task.isCancelled, scenePhase == .active, shell.pickupOwner == key.owner,
                      shared?.flight.id == flight.id, (shared?.access.remaining ?? 0) > 0 else { return false }
                if status == .notDetermined {
                    guard explicit else { needsPickupConsent = true; return false }
                    needsPickupConsent = false
                    shell.settings.consumeAlertRequest()
                    return try await center.requestAuthorization(options: [.alert, .sound])
                }
                return status == .authorized || status == .provisional || status == .ephemeral
            }
            if needsPickupConsent && !allowed {
                message = "Enable alerts to get a pickup reminder."
                return
            }
            needsPickupConsent = false
            guard allowed else {
                message = "Enable FlightNudge notifications in Settings to get a pickup reminder."
                return
            }
            await load()
            guard !Task.isCancelled, shell.pickupOwner == key.owner, unavailable == nil, let latest = shared?.flight else { return }
            guard latest.arrIata == airport.iata, let plan = FamilyPickupPlan(flight: latest, drive: drive, now: Date()) else {
                message = "The flight changed. Check the arrival details before setting a reminder."
                return
            }
            guard let shared, shared.access.remaining > max(1, plan.reminderAt.timeIntervalSinceNow) else {
                message = "The share expires before this reminder would go off."
                return
            }
            var limited = plan
            limited.accessUntil = Date().addingTimeInterval(shared.access.remaining)
            reminders.schedule(limited, for: key, designator: latest.designator)
        } catch {
            message = "Couldn’t estimate the drive or set a reminder. Check your connection and try again."
        }
    }
}
