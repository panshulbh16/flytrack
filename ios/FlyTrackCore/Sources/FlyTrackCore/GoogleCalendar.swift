import Foundation

// Google Calendar as a second source of calendar import, for a Google account that is not on the iPhone
// (docs/superpowers/specs/2026-12-14-google-calendar-import-design.md). The phone asks Google's Calendar API directly;
// event text and the token never reach FlightNudge and are never stored or logged.

/// Read events on the calendars the user owns: the narrowest permission that covers the main calendar.
public let googleCalendarScope = "https://www.googleapis.com/auth/calendar.events.owned.readonly"

/// What every Google sign-in asks for: the permissions of the features already connected, plus the new one.
/// GoogleSignIn keeps one token and replaces it, so a sign-in that leaves one out would disconnect that feature.
public func googleScopes(adding scope: String?, connected: [String]) -> [String] {
    var all = connected
    if let scope, !all.contains(scope) { all.append(scope) }
    return all
}

/// How Google did in one read. It travels with the scan, so the app never says "no new flights" for a calendar it
/// could not read.
public enum GoogleCalendarStatus: Sendable, Hashable {
    case notConnected, ok, unavailable, needsReconnect
}

public enum GoogleCalendarRead: Sendable, Equatable {
    case events([CalendarEvent], truncated: Bool)
    case notConnected, unavailable, needsReconnect
}

@MainActor
public protocol GoogleCalendarReading: AnyObject {
    /// An account is connected, also while it needs reconnecting.
    var isConnected: Bool { get }
    func events(from: Date, to: Date) async -> GoogleCalendarRead
}

// MARK: - the API

