import FlyTrackCore
import Foundation
import XCTest

// docs/UI_FRIENDLY_PASS.md section 9: the same cases as Android's FirstRunTourTest and FriendlyCopyTest.

// MARK: - 7.4 first-run tour

final class FirstRunTourTests: XCTestCase {
    func testSeenIsNone() {
        XCTAssertEqual(tourDecision(seen: true, trackedFlightCount: 0, openedFromLink: false), .none)
        XCTAssertEqual(tourDecision(seen: true, trackedFlightCount: nil, openedFromLink: false), .none)
        XCTAssertEqual(tourDecision(seen: true, trackedFlightCount: 3, openedFromLink: true), .none)
    }

    func testUnknownCountWaits() {
        XCTAssertEqual(tourDecision(seen: false, trackedFlightCount: nil, openedFromLink: false), .wait)
        XCTAssertEqual(tourDecision(seen: false, trackedFlightCount: nil, openedFromLink: true), .wait)
    }

    func testAnUpgradeWithFlightsIsMarkedSeenSilently() {
        XCTAssertEqual(tourDecision(seen: false, trackedFlightCount: 3, openedFromLink: false), .markSeenSilently)
        XCTAssertEqual(tourDecision(seen: false, trackedFlightCount: 1, openedFromLink: true), .markSeenSilently)
    }

    func testALaunchFromALinkWaitsForTheNextPlainLaunch() {
        XCTAssertEqual(tourDecision(seen: false, trackedFlightCount: 0, openedFromLink: true), .none)
    }

    func testAFreshInstallShowsTheTour() {
        XCTAssertEqual(tourDecision(seen: false, trackedFlightCount: 0, openedFromLink: false), .show)
    }

    func testPages() {
        XCTAssertEqual(tourPages, 3)
        XCTAssertEqual(tourPrimaryAction(page: 0), .next)
        XCTAssertEqual(tourPrimaryAction(page: 1), .next)
        XCTAssertEqual(tourPrimaryAction(page: 2), .findMyFlights)
        XCTAssertTrue(tourShowsSkip(page: 0))
        XCTAssertTrue(tourShowsSkip(page: 1))
        XCTAssertFalse(tourShowsSkip(page: 2))
    }

    @MainActor
    func testTheFlagIsStoredByTheSettingsStore() async {
        let settings = MemorySettings()
        let before = await settings.firstRunTourSeen()
        XCTAssertFalse(before)
        await settings.setFirstRunTourSeen(true)
        let after = await settings.firstRunTourSeen()
        XCTAssertTrue(after)
    }
}

// MARK: - 5 sign-out warning

final class SignOutWarningTests: XCTestCase {
    func testAGuestIsWarnedThatTheirFlightsGo() {
        XCTAssertEqual(signOutWarning(.anonymous(userId: "u1")), .guestLosesFlights)
        // Anything that isn't a Google account never promises the flights are kept.
        XCTAssertEqual(signOutWarning(.loading), .guestLosesFlights)
        XCTAssertEqual(signOutWarning(.signedOut), .guestLosesFlights)
    }

    func testAGoogleAccountKeepsTheFlights() {
        XCTAssertEqual(signOutWarning(.google(email: "a@example.com")), .googleKeepsFlights)
        XCTAssertEqual(signOutWarning(.google(email: nil)), .googleKeepsFlights)
    }
}

// MARK: - 9 copy and font guards

/// The iOS folder, found from this file: `ios/FlyTrackCore/Tests/FlyTrackCoreTests/UIFriendlyTests.swift`.
private let iosRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // FlyTrackCoreTests
    .deletingLastPathComponent() // Tests
    .deletingLastPathComponent() // FlyTrackCore
    .deletingLastPathComponent() // ios

private let catalogs = [
    "FlyTrack", "FlightActivity", "FlyTrackWidget", "FlyTrackWatch", "FlyTrackWatchComplication",
].map { iosRoot.appendingPathComponent("\($0)/Localizable.xcstrings") }

/// English words section 2 retires ("Do not use"), as on Android, plus the iOS-only "cloud reading" and "aircraft"
/// (section 2: "plane" in prose).
private let bannedEnglish = [
    #"push ?back"#, #"off-?block"#, #"on-?block"#, #"\bOOOI\b"#, #"\bET[AD]\b"#, #"tail number"#, #"\bICAO\b"#,
    #"taxi[- ]?(in|out)\b"#, #"\binbound"#, #"\bsync"#, #"\bfeed\b"#, #"\barchive"#, #"\blegs?\b"#, #"\bhops?\b"#,
    #"following"#, #"provider"#, #"takeoff"#, #"cloud reading"#, #"anonymous account"#, #"\baircraft\b"#,
]

/// Hindi words section 2 retires. iOS spells the taxi words with a space as well as a hyphen.
private let bannedHindi = [
    "पुशबैक", "टैक्सी-आउट", "टैक्सी आउट", "टैक्सी-इन", "टैक्सी इन", "टेल नंबर", "ICAO", "अकाउंट", "प्लेन", "सिंक", "फ़ीड",
    "आर्काइव", "दिखावट", "क्लाउड",
]

/// Crew mode keeps "block time" in brackets (open issue U4).
private let crewKeyPrefix = "For pilots and cabin crew:"

/// Every `stringUnit` value under a localization, plural and device variations included.
private func unitValues(_ node: Any?) -> [String] {
    guard let object = node as? [String: Any] else { return [] }
    var values: [String] = []
    if let unit = object["stringUnit"] as? [String: Any], let value = unit["value"] as? String { values.append(value) }
    for (key, child) in object where key != "stringUnit" { values += unitValues(child) }
    return values
}

private struct CatalogEntry {
    let file: String
    let key: String
    let english: [String]
    let hindi: [String]
}

