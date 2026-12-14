import FlyTrackCore
import Foundation

enum AppConfig {
    static let appGroup = "group.com.flightnudge.app"

    static var supabaseURL: URL? {
        guard let raw = string("SupabaseURL"), let url = URL(string: raw), let scheme = url.scheme, scheme == "https" else {
            return nil
        }
        return url
    }

    static var anonKey: String? { string("SupabaseAnonKey") }
    static var googleIOSClientID: String? { string("GoogleIOSClientID") }
    static var googleWebClientID: String? { string("GoogleWebClientID") }

    /// RevenueCat public iOS SDK key (REVENUECAT_IOS_KEY). Nil: billing is off and the paywall says "Pro coming soon".
    static var revenueCatKey: String? { string("RevenueCatAPIKey") }

    /// SHARE_BASE_URL, or the contract default when blank or not an https/http URL. Shares are `<base>#<token>`.
    static var shareBaseURL: String {
        guard let raw = string("ShareBaseURL"), let url = URL(string: raw), url.scheme == "https" || url.scheme == "http", url.host != nil else {
            return ShareContract.defaultBaseURL
        }
        return raw
    }

    static var isBackendConfigured: Bool { supabaseURL != nil && anonKey != nil }
    static var isGoogleConfigured: Bool { googleIOSClientID != nil && googleWebClientID != nil }
    /// The GMAIL_IMPORT_ENABLED release switch, and a build that can sign in to Google.
    static var isGmailImportEnabled: Bool { string("GmailImportEnabled") == "YES" && isGoogleConfigured }

    /// GOOGLE_CALENDAR_IMPORT_ENABLED: "YES", or "TEST" for an owner test build while Google has not approved it.
    static var isGoogleCalendarEnabled: Bool {
        ["YES", "TEST"].contains(string("GoogleCalendarImportEnabled")) && isGoogleConfigured
    }

    static var versionName: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        // A test build looks the same as any other in App Store Connect; this says not to submit it.
        let test = string("GoogleCalendarImportEnabled") == "TEST" ? " · Google test" : ""
        return "\(version) (\(build))\(test)"
    }

    static var pushPlistPresent: Bool {
        Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist") != nil
    }

    private static func string(_ key: String) -> String? {
        let raw = (Bundle.main.object(forInfoDictionaryKey: key) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.isEmpty || raw.hasPrefix("$(") || raw.contains("YOUR_") || raw == "PLACEHOLDER" { return nil }
        return raw
    }
}
