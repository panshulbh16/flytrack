import Foundation

// The profile name and its initials (docs/AIR_TIME_SPEC.md section 7). Same rules as Android's Initials.kt.

/// The longest display name the app accepts, in user-perceived characters.
public let displayNameLimit = 40

/// Removes control and text-direction characters (U+0000–U+001F, U+007F, U+202A–U+202E, U+2066–U+2069), collapses
/// runs of whitespace to one space and trims. An empty result means "no name".
public func cleanDisplayName(_ text: String) -> String {
    var kept = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
        let value = scalar.value
        let removed = value <= 0x1F || value == 0x7F || (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value)
        if !removed { kept.append(scalar) }
    }
    var out = ""
    var pendingSpace = false
    for character in String(kept) {
        if character.isWhitespace {
            pendingSpace = true
            continue
        }
        if pendingSpace && !out.isEmpty { out.append(" ") }
        pendingSpace = false
        out.append(character)
    }
    return out
}

/// The cleaned name fits the limit (an empty name is allowed: it clears the name).
/// Private prefill only. Never derive a family-facing name from an email address.
public func suggestedProfileName(_ candidates: [String?]) -> String? {
    for case let raw? in candidates {
        let name = cleanDisplayName(raw)
        if !name.isEmpty && !name.contains("@") && name.count <= displayNameLimit { return name }
    }
    return nil
}

public func isDisplayNameValid(_ text: String) -> Bool {
    cleanDisplayName(text).count <= displayNameLimit
}

/// The first user-perceived character of the first word and, with two or more words, of the last word, upper-cased.
/// Nil when the cleaned name is empty (the avatar shows the person glyph).
public func initials(_ name: String?) -> String? {
    guard let name else { return nil }
    let words = cleanDisplayName(name).split(separator: " ")
    guard let first = words.first?.first else { return nil }
    var letters = String(first)
    if words.count >= 2, let last = words.last?.first { letters.append(last) }
    return letters.uppercased()
}

// MARK: - Edit profile

/// Saves the caller's own `profiles.display_name` (nil clears it) and refreshes the cached profile. False on failure.
@MainActor
public protocol DisplayNameSaving: AnyObject {
    func saveDisplayName(_ name: String?) async -> Bool
}

public struct EditProfileState: Equatable, Sendable {
    /// The field's text as typed.
    public var text: String
    /// The name the server has (nil = none).
    public var stored: String?
    public var isSaving: Bool
    /// The last save failed: the screen shows the notice and keeps the text.
    public var failed: Bool
    /// The last save succeeded: the screen goes back.
    public var saved: Bool

    public init(text: String = "", stored: String? = nil, isSaving: Bool = false, failed: Bool = false, saved: Bool = false) {
        self.text = text
        self.stored = stored
        self.isSaving = isSaving
        self.failed = failed
        self.saved = saved
    }

    /// What Save would store ("" clears the name).
    public var cleaned: String { cleanDisplayName(text) }

    public var isTooLong: Bool { cleaned.count > displayNameLimit }

    /// Save is on only when the cleaned name differs from the stored one and fits.
    public var canSave: Bool { !isSaving && !isTooLong && cleaned != cleanDisplayName(stored ?? "") }

    /// The avatar follows the text as it is typed.
    public var initialsText: String? { initials(text) }
}

@MainActor
public final class EditProfileModel {
    public private(set) var state: EditProfileState
    public var onChange: ((EditProfileState) -> Void)?
    private let saver: DisplayNameSaving

    public init(stored: String?, suggestion: String? = nil, saver: DisplayNameSaving) {
        self.saver = saver
        state = EditProfileState(text: stored ?? suggestion ?? "", stored: stored)
    }

    public func setText(_ text: String) {
        guard text != state.text else { return }
        state.text = text
        state.failed = false
        publish()
    }

    /// True when the name was saved.
    @discardableResult
    public func save() async -> Bool {
        guard state.canSave else { return false }
        let cleaned = state.cleaned
        state.isSaving = true
        state.failed = false
        publish()
        let ok = await saver.saveDisplayName(cleaned.isEmpty ? nil : cleaned)
        state.isSaving = false
        if ok {
            state.stored = cleaned.isEmpty ? nil : cleaned
            state.text = cleaned
            state.saved = true
        } else {
            state.failed = true
        }
        publish()
        return ok
    }

    private func publish() { onChange?(state) }
}