private func catalogEntries() throws -> [CatalogEntry] {
    var entries: [CatalogEntry] = []
    for url in catalogs {
        let data = try Data(contentsOf: url)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: Any])
        for (key, value) in strings {
            let localizations = (value as? [String: Any])?["localizations"] as? [String: Any]
            entries.append(CatalogEntry(
                file: url.deletingLastPathComponent().lastPathComponent, key: key,
                english: [key] + unitValues(localizations?["en"]), hindi: unitValues(localizations?["hi"])
            ))
        }
    }
    return entries
}

final class FriendlyCopyTests: XCTestCase {
    private func requireSources() throws {
        // The guards read the app's files next to the package; skip where CI only has the package.
        try XCTSkipUnless(FileManager.default.fileExists(atPath: catalogs[0].path), "App sources are not next to the package")
    }

    func testEveryCatalogParsesAndEndsAsXcodeWritesIt() throws {
        try requireSources()
        for url in catalogs {
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(text.utf8)), url.path)
            XCTAssertEqual(text.trimmingCharacters(in: .newlines).last, "}", url.path)
        }
    }

    func testEnglishCopyUsesPlainWords() throws {
        try requireSources()
        var found: [String] = []
        for entry in try catalogEntries() {
            for text in entry.english {
                for pattern in bannedEnglish where text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                    found.append("\(entry.file): \"\(entry.key)\" uses /\(pattern)/")
                }
            }
        }
        XCTAssertEqual(found, [], found.joined(separator: "\n"))
    }

    func testHindiCopyUsesPlainWords() throws {
        try requireSources()
        var found: [String] = []
        for entry in try catalogEntries() {
            for text in entry.hindi {
                for word in bannedHindi where text.contains(word) {
                    found.append("\(entry.file): \"\(entry.key)\" uses \(word)")
                }
                if text.contains("ब्लॉक टाइम") && !entry.key.hasPrefix(crewKeyPrefix) {
                    found.append("\(entry.file): \"\(entry.key)\" uses ब्लॉक टाइम outside crew mode")
                }
            }
        }
        XCTAssertEqual(found, [], found.joined(separator: "\n"))
    }

    func testTheNewWordsAreTranslated() throws {
        try requireSources()
        let app = try catalogEntries().filter { $0.file == "FlyTrack" }
        let byKey = Dictionary(app.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let expected: [String: String] = [
            "Leaves the gate": "गेट से निकलेगी",
            "Reached the gate": "गेट पर पहुँची",
            "Where's my plane": "मेरा विमान कहाँ है",
            "Tracking": "ट्रैक हो रही है",
            "Stop tracking": "ट्रैक करना बंद करें",
            "Update now": "अभी अपडेट करें",
            "Read tickets online": "टिकट ऑनलाइन पढ़ें",
            "Guest on this phone": "इस फ़ोन पर मेहमान",
            "Appearance": "रूप",
            "Try again": "फिर से कोशिश करें",
            "Which flight do you want to track?": "आप कौन-सी फ़्लाइट ट्रैक करना चाहते हैं?",
            "Add a flight": "फ़्लाइट जोड़ें",
            "Skip": "छोड़ें",
            "Next": "आगे",
            "Plane": "विमान",
            "Planes": "विमान",
        ]
        for (key, hindi) in expected {
            XCTAssertEqual(byKey[key]?.hindi.first, hindi, key)
        }
        // The tour, confirmations and shared states all have Hindi.
        for key in [
            "Type your flight number and date. Airbourne keeps an eye on it for you.",
            "Get alerts — gate, delay, belt", "Find my flights from your calendar", "Card %lld of %lld",
            "Stop tracking this flight?", "Sign out?", "Disconnect Gmail?", "Back to my flights",
            "You're offline. Connect to the internet and try again.",
            "Something went wrong on our side. Try again in a minute.",
        ] {
            XCTAssertFalse(byKey[key]?.hindi.isEmpty ?? true, key)
        }
        // The keys that styled one word differently are gone (one plain string each, so Hindi word order is free).
        for key in ["Which flight are we %@?", "Is this %@?", "tracking", "your flight", "Aircraft", "We'll try again in a moment."] {
            XCTAssertNil(byKey[key], key)
        }
    }

    func testTheAppsUseOnlyTheSystemFont() throws {
        try requireSources()
        let folders = ["FlyTrack", "FlyTrackWidget", "FlyTrackWatch", "FlyTrackWatchComplication", "FlightActivity", "ShareExtension"]
        // Spelled in parts, so the repo-wide acceptance grep (section 11) only finds real uses, not this guard.
        let retiredFace = "ser" + "if"
        let banned: [String] = [
            "Instru" + "ment", "DM" + " Sans", "DM" + "Sans", ".ita" + "lic", "design: .rou" + "nded", "Font.custom", ".custom(",
        ]
        var found: [String] = []
        for folder in folders {
            let dir = iosRoot.appendingPathComponent(folder)
            guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walker where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                for word in banned where text.contains(word) { found.append("\(folder)/\(url.lastPathComponent): \(word)") }
                if text.range(of: retiredFace, options: .caseInsensitive) != nil { found.append("\(folder)/\(url.lastPathComponent): \(retiredFace)") }
            }
        }
        XCTAssertEqual(found, [], found.joined(separator: "\n"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: iosRoot.appendingPathComponent("FlyTrack/Fonts").path))
        for plist in ["FlyTrack/Info.plist", "FlyTrackWidget/Info.plist", "project.yml"] {
            let text = try String(contentsOf: iosRoot.appendingPathComponent(plist), encoding: .utf8)
            XCTAssertFalse(text.contains("UIAppFonts"), plist)
            XCTAssertFalse(text.contains(".ttf"), plist)
        }
    }
}
