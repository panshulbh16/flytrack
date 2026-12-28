import FlyTrackCore
import Foundation
import PDFKit
import Supabase
import SwiftUI
import UIKit
import UserNotifications
import Vision

#if canImport(FirebaseCore)
import FirebaseCore
import FirebaseMessaging
#endif
#if canImport(GoogleSignIn)
import GoogleSignIn
#endif

@MainActor
final class DeviceSettings: SettingsStore, DefaultAlertPreferences {
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func cloudTicketParsingConsent() async -> Bool { defaults.bool(forKey: "cloud_ticket_consent") }
    func setCloudTicketParsingConsent(_ granted: Bool) async { defaults.set(granted, forKey: "cloud_ticket_consent") }
    func notificationPermissionAsked() async -> Bool { defaults.bool(forKey: "notification_permission_asked") }
    func setNotificationPermissionAsked(_ asked: Bool) async { defaults.set(asked, forKey: "notification_permission_asked") }
    func firstRunTourSeen() async -> Bool { defaults.bool(forKey: "first_run_tour_seen") }
    func setFirstRunTourSeen(_ seen: Bool) async { defaults.set(seen, forKey: "first_run_tour_seen") }

    func muted() async -> Set<AlertType> {
        let raw = defaults.stringArray(forKey: "default_muted_alerts") ?? []
        return Set(raw.compactMap(AlertType.fromWire))
    }

    func setMuted(_ types: Set<AlertType>, muted: Bool) async {
        var current = await self.muted()
        if muted { current.formUnion(types) } else { current.subtract(types) }
        defaults.set(current.map(\.wire), forKey: "default_muted_alerts")
    }
}

/// Gmail import settings. On this phone only; `clearGmail()` removes them on disconnect or FlightNudge sign-out.
extension DeviceSettings: GmailSettingsStoring {
    private static let gmailKeys = [
        "gmail_account_email", "gmail_auto_check", "gmail_last_check", "gmail_last_check_v2", "gmail_needs_reconnect", "gmail_last_app_open_check",
    ]

    func gmailAccountEmail() async -> String? { defaults.string(forKey: "gmail_account_email") }
    func setGmailAccountEmail(_ email: String?) async { defaults.set(email, forKey: "gmail_account_email") }
    /// On by default once Gmail is connected.
    func gmailAutoCheck() async -> Bool { defaults.object(forKey: "gmail_auto_check") as? Bool ?? true }
    func setGmailAutoCheck(_ enabled: Bool) async { defaults.set(enabled, forKey: "gmail_auto_check") }
    func gmailLastCheck() async -> Int64? { (defaults.object(forKey: "gmail_last_check_v2") as? NSNumber)?.int64Value }
    func setGmailLastCheck(_ value: Int64?) async { defaults.set(value, forKey: "gmail_last_check_v2") }
    func gmailNeedsReconnect() async -> Bool { defaults.bool(forKey: "gmail_needs_reconnect") }
    func setGmailNeedsReconnect(_ value: Bool) async { defaults.set(value, forKey: "gmail_needs_reconnect") }
    func gmailLastAppOpenCheck() async -> Int64? {
        (defaults.object(forKey: "gmail_last_app_open_check") as? NSNumber)?.int64Value
    }
    func setGmailLastAppOpenCheck(_ value: Int64?) async { defaults.set(value, forKey: "gmail_last_app_open_check") }

    /// Account deletion (docs/LAUNCH_CORE_SPEC.md B.5): removes the preferences that belong to the user and that
    /// sign-out leaves behind: the online ticket-reading consent, the alert defaults, the Flight log's row density
    /// and the travel times to each airport. What belongs to the phone stays (appearance, the first-run tour, the
    /// notification permission question).
    func clearUserPreferences() {
        for key in ["cloud_ticket_consent", "default_muted_alerts", flightLogDensityKey] {
            defaults.removeObject(forKey: key)
        }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("leave_travel_minutes_") {
            defaults.removeObject(forKey: key)
        }
    }

    func clearGmail() {
        for key in Self.gmailKeys { defaults.removeObject(forKey: key) }
    }
}

