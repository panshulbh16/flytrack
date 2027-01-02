import FlyTrackCore
import SwiftUI

// Shared flight UI for the three core screens (flight list, Add flight, flight detail), drawn after Android's
// FlightCard.kt / NextFlightCard.kt / AddFlightResults.kt and docs/design-brief.md. Views only: the wording helpers
// at the bottom turn FlyTrackCore's typed presentation values (Presentation.swift) into text.

// MARK: - surfaces

/// The one card style (docs/UI_LIVELY_SPEC.md 2.3): 14 pt corners, a 1 pt hairline, and in light mode a soft midnight
/// shadow. Dark mode has no shadows: the surface steps up from the paper instead.
private struct FlyCardStyle: ViewModifier {
    var padding: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FlyColor.paperRaised, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(FlyColor.outlineVariant, lineWidth: 1))
            .shadow(color: shadowColor.opacity(colorScheme == .dark ? 0 : 0.04), radius: 8, y: 2)
    }
}

/// The hero: 20 pt corners, 20 pt padding, a deeper shadow in light mode, and a quiet phase tint. Active and delayed
/// blend 5% of their hue into the card; landed sits on pearl; active, delayed and cancelled add a 3 pt leading rule in
/// their hue. The status word stays the non-colour cue.
private struct HeroCardStyle: ViewModifier {
    var tint: FlightStatusTone?
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        content
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    shape.fill(FlyColor.paperRaised)
                    if let wash { shape.fill(wash) }
                }
            }
            .overlay(alignment: .leading) {
                if let rule {
                    Rectangle().fill(rule).frame(width: 3).padding(.vertical, 20).accessibilityHidden(true)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(FlyColor.outlineVariant, lineWidth: 1))
            .shadow(color: shadowColor.opacity(colorScheme == .dark ? 0 : 0.08), radius: 18, y: 8)
    }

    private var wash: Color? {
        switch tint {
        case .active?, .delayed?: FlyColor.toneLine(tint ?? .active).opacity(0.05)
        case .landed?: FlyColor.highlight.opacity(0.5)
        default: nil
        }
    }

    private var rule: Color? {
        switch tint {
        case .active?, .delayed?, .cancelled?: FlyColor.toneLine(tint ?? .active)
        default: nil
        }
    }
}

/// Midnight #1C2433, the shadow colour in light mode.
private let shadowColor = Color(red: 0x1C / 255, green: 0x24 / 255, blue: 0x33 / 255)

extension View {
    /// A raised card: `paperRaised`, 14 pt corners, a decorative hairline, a soft shadow in light mode.
    func flyCard(padding: CGFloat = 16) -> some View {
        modifier(FlyCardStyle(padding: padding))
    }

    /// The one hero card per screen, tinted for its phase (nil = plain).
    func heroCard(tint: FlightStatusTone?) -> some View {
        modifier(HeroCardStyle(tint: tint))
    }
}

/// The language the app runs in (English), for weekday and month names ("Thu, 10 Dec"). Clock times stay ASCII.
var appLocale: Locale {
    Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
}

/// Section caption in sentence case, footnote semibold, no letter-spacing ("Later", "Departure"). Slate by default.
struct FlyCaption: View {
    var text: String
    var color: Color = FlyColor.accent

    var body: some View {
        Text(text)
            .font(FlyFont.caption)
            .foregroundStyle(color)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Decorative 1 pt rule between parts of a card.
struct Hairline: View {
    var color: Color = FlyColor.outlineVariant

    var body: some View {
        Rectangle().fill(color).frame(height: 1).accessibilityHidden(true)
    }
}

/// A 44 pt circle around the plane, aware of the phase: a pearl ring before the day, the active hue's tint from
/// check-in to the air (tilted for take-off in the air), pearl fill once landed, and no ring for past flights.
/// Decorative: the status word carries the meaning.
struct PlaneBadge: View {
    var phase: FlightPhase
    var isPast = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .regular))
            .foregroundStyle(isPast ? FlyColor.muted : glyph)
            // SF `airplane` points east; tilt it up (more steeply in the air).
            .rotationEffect(.degrees(symbol == "airplane" ? (phase == .inAir ? -65 : -45) : 0))
            .frame(width: 44, height: 44)
            .background(isPast ? Color.clear : fill, in: Circle())
            .overlay(Circle().stroke(isPast ? Color.clear : ring, lineWidth: 1))
            .accessibilityHidden(true)
    }

    private var isActive: Bool { phase == .checkIn || phase == .boarding || phase == .inAir }

    private var glyph: Color {
        switch phase {
        case .cancelled, .diverted: FlyColor.cancelled
        default: isActive ? FlyColor.active : FlyColor.ink
        }
    }

    private var fill: Color {
        if isActive { return FlyColor.pillContainer(.active) }
        if phase == .landed { return FlyColor.highlight }
        return .clear
    }

    private var ring: Color {
        if isActive { return FlyColor.activeLine }
        if phase == .cancelled || phase == .diverted { return FlyColor.cancelledLine }
        return FlyColor.highlight
    }

    private var symbol: String {
        switch phase {
        case .landed: "airplane.arrival"
        case .cancelled, .diverted: "exclamationmark.triangle"
        case .upcoming, .checkIn, .boarding, .inAir: "airplane"
        }
    }
}