public func googleCalendarRequest(token: String, from: Date, to: Date, pageToken: String?, syncToken: String? = nil) -> URLRequest {
    var components = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events")!
    components.queryItems = [
        URLQueryItem(name: "timeMin", value: calendarInstantText(from)),
        URLQueryItem(name: "timeMax", value: calendarInstantText(to)),
        URLQueryItem(name: "singleEvents", value: "true"),
        URLQueryItem(name: "orderBy", value: "startTime"),
        URLQueryItem(name: "maxResults", value: "2500"),
        // Flights Google adds from booking emails are "fromGmail"; "default" alone leaves them out.
        URLQueryItem(name: "eventTypes", value: "default"),
        URLQueryItem(name: "eventTypes", value: "fromGmail"),
        URLQueryItem(name: "fields", value: "nextPageToken,nextSyncToken,items(id,status,summary,description,location,start,end,eventType)"),
    ] + (pageToken.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
    if let syncToken {
        components.queryItems?.removeAll { ["timeMin", "timeMax", "orderBy"].contains($0.name) }
        components.queryItems?.append(URLQueryItem(name: "syncToken", value: syncToken))
    }
    // "+" reads as a space in a form-decoded query; encode it so a page token survives.
    components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    var request = URLRequest(url: components.url!)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    return request
}

private struct GoogleEventsPage: Decodable {
    struct Time: Decodable {
        var dateTime: String?
        var timeZone: String?
        var date: String?
        var event: CalendarEventTime { CalendarEventTime(dateTime: dateTime, timeZone: timeZone, date: date) }
    }
    struct Item: Decodable {
        var id: String?
        var status: String?
        var summary: String?
        var description: String?
        var location: String?
        var start: Time?
        var end: Time?
        var eventType: String?
    }
    var items: [Item]?
    var nextPageToken: String?
    var nextSyncToken: String?
}

private let googleEventPrefix = "google:"

/// Google's reply in the parser's shape, ids marked as Google's and, as the iPhone reader's, with the start: Google
/// keeps an event's id when it moves, and a flight on another day is a new find. Nil when it is not the JSON we asked for.
public func parseGoogleEvents(_ data: Data) -> (events: [CalendarEvent], next: String?)? {
    guard let page = try? JSONDecoder().decode(GoogleEventsPage.self, from: data) else { return nil }
    let events = (page.items ?? []).compactMap { item in
        item.id.map {
            CalendarEvent(
                id: "\(googleEventPrefix)\($0):\(item.start?.dateTime ?? item.start?.date ?? "")", summary: item.summary, description: item.description, location: item.location,
                start: item.start?.event, end: item.end?.event, status: item.status, eventType: item.eventType
            )
        }
    }
    return (events, page.nextPageToken)
}

/// Reads the connected account's main calendar.
@MainActor
public final class GoogleCalendarReader: GoogleCalendarReading {
    /// As the iPhone reader: more than this is cut, and the screen says so.
    // Short-lived, memory-only snapshot for overlapping foreground checks. Never persist event text.
    private struct Snapshot {
        let owner: CalendarScanOwner
        let start: Date
        let end: Date
        let cursor: String
        let events: [CalendarEvent]
    }
    private var snapshot: Snapshot?
    private var revision = 0
    public func invalidate() {
        revision += 1
        snapshot = nil
    }

    private let maxEvents: Int
    /// Pages can come back short or empty, so this is more than `maxEvents` needs. It only stops a list that never ends.
    static let maxPages = 10

    private let store: CalendarPickupStoring
    private let tokens: GmailTokenProviding
    private let clock: FlyClock
    private let isEnabled: Bool
    private let fetch: @MainActor (URLRequest) async throws -> (Data, Int)

    /// `fetch` answers with the body and the HTTP status.
    public init(
        store: CalendarPickupStoring, tokens: GmailTokenProviding, clock: FlyClock, isEnabled: Bool, maxEvents: Int = 10_000,
        fetch: @escaping @MainActor (URLRequest) async throws -> (Data, Int)
    ) {
        self.store = store
        self.tokens = tokens
        self.clock = clock
        self.isEnabled = isEnabled
        self.maxEvents = maxEvents
        self.fetch = fetch
    }

    public var isConnected: Bool { isEnabled && store.load().googleEmail != nil }

    public func events(from: Date, to: Date) async -> GoogleCalendarRead {
        guard isEnabled, let email = store.load().googleEmail else { return .notConnected }
        let owner = store.scanOwner
        let generation = revision
        let answer: GoogleCalendarRead
        do {
            answer = try await read(from: from, to: to)
        } catch {
            switch error as? GmailFailure {
            case .unauthorized, .accessLost: answer = .needsReconnect
            default: answer = .unavailable
            }
        }
        // Disconnected or another account meanwhile: this answer, and its "needs reconnect", belong to nobody now.
        guard store.scanOwner == owner, generation == revision, store.load().googleEmail == email else { return .notConnected }
        if answer == .needsReconnect { invalidate() }
        let lost: Bool? = switch answer {
        case .needsReconnect: true
        case .events: nil
        case .unavailable, .notConnected: store.load().googleNeedsReconnect
        }
        if store.load().googleNeedsReconnect != lost {
            store.update(today: clock.today(tz: TimeZone.current.identifier)) { $0.googleNeedsReconnect = lost }
        }
        return answer
    }

    /// From now forward first, then the past, so the cap drops the oldest past events first, as the iPhone reader does.
    private func read(from: Date, to: Date) async throws -> GoogleCalendarRead {
        let owner = store.scanOwner
        let generation = revision
        var token = try granted(await tokens.silentToken())
        guard owner == store.scanOwner, revision == generation else { return .notConnected }
        var ids = Set<String>()
        var truncated = false
        func half(_ start: Date, _ end: Date) async throws -> [CalendarEvent] {
            var found: [CalendarEvent] = []
            guard start < end else { return found }
            let future = start >= clock.now().addingTimeInterval(-5)
            if future, let saved = snapshot, saved.owner == owner,
               start >= saved.start, start.timeIntervalSince(saved.start) < 1800,
               abs(saved.end.timeIntervalSince(end)) < 1800 {
                // A change can move an event outside the bounded window. Rebuild on any change
                // (including tombstones), pagination or expired cursor instead of merging stale rows.
                let delta = try await page(&token, from: start, to: end, pageToken: nil, sync: saved.cursor)
                guard generation == revision, owner == store.scanOwner else { return [] }
                if delta.events.isEmpty, delta.next == nil, let cursor = delta.cursor {
                    snapshot = Snapshot(owner: owner, start: saved.start, end: saved.end, cursor: cursor, events: saved.events)
                    return saved.events.filter { ids.insert($0.id).inserted }
                }
                snapshot = nil
            }
            var next: String?
            for _ in 0..<Self.maxPages {
                let page = try await page(&token, from: start, to: end, pageToken: next)
                // An event going on now is in both halves.
                found += page.events.filter { ids.insert($0.id).inserted }
                next = page.next
                if next == nil {
                    if future, let cursor = page.cursor, found.count <= maxEvents,
                       owner == store.scanOwner, generation == revision {
                        snapshot = Snapshot(owner: owner, start: start, end: end, cursor: cursor, events: found)
                    }
                    return found
                }
            }
            truncated = true
            return found
        }
        let now = clock.now()
        let coming = try await half(max(from, now), to)
        let past = try await half(from, min(now, to))
        // Google lists the oldest first.
        let events = coming.prefix(maxEvents) + past.suffix(max(0, maxEvents - coming.count))
        return .events(Array(events), truncated: truncated || events.count < coming.count + past.count)
    }

    /// One page. After a 401 it asks for a token again and retries once.
    private func page(_ token: inout String, from: Date, to: Date, pageToken: String?, sync: String? = nil) async throws -> (events: [CalendarEvent], next: String?, cursor: String?) {
        var (data, status) = try await fetch(googleCalendarRequest(token: token, from: from, to: to, pageToken: pageToken, syncToken: sync))
        if status == 401 {
            token = try granted(await tokens.refresh())
            (data, status) = try await fetch(googleCalendarRequest(token: token, from: from, to: to, pageToken: pageToken, syncToken: sync))
        }
        if status == 410, sync != nil { return ([], nil, nil) }
        if let failure = gmailFailure(status: status, body: data) { throw failure }
        guard let page = parseGoogleEvents(data) else { throw GmailFailure.other }
        return (page.events, page.next, try JSONDecoder().decode(GoogleEventsPage.self, from: data).nextSyncToken)
    }

    private func granted(_ result: GmailTokenResult) throws -> String {
        switch result {
        case .granted(let token): return token
        case .needsUser: throw GmailFailure.accessLost
        case .notConfigured, .offline, .failed: throw GmailFailure.offline
        }
    }
}

// MARK: - both sources as one calendar

/// The iPhone's calendars and the connected Google account, behind the port both scans already use.
@MainActor
public final class CombinedCalendar: DeviceCalendarReading {
    private let device: DeviceCalendarReading
    private let google: GoogleCalendarReading

    public init(device: DeviceCalendarReading, google: GoogleCalendarReading) {
        self.device = device
        self.google = google
    }

    public func authorization() -> CalendarAuthorization {
        google.isConnected ? .fullAccess : device.authorization()
    }

    public func requestFullAccess() async -> Bool { await device.requestFullAccess() }

    public func events(from: Date, to: Date) async -> DeviceCalendarRead {
        let mine = await device.events(from: from, to: to)
        let status: GoogleCalendarStatus
        var theirs: [CalendarEvent] = []
        var cut = false
        switch await google.events(from: from, to: to) {
        case .notConnected: return mine
        case .unavailable: status = .unavailable
        case .needsReconnect: status = .needsReconnect
        case .events(let events, let truncated): (theirs, cut, status) = (events, truncated, .ok)
        }
        // iPhone access off (or unreadable) with Google connected: Google alone.
        guard case .events(let events, let truncated, _) = mine else { return .events(theirs, truncated: cut, google: status) }
        let known = Set(events.compactMap(sameEventKey))
        let new = theirs.filter { event in sameEventKey(event).map { !known.contains($0) } ?? true }
        return .events(events + new, truncated: truncated || cut, google: status)
    }
}

/// Title and moments: the same event read from the iPhone and from Google. Compares instants, since one writes UTC and
/// the other an offset. An all-day event counts by its first day: the two write its end differently.
private func sameEventKey(_ event: CalendarEvent) -> String? {
    guard let title = event.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
    if let day = event.start?.date { return "\(title)|\(day)" }
    guard let start = calendarInstant(event.start) else { return nil }
    return "\(title)|\(start.timeIntervalSince1970)|\(calendarInstant(event.end)?.timeIntervalSince1970 ?? 0)"
}

// MARK: - the store

extension CalendarPickupState {
    /// Connected, or connected again. Another account's waiting flights go.
    public func connectingGoogle(_ email: String) -> CalendarPickupState {
        let same = googleEmail?.caseInsensitiveCompare(email) == .orderedSame
        var copy = same ? self : withoutGoogle()
        copy.googleEmail = email
        copy.googleNeedsReconnect = nil
        return copy
    }

    /// Disconnected: the address and the flights that came from Google go. Dismissed ones stay dismissed.
    public func withoutGoogle() -> CalendarPickupState {
        var copy = self
        copy.googleEmail = nil
        copy.googleWatch = nil
        copy.googleNeedsReconnect = nil
        let prefix = CalendarFlightParser.deviceSourcePrefix + googleEventPrefix
        copy.pending.removeAll { $0.id.hasPrefix(prefix) }
        copy.seen.removeAll { $0.id.hasPrefix(prefix) }
        return copy
    }
}

// MARK: - the Re-fetch line

/// One part of the line under Re-fetch; the app words them.
public enum CalendarRefetchPart: Sendable, Hashable {
    case toReview(Int), nothingNew, unavailable, pending, googleUnavailable, googleNeedsReconnect
}

/// `waiting`: the flights on the banner now, new or from before.
public func calendarRefetchParts(_ outcome: CalendarAutoScanOutcome, _ waiting: Int) -> [CalendarRefetchPart] {
    switch outcome {
    case .skipped: return [.pending]
    case .unreadable: return [.unavailable]
    case .scanned(_, let google):
        let review: [CalendarRefetchPart] = waiting > 0 ? [.toReview(waiting)] : []
        switch google {
        case .notConnected, .ok: return review.isEmpty ? [.nothingNew] : review
        case .unavailable: return review + [.googleUnavailable]
        case .needsReconnect: return review + [.googleNeedsReconnect]
        }
    }
}
