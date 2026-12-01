import FlyTrackCore
import SwiftUI
import UIKit

// Shared motion for the flight screens (docs/design-brief.md "Motion"). Every helper here carries information
// (a time changed, the plane moved, a gate was announced, a card was pressed) and respects Reduce Motion: with it on,
// pulses, parallax, scroll effects, the zoom push and rolling digits are off, and colour changes are instant.

// MARK: - curves

enum FlyMotion {
    /// The brief's ease-out, cubic-bezier(.22, 1, .36, 1): state changes, cross-fades, rolling digits.
    static var standard: Animation { .timingCurve(0.22, 1, 0.36, 1, duration: 0.25) }
    /// The brief's "spring" curve, cubic-bezier(.32, .72, 0, 1): things that rise in 40 pt (search results).
    static var emphasized: Animation { .timingCurve(0.32, 0.72, 0, 1, duration: 0.4) }
    /// Physical movement: the plane on the route line, the flown share filling. Critically damped (no bounce), so it
    /// lands like the brief's spring curve but retargets smoothly if a new position arrives mid-move.
    static var spring: Animation { .spring(duration: 0.4, bounce: 0) }
    /// Press feedback: fast in and out, so it never feels like it blocks the tap.
    static var press: Animation { .timingCurve(0.22, 1, 0.36, 1, duration: 0.15) }
    /// The "Live" ripple: one ring every 1.6 s.
    static var pulse: Animation { .easeOut(duration: 1.6).repeatForever(autoreverses: false) }
}

// MARK: - reduce-motion-aware animation

private struct ReducibleAnimation<Value: Equatable>: ViewModifier {
    let animation: Animation
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

extension View {
    /// `.animation(_:value:)` that is instant with Reduce Motion on.
    func motionAnimation<Value: Equatable>(_ animation: Animation = FlyMotion.standard, value: Value) -> some View {
        modifier(ReducibleAnimation(animation: animation, value: value))
    }

    /// Changed digits roll instead of jumping ("18:25" → "18:40", "Lands in 36 min" → "35 min"). Pass the shown
    /// text (or what it is made from) as `value`. Tabular digits come from the font (`monospacedDigit`).
    func rollingDigits<Value: Equatable>(value: Value) -> some View {
        contentTransition(.numericText()).motionAnimation(FlyMotion.standard, value: value)
    }
}

// MARK: - press feedback

/// Flight cards: scale to 0.98 with a soft contact shadow while pressed. The scale is off with Reduce Motion.
struct PressableCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressableCardBody(configuration: configuration)
    }
}

private struct PressableCardBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let pressed = configuration.isPressed
        // A dark contact shadow in both themes (ink is near-white in dark mode and would glow instead).
        let shadowOpacity = colorScheme == .dark ? 0.4 : 0.12
        return configuration.label
            // As `.plain`: unstyled text stays ink instead of taking the button tint.
            .foregroundStyle(FlyColor.ink)
            .scaleEffect(pressed && !reduceMotion ? 0.98 : 1)
            .shadow(color: Color.black.opacity(pressed ? shadowOpacity : 0), radius: pressed ? 6 : 0, y: pressed ? 2 : 0)
            .animation(reduceMotion ? nil : FlyMotion.press, value: pressed)
    }
}

// MARK: - scroll effects

private struct CardScrollEffect: ViewModifier {
    /// The hero card gets a gentle parallax as it leaves the top; list cards fade and shrink a little at both edges.
    var isHero: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let still = reduceMotion
        let hero = isHero
        return content.scrollTransition(.interactive, axis: .vertical) { effect, phase in
            // -1 (gone off the top) … 0 (fully visible) … 1 (not yet in from the bottom).
            let value: Double = still ? 0 : phase.value
            let leaving: Double = hero ? max(0, -value) : abs(value)
            let fade: Double = 1 - (hero ? 0.4 : 0.3) * leaving
            let scale = CGFloat(1 - (hero ? 0.05 : 0.04) * leaving)
            let lag = CGFloat(hero ? leaving * 28 : 0)
            return effect
                .opacity(fade)
                .scaleEffect(scale)
                .offset(y: lag)
        }
    }
}