/// "In the air" in a filled capsule of the status tone. Estimated is outline-only.
struct StatusPill: View {
    var text: String
    var tone: FlightStatusTone

    var body: some View {
        Text(text)
            // "Expected" is said by the word, not the style: one font for every tone (docs/UI_FRIENDLY_PASS.md 1.3).
            .font(FlyFont.text(.footnote, weight: .medium))
            .foregroundStyle(FlyColor.pillText(tone))
            .contentTransition(.opacity)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(FlyColor.pillContainer(tone), in: Capsule())
            .overlay(Capsule().stroke(tone == .estimated ? FlyColor.outline : Color.clear, lineWidth: 1))
            // A status change cross-fades the word and the pill colour (instant with Reduce Motion).
            .motionAnimation(FlyMotion.standard, value: tone)
            .motionAnimation(FlyMotion.standard, value: text)
    }
}

/// "Gate 42B": label and value in one capsule. A value that just changed is filled and badged "NEW".
struct InfoChip: View {
    var text: String
    var isNew: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
                .font(FlyFont.sans(13, weight: isNew ? .semibold : .medium, relativeTo: .footnote))
                .lineLimit(1)
            if isNew {
                Text(String(localized: "New"))
                    .font(FlyFont.sans(11, weight: .medium, relativeTo: .caption2))
            }
        }
        .foregroundStyle(isNew ? FlyColor.pillText(.active) : FlyColor.ink)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(isNew ? FlyColor.pillContainer(.active) : Color.clear, in: Capsule())
        .overlay(Capsule().stroke(isNew ? FlyColor.activeLine : FlyColor.outline, lineWidth: 1))
        .contentTransition(.opacity)
        .motionAnimation(FlyMotion.standard, value: text)
        .motionAnimation(FlyMotion.standard, value: isNew)
        // A gate or belt that was just announced glows once in pearl.
        .highlightOnChange(of: text, isActive: isNew, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isNew ? String(localized: "\(text), just announced") : text)
    }
}

/// Terminal, gate and belt chips for the flight card. Only fields with a value; wraps to a column when the row does
/// not fit (large text).
struct InfoChipRow: View {
    var info: [FlightInfo]

    private struct Chip: Hashable {
        var field: FlightField
        var text: String
        var isNew: Bool
    }

    private var chips: [Chip] {
        info.compactMap { item in item.value.map { Chip(field: item.field, text: infoChipText(item.field, $0), isNew: item.isNew) } }
    }

    var body: some View {
        // Keyed by field, not text: a gate change updates the same chip (so it can glow) instead of replacing it.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ForEach(chips, id: \.field) { InfoChip(text: $0.text, isNew: $0.isNew) }
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(chips, id: \.field) { InfoChip(text: $0.text, isNew: $0.isNew) }
            }
        }
        .announcementFeedback(info)
    }

    static func hasChips(_ info: [FlightInfo]) -> Bool { info.contains { $0.value != nil } }
}

// MARK: - route and times

/// "BOM ——✈—— BLR": the share flown, from the times (next-flight card). Spoken as one sentence.
/// The plane glides to its new place whenever the share flown moves on screen; with a live position
/// (`source == .live`) a ring ripples out from it. An estimate stays still.
struct RouteProgressLine: View {
    var progress: Double
    var depCode: String
    var arrCode: String
    var source: PositionSource? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The share the line draws: nil (= `progress`) until the line first shows, then it follows `progress` with a spring.
    @State private var drawn: Double?

