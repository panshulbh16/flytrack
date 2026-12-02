import FlyTrackCore
import SwiftUI
import UIKit

/// "Midnight & Pearl" (docs/UI_LIVELY_SPEC.md 2.1): warm ivory paper and midnight ink in light, deep midnight and
/// ivory ink in dark, a pearl-silver accent for marks, rules and progress only. No green, no gold. Every token resolves
/// per appearance (light, dark). Text tokens meet WCAG AA (4.5:1) on paper, paperRaised and paperSunken.
enum FlyColor {
    /// Screen background. Also the text colour on `primary` fills.
    static let paper = adaptive(0xF7F4EE, 0x0E1117)
    /// Cards and list rows.
    static let paperRaised = adaptive(0xFFFFFF, 0x171B23)
    /// Insets, sunken rows, skeleton bars.
    static let paperSunken = adaptive(0xFBF9F5, 0x1F2430)
    /// Pearl highlight: selected rows, chips, progress tracks, settings icon tiles.
    static let highlight = adaptive(0xD9DCE1, 0x3A404C)
    /// Midnight ink in light, ivory in dark (14.2:1 / 16.3:1).
    static let ink = adaptive(0x1C2433, 0xF2EEE6)
    /// Secondary text, slate (5.5:1 / 8.4:1).
    static let muted = adaptive(0x5B6472, 0xA7ADB8)
    /// Icons and disabled glyphs only. Not text (2.9:1).
    static let faint = adaptive(0x8A909A, 0x6E7583)
    /// App tint and primary button fill: midnight in light, pearl in dark. Text on it is `paper`.
    static let primary = adaptive(0x1C2433, 0xE6E8EC)
    /// Small section captions: slate (they were terracotta).
    static let accent = adaptive(0x5B6472, 0xB4BAC4)
    /// Pearl silver for brand marks, rules, the route arc and progress fills. Not for small text in light (2.7:1).
    static let accentLine = adaptive(0x8E96A3, 0xB4BAC4)
    /// `accentLine` while pressed.
    static let accentPressed = adaptive(0x737B88, 0xC9CED6)
    /// Status text (each AA on paper and on its pill): sage, amber, muted rose.
    static let onTime = adaptive(0x46725E, 0x7FB39A)
    static let delayed = adaptive(0x855B22, 0xD9A65E)
    static let cancelled = adaptive(0xA0464C, 0xD9848A)
    /// Check-in open, boarding, in the air: dusk blue text.
    static let active = adaptive(0x40639A, 0x8AA8D6)
    /// 1 pt borders that must be seen (3:1 on every surface): the "Estimated" chip, hollow timeline dots.
    static let outline = adaptive(0x7F8794, 0x666E7C)
    /// Decorative hairlines only.
    static let outlineVariant = adaptive(0xE4E6EA, 0x2A303C)

    // Status hues for dots, rules and icons (not small text).
    static let onTimeLine = adaptive(0x5E8C76, 0x5E8C76)
    static let delayedLine = adaptive(0xC08A3E, 0xC08A3E)
    static let cancelledLine = adaptive(0xB4545A, 0xB4545A)
    static let activeLine = adaptive(0x4A6FA5, 0x4A6FA5)
    static let landedLine = adaptive(0x1C2433, 0xE6E8EC)

    // Map (same values as Android's FlightMapStyle).
    static let mapOcean = adaptive(0xE9EBEF, 0x141821)
    static let mapLand = adaptive(0xC9CED6, 0x2A303C)
    static let mapGraticule = adaptive(0xDDE0E5, 0x1F2430)
    /// Great-circle route: solid where flown, dashed for the rest.
    static let mapRoute = adaptive(0x1C2433, 0xE6E8EC)
    /// Airport dots: a paper fill with a pearl (`mapAirportRing`) ring.
    static let mapAirport = adaptive(0xFFFFFF, 0x0E1117)
    static let mapAirportRing = adaptive(0x8E96A3, 0xB4BAC4)
    static let mapPlane = adaptive(0x1C2433, 0xF2EEE6)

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
    private static let pillActive = adaptive(0xE6EBF2, 0x1F2838)
    private static let pillLandedText = adaptive(0x1C2433, 0xE6E8EC)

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

/// docs/UI_FRIENDLY_PASS.md 1: one font, the phone's own (SF Pro), through text styles so Dynamic Type works.
/// Hierarchy comes only from size and weight. No slanted type and no bundled typeface anywhere.
enum FlyFont {
    /// The system font at a text style: scales with Dynamic Type. The only way to set type in the app.
    static func text(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        .system(style, weight: weight)
    }

    /// "Delayed", "On time" on a card.
    static let statusWord = Font.title3.weight(.semibold)
    /// The status word in list rows and widgets.
    static let statusWordSmall = Font.headline
    /// Section captions: sentence case, no letter-spacing.
    static let caption = Font.footnote.weight(.semibold)

    /// Migration shim: keeps the existing `sans(_:weight:relativeTo:)` call sites compiling. The size is
    /// ignored; the text style decides it, so Dynamic Type works (open issue U2). New code calls `text(_:weight:)`.
    static func sans(_ size: CGFloat, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle) -> Font {
        .system(style, weight: weight)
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
        content.font(.system(size: size, weight: weight).monospacedDigit())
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