extension View {
    /// List cards: fade and scale slightly as they reach the top or bottom edge.
    func cardScrollEffect() -> some View { modifier(CardScrollEffect(isHero: false)) }

    /// The next-flight hero: lags, shrinks and fades a little as it scrolls away (parallax).
    func heroScrollEffect() -> some View { modifier(CardScrollEffect(isHero: true)) }
}

// MARK: - live pulse

private struct PulsingHalo: ViewModifier {
    var color: Color
    var isActive: Bool
    var scale: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Paused in the background and the app switcher: nobody sees it, and it costs battery.
    @Environment(\.scenePhase) private var scenePhase
    @State private var expanded = false

    func body(content: Content) -> some View {
        content.background {
            if isActive && !reduceMotion && scenePhase == .active {
                Circle()
                    .fill(color.opacity(0.4))
                    // Scoped: only the ring's scale and opacity repeat, never the layout around it.
                    .animation(FlyMotion.pulse) { ring in
                        ring
                            .scaleEffect(expanded ? scale : 1)
                            .opacity(expanded ? 0 : 1)
                    }
                    .onAppear { expanded = true }
                    .onDisappear { expanded = false }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    /// A ring that ripples out from behind the view while `isActive` (a live position). Static with Reduce Motion.
    /// At most one pulse per screen (docs/UI_LIVELY_SPEC.md 8.8): the hero on home, the timeline's "now" on detail.
    func pulsingHalo(color: Color = FlyColor.activeLine, isActive: Bool = true, scale: CGFloat = 2.6) -> some View {
        modifier(PulsingHalo(color: color, isActive: isActive, scale: scale))
    }
}

/// The "Live" dot: a solid dot with a ripple while the position is live, plain when `isActive` is false (estimated).
struct PulsingDot: View {
    var color: Color = FlyColor.activeLine
    var size: CGFloat = 7
    var isActive = true

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .pulsingHalo(color: color, isActive: isActive)
            .accessibilityHidden(true)
    }
}

// MARK: - highlight on change

private struct HighlightOnChange<Value: Equatable, S: Shape>: ViewModifier {
    let value: Value
    let isActive: Bool
    let shape: S
    let outset: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var glowing = false

    func body(content: Content) -> some View {
        content
            .overlay {
                shape
                    .stroke(FlyColor.accentLine, lineWidth: 1.5)
                    .shadow(color: FlyColor.accentLine.opacity(0.7), radius: glowing ? 6 : 0)
                    .padding(-outset)
                    .opacity(glowing ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            // Only a change seen on screen glows. Not on appear: a lazy list recreates its cells as they scroll back
            // in, and every NEW chip would flash again; the NEW fill already marks it.
            .onChange(of: value) {
                if isActive { glow() }
            }
    }

    private func glow() {
        guard !reduceMotion else { return }
        withAnimation(FlyMotion.standard) { glowing = true }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            withAnimation(.easeOut(duration: 0.4)) { glowing = false }
        }
    }
}

extension View {
    /// A pearl glow that pulses once when `value` changes on screen while `isActive`: a gate or belt
    /// that was just announced. Nothing with Reduce Motion; the NEW fill still says it.
    func highlightOnChange<Value: Equatable, S: Shape>(
        of value: Value, isActive: Bool, in shape: S, outset: CGFloat = 0
    ) -> some View {
        modifier(HighlightOnChange(value: value, isActive: isActive, shape: shape, outset: outset))
    }

    /// A light tap when a departure gate, arrival gate or baggage belt is announced or changes while the view is on
    /// screen. Not on first show, and not when a value is withdrawn.
    func announcementFeedback(_ info: [FlightInfo]) -> some View {
        modifier(AnnouncementFeedback(values: announcedValues(info)))
    }
}

/// Fires only while the view is on screen (a list covered by a pushed detail stays quiet), and at most once a second
/// app-wide, so one refresh that touches the hero, its list card and the open detail taps once, not three times.
private struct AnnouncementFeedback: ViewModifier {
    let values: [String?]
    @State private var isVisible = false
    @State private var taps = 0

    func body(content: Content) -> some View {
        content
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
            .onChange(of: values) { old, new in
                let announced = zip(old, new).contains { pair in pair.0 != pair.1 && pair.1 != nil }
                guard isVisible, announced, FlyHaptics.claimAnnouncement() else { return }
                taps += 1
            }
            .sensoryFeedback(.impact(weight: .light), trigger: taps)
    }
}

/// Every haptic and VoiceOver announcement of the flight screens goes through here (docs/UI_LIVELY_SPEC.md 8).
/// Timeline toggle: `.selection`; belt revealed: `.success`; live gate / belt change: a light impact, at most once a
/// second; nothing on scroll, minute ticks, countdown changes or first appear. Haptics stay on with Reduce Motion.
@MainActor
enum FlyHaptics {
    static let timelineToggle = SensoryFeedback.selection
    static let beltRevealed = SensoryFeedback.success
    static let liveChange = SensoryFeedback.impact(weight: .light)

    private static var lastTap = Date.distantPast
    private static var announced: Set<String> = []

    /// True (and the slot is taken) when no announcement tap played in the last second.
    static func claimAnnouncement() -> Bool {
        let now = Date()
        guard now.timeIntervalSince(lastTap) > 1 else { return false }
        lastTap = now
        return true
    }

    /// Posts a VoiceOver announcement once per `key` (for example flight and belt) for the app's lifetime.
    static func announceOnce(_ text: String, key: String) {
        guard !announced.contains(key) else { return }
        announced.insert(key)
        UIAccessibility.post(notification: .announcement, argument: text)
    }
}

/// Gate, arrival gate and belt in a fixed order, so the old and new lists line up.
private func announcedValues(_ info: [FlightInfo]) -> [String?] {
    [FlightField.depGate, .arrGate, .baggageBelt].map { field in info.first { $0.field == field }?.value }
}

// MARK: - rise in

private struct RiseIn: ViewModifier {
    var delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        let visible = shown || reduceMotion
        return content
            // Brief: things rise 40 pt. Offset and opacity only, so the list's layout never moves.
            .opacity(visible ? 1 : 0)
            .offset(y: visible ? 0 : 40)
            .onAppear {
                guard !shown else { return }
                if reduceMotion {
                    shown = true
                } else {
                    withAnimation(FlyMotion.emphasized.delay(delay)) { shown = true }
                }
            }
    }
}

extension View {
    /// Fades in and springs up 40 pt the first time it shows (search results). Instant with Reduce Motion.
    func riseIn(delay: Double = 0) -> some View { modifier(RiseIn(delay: delay)) }
}

// MARK: - loading skeleton

struct ShimmerModifier: ViewModifier {
    var isActive = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The sweep runs for 8 s at most, then the bars stay still (a slow network should not burn battery).
    @State private var expired = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if !isActive {
            content
        } else if reduceMotion || expired {
            content.redacted(reason: .placeholder)
        } else {
            content
                .redacted(reason: .placeholder)
                .task {
                    try? await Task.sleep(for: .seconds(8))
                    expired = true
                }
                .mask {
                    // Driven by the clock rather than a repeating animation: nothing else can catch the loop.
                    // 30 frames a second is plenty for a soft sweep.
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                        let period = 1.4
                        let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
                        let center = CGFloat(-0.4 + 1.8 * t)
                        LinearGradient(
                            stops: [
                                .init(color: .black.opacity(0.45), location: 0),
                                .init(color: .black, location: 0.5),
                                .init(color: .black.opacity(0.45), location: 1),
                            ],
                            startPoint: UnitPoint(x: center - 0.35, y: 0.5),
                            endPoint: UnitPoint(x: center + 0.35, y: 0.5)
                        )
                    }
                }
        }
    }
}