    var body: some View {
        let flown = min(1, max(0, progress))
        // First show draws the plane in place (no fly-in every time the card is built); later moves glide.
        let shown = drawn ?? flown
        HStack(spacing: 8) {
            Text(verbatim: depCode)
                .font(FlyFont.sans(12, weight: .medium, relativeTo: .caption))
                .foregroundStyle(FlyColor.muted)
            GeometryReader { geo in
                let plane: CGFloat = 18
                let x = max(0, geo.size.width - plane) * CGFloat(shown)
                ZStack(alignment: .leading) {
                    Capsule().fill(FlyColor.outline).frame(height: 2)
                    Capsule().fill(FlyColor.accentLine).frame(width: x + plane / 2, height: 2)
                    Image(systemName: "airplane")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(FlyColor.accentLine)
                        .frame(width: plane, height: plane)
                        .background(FlyColor.paperRaised, in: Circle())
                        .pulsingHalo(isActive: source == .live, scale: 2.2)
                        .offset(x: x)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .frame(height: 18)
            Text(verbatim: arrCode)
                .font(FlyFont.sans(12, weight: .medium, relativeTo: .caption))
                .foregroundStyle(FlyColor.muted)
        }
        // Pin the drawn share on first show (no fly-in), so the very first change glides from there instead of
        // jumping: with `drawn` still nil the body would already draw the new `progress` before onChange runs.
        .onAppear { if drawn == nil { drawn = flown } }
        .onChange(of: flown) { _, new in
            if reduceMotion {
                drawn = new
            } else {
                withAnimation(FlyMotion.spring) { drawn = new }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "About \(Int((flown * 100).rounded())) percent of the way from \(depCode) to \(arrCode)"))
    }
}

/// The hero's route (docs/UI_LIVELY_SPEC.md 5.3): a quadratic arc between two airport rings, solid midnight where
/// flown, dashed pearl for the rest, and the plane on the curve turned to its tangent. Before departure the plane
/// waits at the origin. Only the plane moves, with the critically damped spring (instant with Reduce Motion).
/// Decorative: the times row and the countdown say the same in words.
struct RouteArc: View {
    var progress: Double
    var depCode: String
    var arrCode: String
    var height: CGFloat = 48
    var showsCodes = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn: Double?

    var body: some View {
        let target = min(1, max(0, progress))
        let shown = drawn ?? target
        VStack(spacing: 4) {
            GeometryReader { geo in
                let ring = RouteArcShape.ring
                let (start, control, end) = RouteArcShape.points(in: CGRect(origin: .zero, size: geo.size))
                ZStack(alignment: .topLeading) {
                    RouteArcShape()
                        .stroke(FlyColor.accentLine, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 4]))
                    // `trim` animates with the spring, so the flown line grows along the curve.
                    RouteArcShape()
                        .trim(from: 0, to: shown)
                        .stroke(FlyColor.ink, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    airportRing(ring).position(start)
                    airportRing(ring).position(end)
                    let point = quadPoint(start, control, end, shown)
                    let tangent = quadTangent(start, control, end, shown)
                    Image(systemName: "airplane")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(FlyColor.ink)
                        .rotationEffect(.radians(atan2(tangent.y, tangent.x)))
                        .background(Circle().fill(FlyColor.paperRaised).frame(width: 22, height: 22))
                        .position(point)
                }
            }
            .frame(height: height)
            if showsCodes {
                HStack {
                    Text(verbatim: depCode)
                    Spacer()
                    Text(verbatim: arrCode)
                }
                .font(FlyFont.sans(12, weight: .medium, relativeTo: .caption))
                .foregroundStyle(FlyColor.muted)
            }
        }
        .onAppear { if drawn == nil { drawn = target } }
        .onChange(of: target) { _, new in
            if reduceMotion {
                drawn = new
            } else {
                withAnimation(FlyMotion.spring) { drawn = new }
            }
        }
        .accessibilityHidden(true)
    }

    private func airportRing(_ size: CGFloat) -> some View {
        Circle()
            .fill(FlyColor.paperRaised)
            .overlay(Circle().stroke(FlyColor.accentLine, lineWidth: 1.5))
            .frame(width: size, height: size)
    }

    private func quadPoint(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ t: Double) -> CGPoint {
        let t = CGFloat(t)
        let u = 1 - t
        return CGPoint(x: u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x, y: u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y)
    }

    private func quadTangent(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ t: Double) -> CGPoint {
        let t = CGFloat(t)
        return CGPoint(x: 2 * (1 - t) * (p1.x - p0.x) + 2 * t * (p2.x - p1.x), y: 2 * (1 - t) * (p1.y - p0.y) + 2 * t * (p2.y - p1.y))
    }
}

/// The arc of `RouteArc`: from the left ring to the right ring, the control point 28% of the width above the chord.
struct RouteArcShape: Shape {
    static let ring: CGFloat = 8

    static func points(in rect: CGRect) -> (CGPoint, CGPoint, CGPoint) {
        let start = CGPoint(x: rect.minX + ring / 2 + 1, y: rect.maxY - ring / 2 - 1)
        let end = CGPoint(x: rect.maxX - ring / 2 - 1, y: start.y)
        // 28% of the width above the chord, but the arc's peak (half the control offset) stays inside the frame:
        // on a wide card (large phones, iPad, landscape) the plane would otherwise ride up into the numeral above.
        let lift = min(rect.width * 0.28, max(0, 2 * (start.y - rect.minY - 2)))
        let control = CGPoint(x: rect.midX, y: start.y - lift)
        return (start, control, end)
    }

    func path(in rect: CGRect) -> Path {
        let (start, control, end) = Self.points(in: rect)
        var path = Path()
        path.move(to: start)
        path.addQuadCurve(to: end, control: control)
        return path
    }
}

/// One end of a flight: code caption, the big airport-local time (+1 for the next day), the struck-through old
/// time when it moved, and how sure the time is.
struct TimeColumn: View {
    var code: String
    var time: FlightTimeModel?
    var isDeparture: Bool
    var alignment: HorizontalAlignment = .leading
    var numeralSize: CGFloat = 38
    var showsCode = true

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            if showsCode {
                Text(verbatim: code)
                    .font(FlyFont.sans(11, weight: .medium, relativeTo: .caption2))
                    .foregroundStyle(FlyColor.muted)
            }
            HStack(alignment: .top, spacing: 2) {
                Text(verbatim: time?.time ?? "--:--")
                    .numeralFont(numeralSize)
                    .tracking(-1)
                    .foregroundStyle(time == nil ? FlyColor.muted : FlyColor.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    // A moved time rolls to its new digits.
                    .contentTransition(.numericText())
                if let offset = time?.dayOffset, offset != 0 {
                    Text(verbatim: offset > 0 ? "+\(offset)" : "\(offset)")
                        .font(FlyFont.sans(12, weight: .medium, relativeTo: .caption))
                        .foregroundStyle(FlyColor.accent)
                        .padding(.top, 4)
                }
            }
            if let time {
                HStack(spacing: 6) {
                    if let old = time.replacedTime {
                        Text(verbatim: old)
                            .font(FlyFont.sans(14, relativeTo: .footnote))
                            .monospacedDigit()
                            .strikethrough()
                            .foregroundStyle(FlyColor.muted)
                    }
                    Text(timeKindText(time.kind, isDeparture: isDeparture))
                        .font(FlyFont.sans(13, relativeTo: .footnote))
                        .foregroundStyle(FlyColor.muted)
                        .contentTransition(.opacity)
                }
            }
        }
        // The new time rolls in, the struck-through old time and "+1" fade in (instant with Reduce Motion).
        .motionAnimation(FlyMotion.standard, value: time)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenTime(code: code, time: time, isDeparture: isDeparture))
    }
}

