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

    func testFirstTapWinsAndCanOnlyBeConsumedOnce() {
        for exit in [TourExit.addByNumber, .findMyFlights, .dismissed] {
            var tour = TourPresentation()
            tour.begin(owner: "a")
            XCTAssertTrue(tour.finish(exit))
            XCTAssertFalse(tour.finish(.addByNumber))
            XCTAssertFalse(tour.finish(.findMyFlights))
            XCTAssertEqual(tour.consume(currentOwner: "a", atFlightsRoot: true), exit)
            XCTAssertNil(tour.consume(currentOwner: "a", atFlightsRoot: true))
            XCTAssertFalse(tour.finish(.addByNumber))
        }
    }

    func testSystemDismissalAndSupersededDestinations() {
        var tour = TourPresentation()
        tour.begin(owner: "a")
        XCTAssertEqual(tour.consume(currentOwner: "a", atFlightsRoot: true), .dismissed)
        for (current, root) in [(nil as String?, true), ("b", true), ("a", false)] {
            tour.begin(owner: "a")
            XCTAssertTrue(tour.finish(.addByNumber))
            XCTAssertNil(tour.consume(currentOwner: current, atFlightsRoot: root))
            XCTAssertNil(tour.consume(currentOwner: "a", atFlightsRoot: true))
        }
    }

    @MainActor
    func testDismissedTourDoesNotRepeatOrChangePermissionChoice() async {
        let settings = MemorySettings()
        await settings.setNotificationPermissionAsked(true)
        var tour = TourPresentation()
        tour.begin(owner: "a")
        XCTAssertTrue(tour.finish(.dismissed))
        XCTAssertEqual(tour.consume(currentOwner: "a", atFlightsRoot: true), .dismissed)
        await settings.setFirstRunTourSeen(true)
        for count in [0, 0, 1] {
            let seen = await settings.firstRunTourSeen()
            XCTAssertEqual(tourDecision(seen: seen, trackedFlightCount: count, openedFromLink: false), .none)
        }
        let asked = await settings.notificationPermissionAsked()
        XCTAssertTrue(asked)
    }

    func testPages() {
        XCTAssertEqual(tourPages, 3)
        XCTAssertEqual(tourPrimaryAction(page: 0), .next)
        XCTAssertEqual(tourPrimaryAction(page: 1), .next)
        XCTAssertEqual(tourPrimaryAction(page: 2), .addByNumber)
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
        XCTAssertEqual(signOutWarning(.google(email: "a@example.com")), .linkedKeepsFlights)
        XCTAssertEqual(signOutWarning(.google(email: nil)), .linkedKeepsFlights)
        XCTAssertEqual(signOutWarning(.apple(email: nil)), .linkedKeepsFlights)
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
    /// The languages the entry has values for ("en" at most: the app is English only).
    let languages: [String]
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
                english: [key] + unitValues(localizations?["en"]), languages: (localizations ?? [:]).keys.sorted()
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

    /// English only since 2026-12-01: no catalog carries another language, no Devanagari, no Hinglish lines.
    func testTheAppIsEnglishOnly() throws {
        try requireSources()
        var found: [String] = []
        for url in catalogs {
            let text = try String(contentsOf: url, encoding: .utf8)
            let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            XCTAssertEqual(root["sourceLanguage"] as? String, "en", url.path)
            if text.unicodeScalars.contains(where: { (0x0900...0x097F).contains($0.value) }) {
                found.append("\(url.deletingLastPathComponent().lastPathComponent): Devanagari text")
            }
        }
        for entry in try catalogEntries() {
            for language in entry.languages where language != "en" {
                found.append("\(entry.file): \"\(entry.key)\" has a \(language) value")
            }
            for text in entry.english where text.range(of: #"\b(karo|kiya hai|aapko|dekho)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
                found.append("\(entry.file): \"\(entry.key)\" is not English")
            }
        }
        XCTAssertEqual(found, [], found.joined(separator: "\n"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: iosRoot.appendingPathComponent("FlyTrack/hi.lproj").path))
        for file in ["FlyTrack/Info.plist", "FlyTrackWidget/Info.plist", "FlyTrackWatch/Info.plist", "FlyTrackWatchComplication/Info.plist"] {
            let text = try String(contentsOf: iosRoot.appendingPathComponent(file), encoding: .utf8)
            XCTAssertTrue(text.contains("<string>en</string>"), file)
            XCTAssertFalse(text.contains("<string>hi</string>"), file)
        }
    }

    func testTheNewWordsAreInTheCatalog() throws {
        try requireSources()
        let app = try catalogEntries().filter { $0.file == "FlyTrack" }
        let byKey = Dictionary(app.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        // Section 2's words, the tour, confirmations and shared states.
        for key in [
            "Leaves the gate", "Reached the gate", "Where's my plane", "Tracking", "Stop tracking", "Update now",
            "Read tickets online", "Guest on this phone", "Appearance", "Try again", "Which flight do you want to track?",
            "Add a flight", "Skip", "Next", "Plane", "Planes",
            "Type your flight number and date. FlightNudge keeps an eye on it for you.",
            "Get alerts — gate, delay, belt", "Track a flight", "Card %lld of %lld",
            "Add a flight by number", "Find flights in Calendar",
            "Enter the flight number and departure date from your ticket. You can also look for flights in Calendar.",
            "Stop tracking this flight?", "Sign out?", "Disconnect Gmail?", "Back to my flights",
            "You're offline. Connect to the internet and try again.",
            "Something went wrong on our side. Try again in a minute.",
        ] {
            XCTAssertNotNil(byKey[key], key)
        }
        // The keys that styled one word differently are gone (one plain string each), and so is the language setting.
        for key in [
            "Which flight are we %@?", "Is this %@?", "tracking", "your flight", "Aircraft", "We'll try again in a moment.",
            "Language for alerts", "App language", "Appearance & language",
        ] {
            XCTAssertNil(byKey[key], key)
        }
    }

    func testThePhoneAndWidgetRegisterOnlyInterAndUseSharedTypography() throws {
        try requireSources()
        let folders = ["FlyTrack", "FlyTrackWidget", "FlyTrackWatch", "FlyTrackWatchComplication", "FlightActivity", "ShareExtension"]
        // Spelled in parts, so the repo-wide acceptance grep (section 11) only finds real uses, not this guard.
        let retiredFace = "ser" + "if"
        let banned: [String] = [
            "Instru" + "ment", "DM" + " Sans", "DM" + "Sans", ".ita" + "lic", "design: .rou" + "nded",
        ]
        var found: [String] = []
        for folder in folders {
            let dir = iosRoot.appendingPathComponent(folder)
            guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walker where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                if url != iosRoot.appendingPathComponent("FlyTrack/Theme.swift"),
                   text.contains(".custom(") || text.contains("Font.custom") {
                    found.append("\(folder)/\(url.lastPathComponent): custom font outside the theme")
                }
                for word in banned where text.contains(word) { found.append("\(folder)/\(url.lastPathComponent): \(word)") }
                if text.range(of: retiredFace, options: .caseInsensitive) != nil { found.append("\(folder)/\(url.lastPathComponent): \(retiredFace)") }
            }
        }
        XCTAssertEqual(found, [], found.joined(separator: "\n"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: iosRoot.appendingPathComponent("FlyTrack/Fonts").path))
        let fonts = iosRoot.appendingPathComponent("FlyTrack/Resources/Fonts")
        let files = try FileManager.default.contentsOfDirectory(atPath: fonts.path)
        XCTAssertEqual(files.filter { ["ttf", "otf"].contains(URL(fileURLWithPath: $0).pathExtension) }, ["Inter.ttf"])
        for path in ["FlyTrack/Info.plist", "FlyTrackWidget/Info.plist"] {
            let data = try Data(contentsOf: iosRoot.appendingPathComponent(path))
            let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            XCTAssertEqual(plist["UIAppFonts"] as? [String], ["Inter.ttf"], path)
        }
        let project = try String(contentsOf: iosRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertEqual(project.components(separatedBy: "UIAppFonts: [Inter.ttf]").count - 1, 2)
    }
}
