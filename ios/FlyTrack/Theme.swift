import FlyTrackCore
import SwiftUI
import UIKit

/// Cool mint surfaces and pine green actions, adapted for light and dark appearances.
enum FlyColor {
    static let paper = adaptive(0xF2F7F5, 0x101B18)
    static let paperRaised = adaptive(0xFFFFFF, 0x192B25)
    static let paperSunken = adaptive(0xE5F0EA, 0x253830)
    static let highlight = adaptive(0xD5E9DF, 0x30493E)
    static let ink = adaptive(0x182E26, 0xF1F9F4)
    static let muted = adaptive(0x50685C, 0xB9CCC1)
    static let faint = adaptive(0x777C85, 0x81868F)
    static let primary = adaptive(0x154D43, 0xA1DBBE)
    static let accent = adaptive(0x154D43, 0xA1DBBE)
    static let accentLine = adaptive(0x427C68, 0x84BC9F)
    static let accentPressed = adaptive(0x103B33, 0xC2E9D3)
    static let onTime = adaptive(0x365F4D, 0xA2C7AD)
    static let delayed = adaptive(0x79541D, 0xEDBF7C)
    static let cancelled = adaptive(0xBC2737, 0xFF96A0)
    static let active = adaptive(0x214F89, 0xA6CAFA)
    static let outline = adaptive(0x797E87, 0x747983)
    static let outlineVariant = adaptive(0xD4E3DA, 0x324B3D)

    // Status hues for dots, rules and icons (not small text).
    static let onTimeLine = adaptive(0x5E8C76, 0x5E8C76)
    static let delayedLine = adaptive(0xC08A3E, 0xC08A3E)
    static let cancelledLine = adaptive(0xB4545A, 0xB4545A)
    static let activeLine = adaptive(0x427C68, 0x84BC9F)
    static let landedLine = adaptive(0x154D43, 0xA1DBBE)

    // Map surfaces and route markers.
    static let mapOcean = adaptive(0xEDEFF2, 0x141518)
    static let mapLand = adaptive(0xCFD2D7, 0x34373D)
    static let mapGraticule = adaptive(0xDCDFE3, 0x23252A)
    /// Great-circle route: solid where flown, dashed for the rest.
    static let mapRoute = adaptive(0x154D43, 0xA1DBBE)
    /// Airport dots: a paper fill with a blue (`mapAirportRing`) ring.
    static let mapAirport = adaptive(0xFFFFFF, 0x081426)
    static let mapAirportRing = adaptive(0x427C68, 0x84BC9F)
    static let mapPlane = adaptive(0x102342, 0xF2F7FF)

    /// Status text in its tone.
    static func tone(_ tone: FlightStatusTone) -> Color {
        switch tone {
        case .onTime: return onTime
        case .delayed: return delayed
        case .cancelled: return cancelled
        case .active: return active
        case .estimated: return muted
        case .landed: return ink
        }
    }

    /// The tone's base hue: dots, leading rules, the hero tint.
    static func toneLine(_ tone: FlightStatusTone) -> Color {
        switch tone {
        case .onTime: return onTimeLine
        case .delayed: return delayedLine
        case .cancelled: return cancelledLine
        case .active: return activeLine
        case .estimated: return outline
        case .landed: return landedLine
        }
    }

    /// Status pill fill: the hue at 14% (light) / 16% (dark) over the surface, precomputed. Estimated is outline-only.
    /// `.active` doubles as the container behind a "NEW" chip.
    static func pillContainer(_ tone: FlightStatusTone) -> Color {
        switch tone {
        case .onTime: return pillOnTime
        case .delayed: return pillDelayed
        case .cancelled: return pillCancelled
        case .active: return pillActive
        case .estimated: return .clear
        case .landed: return highlight
        }
    }

    /// Text on `pillContainer` (each at least 4.7:1). Estimated uses `muted` on the screen surface.
    static func pillText(_ tone: FlightStatusTone) -> Color {
        switch tone {
        case .onTime: return onTime
        case .delayed: return delayed
        case .cancelled: return cancelled
        case .active: return active
        case .estimated: return muted
        case .landed: return pillLandedText
        }
    }

    private static let pillOnTime = adaptive(0xE8EFEC, 0x222D30)
    private static let pillDelayed = adaptive(0xF6EFE4, 0x322D27)
    private static let pillCancelled = adaptive(0xF4E7E8, 0x30242C)
    private static let pillActive = adaptive(0xE2EDFD, 0x213C5F)
    private static let pillLandedText = adaptive(0x183A64, 0xBEDAFF)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        func rgb(_ hex: UInt32) -> UIColor {
            UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
    }
}

/// The appearance picked in Settings, stored in UserDefaults. `system` follows the phone.
enum Appearance: String, CaseIterable {
    case system, light, dark

    static let storageKey = "appearance"

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Inter scales relative to the user's preferred text size.
enum FlyFont {
    static let name = "Inter-Regular"
    static func text(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        let size: CGFloat
        switch style {
        case .largeTitle: size = 34
        case .title: size = 28
        case .title2: size = 22
        case .title3: size = 20
        case .headline, .body: size = 17
        case .callout: size = 16
        case .subheadline: size = 15
        case .footnote: size = 13
        case .caption: size = 12
        case .caption2: size = 11
        default: size = 17
        }
        return sans(size, weight: weight, relativeTo: style)
    }
    static let statusWord = text(.title3, weight: .semibold)
    static let statusWordSmall = text(.headline, weight: .semibold)
    static let caption = text(.footnote, weight: .semibold)

    static func sans(_ size: CGFloat, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle) -> Font {
        .custom(name, size: size, relativeTo: style).weight(weight)
    }
}

/// Big tabular numerals (countdown, gate, belt, hero times) that still follow Dynamic Type; a fixed
/// `.system(size:)` would not.
struct FlyNumeral: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight

    init(_ base: CGFloat, weight: Font.Weight) {
        _size = ScaledMetric(wrappedValue: base, relativeTo: .largeTitle)
        self.weight = weight
    }

    func body(content: Content) -> some View {
        content.font(.custom(FlyFont.name, fixedSize: size).weight(weight).monospacedDigit())
    }
}

extension View {
    func numeralFont(_ base: CGFloat, weight: Font.Weight = .semibold) -> some View {
        modifier(FlyNumeral(base, weight: weight))
    }
}

/// At least 44 x 44 pt, and the whole frame is tappable (on `.plain` / `.borderless` buttons the padding
/// around the label is otherwise not).
struct HitTarget: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

extension View {
    func hitTarget() -> some View { modifier(HitTarget()) }
}

extension View {
    /// `.refreshable` that runs to the end. iOS cancels the action's task when the action redraws the screen (a
    /// "refreshing" flag is enough), which cancelled the request and read as "Couldn't update flights".
    func pullToRefresh(_ action: @escaping @MainActor () async -> Void) -> some View {
        refreshable { await Task { await action() }.value }
    }
}

struct PaperScreen<Content: View>: View {
    @ViewBuilder var content: () -> Content

    // The paper is a real view, not a background on `content`: a screen whose content is empty while it loads
    // (Add flight) otherwise renders nothing, stays white, and never runs its `.task`.
    var body: some View {
        ZStack(alignment: .top) {
            FlyColor.paper.ignoresSafeArea()
            content()
        }
        .foregroundStyle(FlyColor.ink)
    }
}