/// Departure time, flight time, arrival time. Stacks at accessibility text sizes, where two 38 pt times cannot sit
/// side by side.
struct FlightTimesRow: View {
    var card: FlightCard
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                TimeColumn(code: card.depCode, time: card.departure, isDeparture: true, numeralSize: 28)
                if let duration = card.duration { durationLabel(duration) }
                TimeColumn(code: card.arrCode, time: card.arrival, isDeparture: false, numeralSize: 28)
            }
        } else {
            HStack(alignment: .top, spacing: 8) {
                TimeColumn(code: card.depCode, time: card.departure, isDeparture: true)
                    .layoutPriority(1)
                VStack(spacing: 4) {
                    if let duration = card.duration {
                        durationLabel(duration)
                        Hairline(color: FlyColor.outline)
                    }
                }
                .padding(.top, 24)
                .frame(maxWidth: .infinity)
                TimeColumn(code: card.arrCode, time: card.arrival, isDeparture: false, alignment: .trailing)
                    .layoutPriority(1)
            }
        }
    }

    private func durationLabel(_ duration: TimeInterval) -> some View {
        Text(verbatim: durationParts(duration).format())
            .font(FlyFont.sans(12, weight: .medium, relativeTo: .caption))
            .foregroundStyle(FlyColor.muted)
            .monospacedDigit()
            .lineLimit(1)
            .rollingDigits(value: duration)
            .accessibilityLabel(String(localized: "Flight time \(remainingText(duration))"))
    }
}

// MARK: - flight list

/// The status word (semibold system font) in its tone, the plain-language line, and the short countdown in dusk blue.
struct FlightStatusBlock: View {
    var card: FlightCard
    var wordSize: CGFloat = 26

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // A status change cross-fades the word and its colour; the countdown's digits roll.
            Text(statusWord(card.statusWord))
                .font(wordSize >= 22 ? FlyFont.statusWord : FlyFont.statusWordSmall)
                .foregroundStyle(FlyColor.tone(card.tone))
                .contentTransition(.opacity)
                .motionAnimation(FlyMotion.standard, value: card.statusWord)
                .motionAnimation(FlyMotion.standard, value: card.tone)
            Text(statusLineText(card.statusLine, arrCity: card.arrCity))
                .font(FlyFont.sans(15, relativeTo: .subheadline))
                .foregroundStyle(FlyColor.ink)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
                .motionAnimation(FlyMotion.standard, value: card.statusLine)
            if let countdown = countdownSentence(card.countdown) {
                Text(countdown)
                    .font(FlyFont.sans(15, weight: .medium, relativeTo: .subheadline))
                    .foregroundStyle(FlyColor.active)
                    .monospacedDigit()
                    .rollingDigits(value: countdown)
                    .padding(.top, 2)
            }
        }
    }
}

/// The flight card in the list (Android FlightCard): route header, status, times, chips, footnote.
struct FlightCardView: View {
    var card: FlightCard
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    PlaneBadge(phase: card.phase)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "\(card.depCode) → \(card.arrCode)")
                            .font(FlyFont.sans(17, weight: .medium, relativeTo: .headline))
                            .foregroundStyle(FlyColor.ink)
                        Text(String(localized: "\(card.depCity) to \(card.arrCity)"))
                            .font(FlyFont.sans(14, relativeTo: .subheadline))
                            .foregroundStyle(FlyColor.muted)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                FlightStatusBlock(card: card)
                // Airborne, or estimated airborne while offline (P2 contract section 5): Live / Estimated chip.
                if let progress = card.progress {
                    FlightProgressLine(
                        progress: progress, source: card.progressSource,
                        remaining: card.progressArrival.map { max(0, $0.timeIntervalSince(card.asOf)) }
                    )
                }
                Hairline()
                FlightTimesRow(card: card)
                if InfoChipRow.hasChips(card.info) {
                    InfoChipRow(info: card.info)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        footnote(flightFootnote(card))
                        Spacer(minLength: 0)
                        if let updatedAt = card.updatedAt { footnote(updatedText(updatedAt, asOf: card.asOf)) }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        footnote(flightFootnote(card))
                        if let updatedAt = card.updatedAt { footnote(updatedText(updatedAt, asOf: card.asOf)) }
                    }
                }
            }
            .flyCard()
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(PressableCardStyle())
        .accessibilityLabel(spokenCard(card))
        .accessibilityValue(card.progress.map { String(localized: "\(Int(($0 * 100).rounded())) percent flown") } ?? "")
    }

    private func footnote(_ text: String) -> some View {
        // No line limit: the stacked fallback of the footer wraps at large text sizes instead of cutting the date.
        Text(verbatim: text)
            .font(FlyFont.sans(12, relativeTo: .caption))
            .foregroundStyle(FlyColor.muted)
            .monospacedDigit()
            .rollingDigits(value: text)
    }
}