@MainActor
final class LiveHealth: NotificationHealthSource {
    func read() async -> NotificationHealth {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let authorization: NotificationHealth.Authorization
        switch settings.authorizationStatus {
        case .notDetermined: authorization = .notDetermined
        case .denied: authorization = .denied
        case .provisional, .ephemeral: authorization = .provisional
        default: authorization = .authorized
        }
        let alerts = settings.alertSetting == .enabled
        let timeSensitive = settings.timeSensitiveSetting == .enabled
        return NotificationHealth(authorization: authorization, timeSensitiveAllowed: timeSensitive, alertsAllowed: alerts)
    }
}

@MainActor
final class LivePush: PushControlling {
    private let flights: FlightRepository
    private let client: SupabaseClient?
    /// Delivery receipts (P2 contract section 3); set by AppShell.
    var receipts: PushReceipts?
    init(flights: FlightRepository, client: SupabaseClient?) {
        self.flights = flights
        self.client = client
    }

    func availability() async -> PushAvailability {
        AppConfig.pushPlistPresent ? .ready : .notConfigured
    }

    /// Takes this phone off the signed-in account while that session still works, as Android does.
    /// AppShell registers the token again for whichever account signs in next.
    func beforeSignOut() async {
        await FlightLiveActivities.stopAll()
        guard AppConfig.pushPlistPresent, let token = await currentToken() else { return }
        await DeviceRegistrar.unregister(token: token, client: client)
    }

    func start() {
        guard AppConfig.pushPlistPresent else { return }
        #if canImport(FirebaseCore) && canImport(FirebaseMessaging)
        if FirebaseApp.app() == nil { FirebaseApp.configure() }
        UIApplication.shared.registerForRemoteNotifications()
        Messaging.messaging().delegate = PushBridge.shared
        #endif
    }

    func currentToken() async -> String? {
        guard AppConfig.pushPlistPresent, FirebaseApp.app() != nil else { return nil }
        #if canImport(FirebaseMessaging)
        // Firebase 13 deprecates token(completion:) in favour of installation-id registration.
        // Installation-id mode is off unless FirebaseMessagingInstallationIdEnabled is set, and
        // the backend still addresses FCM registration tokens, so this is the call that returns one.
        return await withCheckedContinuation { continuation in
            Messaging.messaging().token { token, _ in continuation.resume(returning: token) }
        }
        #else
        return nil
        #endif
    }

    func handle(data: [String: String]) async {
        switch parseIncomingPush(data) {
        case .sync(let flightId, let json):
            _ = await flights.applyServerSync(flightId: flightId, compactFlightJSON: json)
        case .alert(let alert):
            await post(alert)
            receipts?.received([(eventId: alert.eventId, receivedAt: Date())])
            _ = await flights.applyServerSync(flightId: alert.flightId, compactFlightJSON: nil)
        case .imported:
            // Flights added from a forwarded email (P2 wave 2 section 2). APNs shows the alert; refresh the list.
            _ = await flights.refresh()
        case .ignored:
            break
        }
    }