extension View {
    /// Placeholder bars with a light sweep across them (static with Reduce Motion).
    func shimmering(_ isActive: Bool = true) -> some View { modifier(ShimmerModifier(isActive: isActive)) }
}

/// Grey bars shaped like the hero and two flight cards, while the list loads the first time. One VoiceOver element
/// that says "Loading…", as the spinner did.
struct FlightListSkeleton: View {
    var cards = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: "Next takeoff · in 2 hr")
                    .font(FlyFont.sans(11, weight: .medium, relativeTo: .caption2))
                Text(verbatim: "Mumbai to Bengaluru")
                    .font(FlyFont.serif(30, relativeTo: .title))
                Text(verbatim: "6E 2341 · Today · 18:25")
                    .font(FlyFont.sans(14, relativeTo: .subheadline))
                Capsule().fill(FlyColor.outlineVariant).frame(height: 2).padding(.top, 10)
            }
            .shimmering()
            .flyCard()
            ForEach(0..<cards, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Circle().fill(FlyColor.outlineVariant).frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: "BOM → BLR").font(FlyFont.sans(17, weight: .medium, relativeTo: .headline))
                            Text(verbatim: "Mumbai to Bengaluru").font(FlyFont.sans(14, relativeTo: .subheadline))
                        }
                    }
                    Text(verbatim: "On time").font(FlyFont.serifItalic(26, relativeTo: .title2))
                    Text(verbatim: "Leaving on time, gate not announced").font(FlyFont.sans(15, relativeTo: .subheadline))
                    HStack {
                        Text(verbatim: "18:25").font(FlyFont.numeral(38))
                        Spacer()
                        Text(verbatim: "20:40").font(FlyFont.numeral(38))
                    }
                }
                .shimmering()
                .flyCard()
            }
        }
        .foregroundStyle(FlyColor.muted)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Loading…"))
    }
}