// MARK: - Add flight

/// A labelled input for the Add flight form: label above, an outlined field, helper or error text below.
struct LabeledInput<Field: View>: View {
    var label: String
    var helper: String?
    var error: String?
    /// Shown in green with a tick (for example "We'll look for 6E 2341.").
    var confirmation: String?
    @ViewBuilder var field: () -> Field

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(FlyFont.sans(13, weight: .medium, relativeTo: .footnote))
                .foregroundStyle(FlyColor.muted)
                .accessibilityHidden(true) // the field's own label says the same
            field()
                .font(FlyFont.sans(17, relativeTo: .body))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(FlyColor.paper, in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(error == nil ? FlyColor.outline : FlyColor.cancelled, lineWidth: 1))
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.cancelled)
            } else if let confirmation {
                Label(confirmation, systemImage: "checkmark")
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.onTime)
            } else if let helper {
                Text(helper)
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
            }
        }
        .padding(.vertical, 4)
    }
}

/// The full-width search button of both Add flight tabs ("Search flight", "Search departures"). Put it in a list row
/// with a clear background and no insets.
struct SearchActionButton: View {
    var title: String
    var busy: Bool
    var disabled: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                // The magnifier morphs into a spinner in the same slot and the label cross-fades, so the
                // button keeps its size while it searches.
                ZStack {
                    if busy {
                        ProgressView().tint(FlyColor.paper)
                            .transition(.opacity.combined(with: .scale(scale: 0.6)))
                    } else {
                        Image(systemName: "magnifyingglass")
                            .accessibilityHidden(true)
                            .transition(.opacity.combined(with: .scale(scale: 0.6)))
                    }
                }
                .frame(width: 22, height: 22)
                Text(busy ? String(localized: "Searching…") : title)
                    .contentTransition(.opacity)
            }
            .font(FlyFont.sans(17, weight: .medium, relativeTo: .headline))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .motionAnimation(FlyMotion.standard, value: busy)
        }
        .buttonStyle(.borderedProminent)
        // 6 pt corners for buttons (docs/design-brief.md "Shapes"), as Android's full-width search buttons.
        .buttonBorderShape(.roundedRectangle(radius: 6))
        .controlSize(.large)
        .foregroundStyle(FlyColor.paper)
        .disabled(disabled)
    }
}

/// One date chip of Add flight ("Today", "Tomorrow", "Other date"). Bordered, or a tap anywhere in the Form row fires
/// every button in it. The picked day is filled (Android's selected chip); PaperScreen's ink foreground would
/// otherwise win over the tint.
struct DayChip: View {
    var title: String
    var selected: Bool
    var disabled: Bool
    var systemImage: String?
    var action: () -> Void

    var body: some View {
        if selected {
            Button(action: action) { label }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .foregroundStyle(FlyColor.paper)
                .font(FlyFont.sans(15, weight: .semibold, relativeTo: .subheadline))
                .disabled(disabled)
                .accessibilityAddTraits(.isSelected)
        } else {
            Button(action: action) { label }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .foregroundStyle(FlyColor.ink)
                .font(FlyFont.sans(15, weight: .medium, relativeTo: .subheadline))
                .disabled(disabled)
        }
    }

    @ViewBuilder private var label: some View {
        if let systemImage {
            Label(title, systemImage: systemImage)
        } else {
            Text(title)
        }
    }
}

/// One search result (Android "Is this your flight?"): route, cities, departs / arrives, terminal, aircraft and
/// status, with a primary Track button.
struct SearchResultCard: View {
    var leg: Flight
    var actionTitle: String
    var actionImage: String = "plus"
    var busy: Bool
    var disabled: Bool
    var problem: String?
    /// The problem is the free plan's limit (not an error): the accent colour and "See Pro plans".
    var openPaywall: (() -> Void)? = nil
    /// Tracked: the icon turns into a bouncing checkmark just before the screen opens the flight.
    var done = false
    var action: () -> Void