    private func post(_ alert: PushAlert) async {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        // Quiet hours: info alerts arrive silently (passive, no sound). Critical alerts are never quiet.
        content.sound = alert.quiet ? nil : .default
        content.threadIdentifier = alert.tag
        content.categoryIdentifier = PushContract.actionOpenFlight
        var userInfo: [String: String] = [PushContract.keyFlightId: alert.flightId, PushContract.keyKind: PushContract.kindAlert]
        if let type = alert.eventType { userInfo[PushContract.keyEventType] = type.wire }
        if let url = alert.checkinUrl { userInfo[PushContract.keyCheckinUrl] = url }
        if let eventId = alert.eventId { userInfo[PushContract.keyEventId] = eventId }
        content.userInfo = userInfo
        switch alert.interruptionLevel {
        case "time-sensitive": content.interruptionLevel = .timeSensitive
        case "passive": content.interruptionLevel = .passive
        default: content.interruptionLevel = .active
        }
        let request = UNNotificationRequest(identifier: alert.tag, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}

/// Holds the APNs/FCM callbacks. Firebase is never messaged unless GoogleService-Info.plist is in the bundle.
/// Delegate methods stay nonisolated; they hop to the main actor before touching the callbacks.
@MainActor
final class PushBridge: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PushBridge()
    var onData: (([String: String]) -> Void)?
    var onFlight: ((String) -> Void)?
    var onFamilyFlights: (() -> Void)?
    var onPickup: ((FamilyPickupKey) -> Void)?
    /// A check-in reminder tap: the airline's page, and the flight when known (P1 contract section 3).
    var onCab: (@MainActor @Sendable (String) async -> Void)?
    var onCheckin: ((URL, String?) -> Void)?
    /// A cab reminder came (app open) or its body was tapped: the in-app "Book a cab?" (flight id, leave time).
    var onCabDue: ((String, Date) -> Void)?
    var onToken: ((String) -> Void)?
    /// Suggestion id, and true for Not now (dismiss) or false for Track and a tap on the body.
    var onGmailSuggestion: ((String, Bool) -> Void)?
    /// Alerts the app saw arrive or open: (`event_id`, when). Feeds the delivery receipts.
    var onDelivered: (([(eventId: String?, receivedAt: Date)]) -> Void)?

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
    ) {
        let content = notification.request.content
        let isGmail = content.categoryIdentifier == GmailNotice.category
        let isPassive = content.interruptionLevel == .passive
        let eventId = content.userInfo[PushContract.keyEventId] as? String
        let receivedAt = notification.date
        let category = content.categoryIdentifier
        let cabFlight = content.userInfo["flight"] as? String
        let cabLeave = (content.userInfo["leave"] as? Double).map { Date(timeIntervalSince1970: $0) }
        finishNotificationOnMain({ [self] in
            // The app is open when the cab reminder comes: the banner plus the pop-up, nothing left in the list.
            if category == AirportCab.category, let cabFlight, let cabLeave {
                onCabDue?(cabFlight, cabLeave)
                return [.banner, .sound]
            }
            if !isGmail { onDelivered?([(eventId: eventId, receivedAt: receivedAt)]) }
            return isPassive ? [.list] : [.banner, .list, .sound]
        }, completion: completionHandler)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let request = response.notification.request
        let category = request.content.categoryIdentifier
        let identifier = request.identifier
        let isRemote = request.trigger is UNPushNotificationTrigger
        let action = response.actionIdentifier
        let deliveredAt = response.notification.date
        let cabLeave = (request.content.userInfo["leave"] as? Double).map { Date(timeIntervalSince1970: $0) }
        let data = request.content.userInfo.reduce(into: [String: String]()) { result, item in
            if let key = item.key as? String, let value = item.value as? String { result[key] = value }
        }
        // UIKit may snapshot the scene immediately when it receives this completion.
        finishNotificationOnMain({ [self] in
            if category == FamilyPickupReminders.category {
                guard !isRemote, action == UNNotificationDefaultActionIdentifier,
                      let owner = data["owner"], let friend = data["friend"], let flight = data["flight"] else { return }
                let key = FamilyPickupKey(owner: owner, friend: friend, flight: flight)
                if identifier == key.identifier { onPickup?(key) }
                return
            }
            if category == AirportCab.category {
                guard !isRemote, let id = data["flight"], identifier == AirportCab.prefix + id else { return }
                if action == AirportCab.action { Task { @MainActor in await self.onCab?(id) } }
                else if action == UNNotificationDefaultActionIdentifier {
                    onFlight?(id)
                    if let cabLeave { onCabDue?(id, cabLeave) }
                }
                return
            }
            if category == GmailNotice.category {
                guard let id = data[GmailNotice.keySuggestionId], GmailNotice.isValidSuggestionId(id) else { return }
                onGmailSuggestion?(id, action == GmailNotice.actionNotNow)
                return
            }
            onDelivered?([(eventId: data[PushContract.keyEventId], receivedAt: deliveredAt)])
            // Never sync a family alert into the personal flight cache. Reauthorize on the Family tab.
            if isFriendAlert(data) { onFamilyFlights?(); return }
            switch notificationTap(userInfo: data) {
            case .checkin(let url, let flightId): onCheckin?(url, flightId)
            case .openFlight(let id): onFlight?(id)
            case .ignore: break
            }
        }, completion: { _ in completionHandler() })
    }
}