/// The flight detail while it loads: header, status card and the two airport cards as placeholder bars.
struct FlightDetailSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "IndiGo · Today · Wed, 25 Nov").font(FlyFont.sans(15, relativeTo: .subheadline))
                Text(verbatim: "Mumbai to Bengaluru").font(FlyFont.serif(36, relativeTo: .largeTitle))
            }
            .shimmering()
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: "In the air").font(FlyFont.serifItalic(34, relativeTo: .title2))
                Text(verbatim: "Arriving on time at the gate").font(FlyFont.sans(15, relativeTo: .subheadline))
                Capsule().fill(FlyColor.outlineVariant).frame(height: 4).padding(.top, 6)
            }
            .shimmering()
            .flyCard()
            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: "Departure").font(FlyFont.sans(11, weight: .medium, relativeTo: .caption2))
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: "BOM").font(FlyFont.numeral(30))
                            Text(verbatim: "Mumbai").font(FlyFont.sans(16, weight: .medium, relativeTo: .body))
                        }
                        Spacer()
                        Text(verbatim: "18:25").font(FlyFont.numeral(40))
                    }
                    Text(verbatim: "Terminal 2 · Gate 42B").font(FlyFont.sans(20, weight: .medium, relativeTo: .title3))
                }
                .shimmering()
                .flyCard()
            }
        }
        .foregroundStyle(FlyColor.muted)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Loading…"))
    }
}

// MARK: - zoom from a flight card to its detail

private struct FlightZoomNamespaceKey: EnvironmentKey {
    static var defaultValue: Namespace.ID? { nil }
}

extension EnvironmentValues {
    /// The namespace the flight cards and the detail screen share for the zoom push (set on the NavigationStack).
    var flightZoomNamespace: Namespace.ID? {
        get { self[FlightZoomNamespaceKey.self] }
        set { self[FlightZoomNamespaceKey.self] = newValue }
    }
}

private struct FlightZoomSource: ViewModifier {
    let id: String
    @Environment(\.flightZoomNamespace) private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let cornerRadius: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if let namespace, !reduceMotion {
            content.matchedTransitionSource(id: id, in: namespace) { source in
                source.clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            }
        } else {
            content
        }
    }
}

private struct FlightZoomDestination: ViewModifier {
    let sourceID: String
    let namespace: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceMotion {
            content // plain push
        } else {
            content.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        }
    }
}

extension View {
    /// Marks a flight card as where its detail screen zooms out of (and back into).
    func flightZoomSource(id: String, cornerRadius: CGFloat = 14) -> some View {
        modifier(FlightZoomSource(id: id, cornerRadius: cornerRadius))
    }

    /// The detail screen pushed from a card: zooms out of the card, or a plain push with Reduce Motion.
    func flightZoomDestination(sourceID: String, in namespace: Namespace.ID) -> some View {
        modifier(FlightZoomDestination(sourceID: sourceID, namespace: namespace))
    }
}