    var body: some View {
        let card = leg.card(now: Date())
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                PlaneBadge(phase: card.phase)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\(card.depCode) → \(card.arrCode)")
                        .font(FlyFont.sans(22, weight: .medium, relativeTo: .title2))
                        .accessibilityLabel(String(localized: "\(card.depCity) to \(card.arrCity)"))
                    Text(String(localized: "\(card.depCity) to \(card.arrCity)"))
                        .font(FlyFont.sans(15, relativeTo: .subheadline))
                        .foregroundStyle(FlyColor.muted)
                        .accessibilityHidden(true)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    endColumn(String(localized: "Departs"), time: card.departure, isDeparture: true, code: card.depCode)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    endColumn(String(localized: "Arrives"), time: card.arrival, isDeparture: false, code: card.arrCode)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 10) {
                    endColumn(String(localized: "Departs"), time: card.departure, isDeparture: true, code: card.depCode)
                    endColumn(String(localized: "Arrives"), time: card.arrival, isDeparture: false, code: card.arrCode)
                }
            }
            Text(verbatim: ([card.airlineName, card.designator, card.duration.map { durationParts($0).format() }] as [String?])
                .compactMap { $0 }
                .joined(separator: " · "))
                .font(FlyFont.sans(14, relativeTo: .subheadline))
                .foregroundStyle(FlyColor.muted)
            let extras: [String] = ([
                leg.value(of: .depTerminal).map { String(localized: "Terminal \($0)") },
                leg.aircraftModel?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyText,
            ] as [String?]).compactMap { $0 }
            if !extras.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { ForEach(extras, id: \.self) { InfoChip(text: $0) } }
                    VStack(alignment: .leading, spacing: 8) { ForEach(extras, id: \.self) { InfoChip(text: $0) } }
                }
            }
            HStack(alignment: .center) {
                Text(statusWord(card.statusWord))
                    .font(FlyFont.text(.title2, weight: .semibold))
                    .foregroundStyle(FlyColor.tone(card.tone))
                Spacer(minLength: 8)
                Button(action: action) {
                    HStack(spacing: 6) {
                        // One fixed slot, so the button keeps its width as the icon becomes a spinner and a tick.
                        ZStack {
                            if busy && !done {
                                ProgressView().tint(FlyColor.paper)
                                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
                            } else {
                                Image(systemName: done ? "checkmark" : actionImage)
                                    .symbolEffect(.bounce, value: done)
                                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(width: 22, height: 22)
                        Text(actionTitle)
                    }
                    .motionAnimation(FlyMotion.standard, value: busy)
                    .motionAnimation(FlyMotion.standard, value: done)
                    .font(FlyFont.sans(16, weight: .medium, relativeTo: .body))
                    .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 6))
                .controlSize(.large)
                .foregroundStyle(FlyColor.paper)
                .disabled(disabled)
                .hitTarget()
            }
            if let problem {
                Label(problem, systemImage: openPaywall == nil ? "exclamationmark.circle" : "star.circle")
                    .font(FlyFont.sans(14, relativeTo: .footnote))
                    .foregroundStyle(openPaywall == nil ? FlyColor.cancelled : FlyColor.accent)
                if let openPaywall {
                    Button(String(localized: "See Pro plans"), action: openPaywall)
                        .hitTarget()
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func endColumn(_ title: String, time: FlightTimeModel?, isDeparture: Bool, code: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // The time column says "Departure DEL: 18:25" itself; the caption is for the eye only.
            FlyCaption(text: title, color: FlyColor.muted)
                .accessibilityHidden(true)
            TimeColumn(code: code, time: time, isDeparture: isDeparture, numeralSize: 28, showsCode: false)
            if let date = time?.date {
                Text(verbatim: FlightTimeFormat.weekdayDayMonth(date))
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// A search that did not give results: a title, what to do, in the tone of the problem.
struct InlineNotice: View {
    var title: String
    var message: String?
    var systemImage: String = "exclamationmark.circle"
    var color: Color = FlyColor.cancelled

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 20))
                .foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(FlyFont.sans(16, weight: .medium, relativeTo: .headline))
                    .foregroundStyle(FlyColor.ink)
                if let message {
                    Text(message)
                        .font(FlyFont.sans(14, relativeTo: .subheadline))
                        .foregroundStyle(FlyColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - flight detail

/// DEPARTURE / ARRIVAL: code and city, the big time with the struck-through old time, and Terminal / Gate /
/// Check-in desk (or Belt) as label-over-value cells. A field not announced yet is a muted dash.
struct LegCard: View {
    var title: String
    var end: EndpointModel
    var isDeparture: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            FlyCaption(text: title)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    place.frame(maxWidth: .infinity, alignment: .leading)
                    TimeColumn(code: end.code, time: end.time, isDeparture: isDeparture, alignment: .trailing, numeralSize: 40, showsCode: false)
                }
                VStack(alignment: .leading, spacing: 8) {
                    place
                    TimeColumn(code: end.code, time: end.time, isDeparture: isDeparture, numeralSize: 34, showsCode: false)
                }
            }
            if let date = end.time?.date {
                Text(verbatim: FlightTimeFormat.weekdayDayMonth(date))
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
            }
            if !end.info.isEmpty {
                Hairline()
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(end.info, id: \.field) { InfoCell(info: $0).frame(maxWidth: .infinity, alignment: .leading) }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(end.info, id: \.field) { InfoCell(info: $0) }
                    }
                }
                .announcementFeedback(end.info)
            }
        }
        .flyCard()
    }

    private var place: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: end.code)
                .numeralFont(30)
                .foregroundStyle(FlyColor.ink)
                .accessibilityLabel(Text(verbatim: "\(title) \(end.city), \(end.code)"))
            Text(verbatim: end.city)
                .font(FlyFont.sans(16, weight: .medium, relativeTo: .body))
                .accessibilityHidden(true)
            if let name = end.airportName, name != end.city {
                Text(verbatim: name)
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(FlyColor.muted)
                    .lineLimit(2)
            }
        }
    }
}

/// "GATE" over "42B" (or a muted dash when not announced), with a NEW badge when it just changed.
struct InfoCell: View {
    var info: FlightInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FlyCaption(text: infoLabel(info.field), color: FlyColor.muted)
                .accessibilityRemoveTraits(.isHeader)
            HStack(spacing: 6) {
                Text(verbatim: info.value ?? "–")
                    .font(FlyFont.sans(20, weight: .medium, relativeTo: .title3))
                    .foregroundStyle(info.value == nil ? FlyColor.muted : FlyColor.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .contentTransition(.numericText())
                if info.isNew, info.value != nil {
                    Text(String(localized: "New"))
                        .font(FlyFont.sans(11, weight: .medium, relativeTo: .caption2))
                        .foregroundStyle(FlyColor.pillText(.active))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(FlyColor.pillContainer(.active), in: Capsule())
                        .transition(.opacity)
                }
            }
            .motionAnimation(FlyMotion.standard, value: info)
            // Just announced: the value glows once in pearl.
            .highlightOnChange(
                of: info.value, isActive: info.isNew && info.value != nil, in: RoundedRectangle(cornerRadius: 6), outset: 4
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenInfo(info))
    }
}