#if canImport(FirebaseMessaging)
extension PushBridge: MessagingDelegate {
    nonisolated func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        guard let fcmToken else { return }
        Task { @MainActor in PushBridge.shared.onToken?(fcmToken) }
    }
}
#endif

enum DeviceRegistrar {
    @MainActor
    static func register(token: String, client: SupabaseClient?) async {
        guard let client else { return }
        let params = RegisterParams(
            p_token: token,
            p_app_version: AppConfig.versionName,
            p_os_version: UIDevice.current.systemVersion,
            p_locale: Locale.current.identifier,
            p_timezone: TimeZone.current.identifier,
            p_platform: "ios"
        )
        _ = try? await client.rpc("register_device", params: params).execute()
    }

    @MainActor
    static func unregister(token: String, client: SupabaseClient?) async {
        guard let client else { return }
        _ = try? await client.rpc("unregister_device", params: UnregisterParams(p_token: token)).execute()
    }
}

private struct RegisterParams: Encodable {
    var p_token: String
    var p_app_version: String
    var p_os_version: String
    var p_locale: String
    var p_timezone: String
    var p_platform: String
}

private struct UnregisterParams: Encodable { var p_token: String }

/// Asks the backend (send-test-push) to send a test alert to THIS phone's push token. Returns the text to show.
enum TestAlert {
    @MainActor
    static func send(client: SupabaseClient?, push: LivePush) async -> String {
        guard AppConfig.pushPlistPresent else {
            return String(localized: "Push is not configured. Add GoogleService-Info.plist from the Firebase project. The app still runs.")
        }
        guard let client else { return String(localized: "Backend not configured.") }
        guard let token = await push.currentToken() else { return notRegistered }
        do {
            let response: TestAlertResponse = try await client.functions.invoke(
                "send-test-push",
                options: FunctionInvokeOptions(body: TestAlertRequest(token: token))
            )
            return response.sent
                ? String(localized: "Test alert sent. It should arrive in a few seconds.")
                : String(localized: "Firebase did not accept the test alert. Alerts will not reach this phone yet.")
        } catch FunctionsError.httpError(let code, let data) {
            let error = (try? JSONDecoder().decode(FunctionErrorBody.self, from: data))?.error
            if error == "not_registered" { return notRegistered }
            if error == "rate_limited" || code == 429 { return String(localized: "Too many test alerts. Try again in 10 minutes.") }
            return String(localized: "Could not send the test alert. Try again later.")
        } catch is URLError {
            return String(localized: "You are offline. Connect to the internet and try again.")
        } catch {
            return String(localized: "Could not send the test alert. Try again later.")
        }
    }

    private static var notRegistered: String {
        String(localized: "This phone is not registered for alerts yet. Close the app fully, open it again, then try again.")
    }
}

private struct TestAlertRequest: Encodable { var token: String }
private struct TestAlertResponse: Decodable { var sent: Bool }

@MainActor
final class OnDeviceExtractor: TicketTextExtracting {
    func extract(_ request: ExtractRequest) async throws -> ExtractedTicket {
        var chunks: [String] = []
        if let text = request.text, !text.isEmpty { chunks.append(text) }
        var kinds: [TicketMedia] = []
        for uri in request.uris {
            let url = URL(string: uri) ?? URL(fileURLWithPath: uri)
            let name = url.lastPathComponent
            let kind = mediaKind(mime: request.mimeType, name: name)
            kinds.append(kind == .unknown ? mediaKind(mime: nil, name: name) : kind)
            if kind == .pdf || name.lowercased().hasSuffix(".pdf") {
                chunks.append(pdfText(PDFDocument(url: url)))
            } else if kind == .image || (request.mimeType?.hasPrefix("image/") ?? false) {
                chunks.append(await imageText(url))
            } else if kind == .text {
                chunks.append((try? String(contentsOf: url, encoding: .utf8)) ?? "")
            }
        }
        var text = chunks.joined(separator: "\n")
        let truncated = text.count > maxTicketCharacters
        if truncated { text = String(text.prefix(maxTicketCharacters)) }
        let source = request.uris.isEmpty && request.text != nil ? TrackSource.share : trackSource(for: kinds.isEmpty ? [.text] : kinds)
        return ExtractedTicket(text: text, source: source, truncated: truncated)
    }