/// PNR · Seat · Cabin with an edit action. Values are passed already worded (cabin name).
struct BookingCard: View {
    var pnr: String?
    var seat: String?
    var cabin: String?
    var edit: () -> Void

    private var isEmpty: Bool { pnr == nil && seat == nil && cabin == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                FlyCaption(text: String(localized: "Your booking"))
                Spacer()
                if !isEmpty {
                    Button(String(localized: "Edit booking details"), systemImage: "pencil", action: edit)
                        .labelStyle(.iconOnly)
                        .foregroundStyle(FlyColor.primary)
                        .hitTarget()
                }
            }
            if isEmpty {
                Text(String(localized: "Keep your PNR and seat with the flight. Only you see them."))
                    .font(FlyFont.sans(14, relativeTo: .subheadline))
                    .foregroundStyle(FlyColor.muted)
                Button(String(localized: "Add PNR, seat and cabin"), action: edit)
                    .buttonStyle(.bordered)
                    .hitTarget()
            } else {
                row(String(localized: "PNR"), pnr)
                Hairline()
                row(String(localized: "Seat"), seat)
                Hairline()
                row(String(localized: "Cabin"), cabin)
            }
        }
        .flyCard()
    }

    private func row(_ label: String, _ value: String?) -> some View {
        HStack {
            Text(label)
                .font(FlyFont.sans(15, relativeTo: .body))
                .foregroundStyle(FlyColor.muted)
            Spacer()
            Text(verbatim: value ?? "–")
                .font(FlyFont.sans(17, weight: .medium, relativeTo: .body))
                .foregroundStyle(value == nil ? FlyColor.muted : FlyColor.ink)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(label), \(value ?? String(localized: "Not set"))"))
    }
}

/// "2h 15m FLIGHT TIME · 1,138 km DISTANCE" under the status on the detail screen.
struct FlightStat: View {
    var value: String
    var label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: value)
                .font(FlyFont.sans(20, weight: .medium, relativeTo: .title3))
                .monospacedDigit()
                .rollingDigits(value: value)
            FlyCaption(text: label, color: FlyColor.muted)
                .accessibilityRemoveTraits(.isHeader)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(label) \(value)"))
    }
}

// MARK: - wording

/// The sentence under the status word, as Android's statusLineText. `arrCity` gives "On the way to Mumbai".
func statusLineText(_ line: StatusLine, arrCity: String) -> String {
    switch line {
    case .arrivalUnconfirmed:
        return String(localized: "Waiting for a confirmed arrival time.")
    case .scheduleOnly:
        return String(localized: "No live updates yet. These are the timetable times.")
    case .beforeDeparture(let departure):
        switch departure {
        case .late(let minutes): return String(localized: "Running \(minutes) min late")
        case .early(let minutes): return String(localized: "Leaving \(minutes) min early")
        case .onTime: return String(localized: "Leaving on time")
        case .unknown: return String(localized: "No changes announced")
        }
    case .checkInOpen(let departure):
        return withDepartureClause(String(localized: "Check-in is open"), departure)
    case .boarding(let gate, let departure):
        let sentence = gate.map { String(localized: "Boarding now at gate \($0)") } ?? String(localized: "Boarding now")
        return withDepartureClause(sentence, departure)
    case .gateClosed(let departure):
        return withDepartureClause(String(localized: "The gate has closed."), departure)
    case .inAir(let arrival, let departure):
        switch arrival {
        case .late(let minutes): return String(localized: "Arriving \(minutes) min late")
        case .early(let minutes): return String(localized: "Arriving \(minutes) min early")
        case .onTime: return String(localized: "Arriving on time")
        case .unknown:
            if case .late(let minutes) = departure { return String(localized: "Took off \(minutes) min late") }
            return String(localized: "On the way to \(arrCity)")
        }
    case .landed(let arrival, let atGate):
        switch arrival {
        case .late(let minutes):
            return atGate ? String(localized: "Arrived \(minutes) min late") : String(localized: "Landed \(minutes) min late")
        case .early(let minutes):
            return atGate ? String(localized: "Arrived \(minutes) min early") : String(localized: "Landed \(minutes) min early")
        case .onTime:
            return atGate ? String(localized: "Arrived on time") : String(localized: "Landed on time")
        case .unknown:
            return atGate ? String(localized: "At the gate") : String(localized: "Landed")
        }
    case .cancelled:
        return String(localized: "Cancelled by the airline. Ask them about rebooking or a refund.")
    case .diverted(let landed):
        return landed
            ? String(localized: "Diverted. It landed at a different airport.")
            : String(localized: "Diverted. It won't land at the planned airport.")
    }
}

/// "Check-in is open · running 25 min late": only a real shift is worth the extra words.
private func withDepartureClause(_ sentence: String, _ departure: Punctuality) -> String {
    switch departure {
    case .late(let minutes): return "\(sentence) · \(String(localized: "running \(minutes) min late"))"
    case .early(let minutes): return "\(sentence) · \(String(localized: "leaving \(minutes) min early"))"
    case .onTime, .unknown: return sentence
    }
}

/// "Takes off in 35 min" / "Lands in 20 min". A day-level countdown is nil: the card's date line says it.
func countdownSentence(_ countdown: Countdown?) -> String? {
    guard let countdown else { return nil }
    switch countdown {
    case .departs(let time): return String(localized: "Takes off \(relative(time))")
    case .lands(let time): return String(localized: "Lands \(relative(time))")
    case .departsOn: return nil
    }
}

/// "Today · Wed, 25 Nov" for the three nearest days, else "Wed, 25 Nov".
func flightDateText(_ date: LocalDate, _ day: RelativeDay) -> String {
    let formatted = FlightTimeFormat.weekdayDayMonth(date)
    switch day {
    case .today: return "\(String(localized: "Today")) · \(formatted)"
    case .tomorrow: return "\(String(localized: "Tomorrow")) · \(formatted)"
    case .yesterday: return "\(String(localized: "Yesterday")) · \(formatted)"
    case .inDays, .daysAgo: return formatted
    }
}

/// "6E 2341 · Today · Wed, 25 Nov".
func flightFootnote(_ card: FlightCard) -> String {
    "\(card.designator) · \(flightDateText(card.departureDate, card.departureDay))"
}

/// "Updated 4 min ago" / "Updated just now".
func updatedText(_ updatedAt: Date, asOf: Date) -> String {
    let time = relativeTime(target: min(updatedAt, asOf), now: asOf)
    if time.unit == .now { return String(localized: "Updated just now") }
    return String(localized: "Updated \(relative(time))")
}

/// How sure a headline time is, in travellers' words.
func timeKindText(_ kind: TimeKind, isDeparture: Bool) -> String {
    switch kind {
    case .scheduled: String(localized: "Planned")
    case .estimated: String(localized: "Expected")
    case .actual: isDeparture ? String(localized: "Departed") : String(localized: "Landed")
    }
}

/// "Gate 42B", "Belt 5": label and value in one chip.
func infoChipText(_ field: FlightField, _ value: String) -> String {
    switch field {
    case .depTerminal: String(localized: "Terminal \(value)")
    case .depGate: String(localized: "Gate \(value)")
    case .checkInDesk: String(localized: "Check-in \(value)")
    case .arrTerminal: String(localized: "Arrival terminal \(value)")
    case .arrGate: String(localized: "Arrival gate \(value)")
    case .baggageBelt: String(localized: "Belt \(value)")
    }
}

/// The label of a detail cell; the leg card's caption already says which airport.
func infoLabel(_ field: FlightField) -> String {
    switch field {
    case .depTerminal, .arrTerminal: String(localized: "Terminal")
    case .depGate, .arrGate: String(localized: "Gate")
    case .checkInDesk: String(localized: "Check-in desk")
    case .baggageBelt: String(localized: "Belt")
    }
}

private func spokenInfo(_ info: FlightInfo) -> String {
    let label = infoLabel(info.field)
    guard let value = info.value else { return "\(label), \(String(localized: "not announced"))" }
    return info.isNew ? String(localized: "\(label) \(value), just announced") : "\(label) \(value)"
}

/// "Departure BOM: 16:38, departed. The timetable said 16:20. Next day."
func spokenTime(code: String, time: FlightTimeModel?, isDeparture: Bool) -> String {
    let heading = isDeparture ? String(localized: "Departure \(code)") : String(localized: "Arrival \(code)")
    guard let time else { return String(localized: "\(heading): time not known yet") }
    var parts = ["\(heading): \(time.time), \(timeKindText(time.kind, isDeparture: isDeparture))"]
    if time.dayOffset == 1 {
        parts.append(String(localized: "Next day"))
    } else if time.dayOffset > 1 {
        parts.append(String(localized: "\(time.dayOffset) days later"))
    } else if time.dayOffset < 0 {
        parts.append(String(localized: "\(-time.dayOffset) days earlier"))
    }
    if let old = time.replacedTime { parts.append(String(localized: "The timetable said \(old)")) }
    return parts.joined(separator: ". ")
}

/// The whole flight card as one VoiceOver sentence.
func spokenCard(_ card: FlightCard) -> String {
    var parts = [
        card.designator,
        String(localized: "\(card.depCity) to \(card.arrCity)"),
        statusWord(card.statusWord),
        statusLineText(card.statusLine, arrCity: card.arrCity),
    ]
    if let countdown = countdownSentence(card.countdown) { parts.append(countdown) }
    parts.append(spokenTime(code: card.depCode, time: card.departure, isDeparture: true))
    parts.append(spokenTime(code: card.arrCode, time: card.arrival, isDeparture: false))
    for item in card.info {
        if let value = item.value {
            let chip = infoChipText(item.field, value)
            parts.append(item.isNew ? String(localized: "\(chip), just announced") : chip)
        }
    }
    parts.append(flightDateText(card.departureDate, card.departureDay))
    return parts.joined(separator: ", ")
}

extension String {
    /// Nil for an empty string (view-side twin of FlyTrackCore's internal `nonEmpty`).
    var nonEmptyText: String? { isEmpty ? nil : self }
}