    private func pdfText(_ document: PDFDocument?) -> String {
        guard let document else { return "" }
        let count = min(document.pageCount, maxPDFPages)
        return (0..<count).compactMap { document.page(at: $0)?.string }.joined(separator: "\n")
    }

    private func imageText(_ url: URL) async -> String {
        guard var image = UIImage(contentsOfFile: url.path) ?? (try? Data(contentsOf: url)).flatMap(UIImage.init(data:)) else { return "" }
        let size = scaledSize(width: Int(image.size.width * image.scale), height: Int(image.size.height * image.scale))
        if size.0 != Int(image.size.width * image.scale) {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: size.0, height: size.1))
            image = renderer.image { _ in image.draw(in: CGRect(x: 0, y: 0, width: size.0, height: size.1)) }
        }
        guard let cg = image.cgImage else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        try? handler.perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

extension OnDeviceExtractor: PDFTextReading {
    /// A Gmail PDF attachment, read in memory with the same PDFKit reader as imported files. Nothing is written to disk.
    func read(_ data: Data) async -> String { pdfText(PDFDocument(data: data)) }
}

/// Info.plist has no GIDClientID, so GoogleSignIn has no configuration until this sets one. Call it before
/// any signIn or restorePreviousSignIn: without it, connecting Gmail before linking Google crashes with
/// "No active configuration".
enum GoogleConfig {
    @MainActor
    static func configure() -> Bool {
        guard AppConfig.isGoogleConfigured, let ios = AppConfig.googleIOSClientID else { return false }
        #if canImport(GoogleSignIn)
        GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: ios, serverClientID: AppConfig.googleWebClientID)
        return true
        #else
        return false
        #endif
    }
}

enum GoogleLinker {
    /// The access token goes to our server with the ID token, so it is left out when it can read more than the user's
    /// name and address: those tokens never leave the phone. Google adds what the account allowed before, perhaps on
    /// another phone, so what was granted counts as well as what was asked.
    @MainActor
    static func token(nonce: String? = nil) async -> Result<(idToken: String, accessToken: String?), GoogleFailure> {
        guard AppConfig.isGoogleConfigured else { return .failure(.notConfigured) }
        guard topController() != nil else { return .failure(.failed) }
        let (answer, extraScopes) = await GoogleSession.shared.signIn(nonce: nonce)
        switch answer {
        case .user(let token, let idToken?, _, let granted):
            let plain = !extraScopes && granted.isDisjoint(with: [gmailScope, googleCalendarScope])
            return .success((idToken, plain ? token : nil))
        case .cancelled: return .failure(.cancelled)
        case .user, .refused: return .failure(.missingCredential)
        }
    }

    enum GoogleFailure: Error { case cancelled, missingCredential, notConfigured, failed }
}

@MainActor
func topController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let root = scenes.flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController
    var current = root
    while let presented = current?.presentedViewController { current = presented }
    return current
}

enum ShareInbox {
    static func consume() -> SharedContent? {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppConfig.appGroup) else { return nil }
        let manifest = container.appendingPathComponent("pending-import.json")
        guard let data = try? Data(contentsOf: manifest),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        try? FileManager.default.removeItem(at: manifest)
        let files = (object["files"] as? [String]) ?? []
        let text = object["text"] as? String
        let content = SharedContent(uris: files, mimeType: object["mime"] as? String, text: text)
        return content.isEmpty ? nil : content
    }
}
