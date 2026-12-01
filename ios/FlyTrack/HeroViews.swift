import FlyTrackCore
import SwiftUI

// The home hero, the belt hero and the compact flight rows (docs/UI_LIVELY_SPEC.md sections 5 and 6). One rich hero
// card per screen carries a big tabular numeral (countdown, gate or belt) and the route arc; everything else is a
// compact, hairline-separated row.

// MARK: - home hero

/// The next flight: phase-aware caption and numeral, the route arc, the times, the chips. While the flight is in its
/// belt moment the arrival layout replaces the whole block. One VoiceOver element with an "Open flight" action.
struct NextFlightCard: View {
    var next: NextFlight
    var open: () -> Void
    /// The countdown / gate numeral: 64 pt bold, tabular, following Dynamic Type (docs/UI_FRIENDLY_PASS.md 1.1).
    @ScaledMetric(relativeTo: .largeTitle) private var heroNumeralSize: CGFloat = 64

    var body: some View {
        let card = next.card
        Button(action: open) {
            Group {
                if next.arrival.isActive {
                    ArrivalHeroContent(card: card, moment: next.arrival)
                } else {
                    journey(card)
                }
            }
            .heroCard(tint: next.arrival.isActive ? .landed : card.tone)
            .contentShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(PressableCardStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenHero(next))
        .accessibilityAction(named: Text(String(localized: "Open flight")), open)
    }

    private func journey(_ card: FlightCard) -> some View {
        let numeral = heroNumeral(next)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                FlyCaption(text: ([card.designator, card.airlineName] as [String?]).compactMap { $0 }.joined(separator: " · "))
                    .accessibilityRemoveTraits(.isHeader)
                Spacer(minLength: 8)
                // The one live pulse on the home screen.
                if card.phase == .inAir { PulsingDot(size: 7) }
                StatusPill(text: statusWord(card.statusWord), tone: card.tone)
            }
            Text(verbatim: "\(card.depCity) → \(card.arrCity)")
                .font(FlyFont.text(.title, weight: .bold))
                .foregroundStyle(FlyColor.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            FlyCaption(text: numeral.caption)
                .accessibilityRemoveTraits(.isHeader)
                .padding(.top, 16)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: numeral.value)
                    .font(numeral.isWord ? FlyFont.text(.title, weight: .bold) : .system(size: heroNumeralSize, weight: .bold).monospacedDigit())
                    .tracking(numeral.isWord ? 0 : -1.5)
                    .foregroundStyle(FlyColor.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .rollingDigits(value: numeral.value)
                if let unit = numeral.unit {
                    Text(verbatim: unit)
                        .font(FlyFont.text(.title2, weight: .semibold))
                        .foregroundStyle(FlyColor.muted)
                        .lineLimit(1)
                }
            }
            RouteArc(progress: arcProgress(card), depCode: card.depCode, arrCode: card.arrCode)
                .padding(.top, 14)
            HeroTimesRow(card: card)
                .padding(.top, 12)
            HStack(alignment: .center, spacing: 8) {
                if InfoChipRow.hasChips(card.info) { InfoChipRow(info: card.info) }
                Spacer(minLength: 8)
                if let updatedAt = card.updatedAt {
                    let updated = updatedText(updatedAt, asOf: card.asOf)
                    Text(updated)
                        .font(FlyFont.sans(12, relativeTo: .caption))
                        .foregroundStyle(FlyColor.muted)
                        .monospacedDigit()
                        .rollingDigits(value: updated)
                }
            }
            .padding(.top, 14)
        }
    }

    private func arcProgress(_ card: FlightCard) -> Double {
        if let progress = card.progress { return progress }
        return card.phase == .landed ? 1 : 0
    }
}

/// Departure and arrival times in 30 pt tabular numerals with the flight time between them; the date and how sure
/// the arrival time is underneath. Stacks at accessibility text sizes.
private struct HeroTimesRow: View {
    var card: FlightCard
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                time(card.departure)
                Spacer(minLength: 8)
                if let duration = card.duration, !typeSize.isAccessibilitySize {
                    Text(verbatim: durationParts(duration).format())
                        .font(FlyFont.sans(13, relativeTo: .footnote))
                        .foregroundStyle(FlyColor.muted)
                        .monospacedDigit()
                    Spacer(minLength: 8)
                }
                time(card.arrival)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: FlightTimeFormat.weekdayDayMonth(card.departureDate, locale: appLocale))
                Spacer(minLength: 8)
                if let arrival = card.arrival {
                    Text(timeKindText(arrival.kind, isDeparture: false))
                }
            }
            .font(FlyFont.sans(13, relativeTo: .footnote))
            .foregroundStyle(FlyColor.muted)
        }
        .accessibilityHidden(true) // the hero's own label says the times
    }

    private func time(_ model: FlightTimeModel?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(verbatim: model?.time ?? "--:--")
                .numeralFont(30)
                .foregroundStyle(model == nil ? FlyColor.muted : FlyColor.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
            if let offset = model?.dayOffset, offset != 0 {
                Text(verbatim: offset > 0 ? "+\(offset)" : "\(offset)")
                    .font(FlyFont.sans(12, weight: .medium, relativeTo: .caption))
                    .foregroundStyle(FlyColor.accent)
            }
        }
        .motionAnimation(FlyMotion.standard, value: model)
    }
}

/// What the hero's big numeral says (docs/UI_LIVELY_SPEC.md 5.3 "Numeral states").
struct HeroNumeral: Equatable {
    var caption: String
    var value: String
    var unit: String?
    /// A word ("Tomorrow") in bold text instead of digits.
    var isWord = false
}

func heroNumeral(_ next: NextFlight) -> HeroNumeral {
    let card = next.card
    let now = card.asOf
    if card.phase == .boarding, let gate = card.info.first(where: { $0.field == .depGate })?.value {
        return HeroNumeral(caption: String(localized: "Boarding"), value: String(localized: "Gate \(gate)"))
    }
    if card.phase == .inAir, let arrival = card.arrivalAt, arrival > now {
        return HeroNumeral(caption: String(localized: "Lands in"), value: durationParts(arrival.timeIntervalSince(now)).format())
    }
    switch next.countdown {
    case .departsOn(.inDays(let days))?:
        return HeroNumeral(
            caption: String(localized: "Takes off in"), value: "\(days)",
            unit: days == 1 ? String(localized: "day") : String(localized: "days")
        )
    case .departsOn(.tomorrow)?:
        return HeroNumeral(caption: String(localized: "Takes off"), value: String(localized: "Tomorrow"), unit: card.departure?.time, isWord: true)
    case .departs?:
        if let departure = card.departureAt, departure > now {
            return HeroNumeral(caption: String(localized: "Takes off in"), value: durationParts(departure.timeIntervalSince(now)).format())
        }
    case .lands?:
        if let arrival = card.arrivalAt, arrival > now {
            return HeroNumeral(caption: String(localized: "Lands in"), value: durationParts(arrival.timeIntervalSince(now)).format())
        }
    default:
        break
    }
    return HeroNumeral(caption: String(localized: "Takes off"), value: card.departure?.time ?? "--:--")
}

/// "Next flight, 6E 331, Bengaluru to Bareilly. Takes off in 11 days, Saturday 12 December, 10:20. Scheduled."
func spokenHero(_ next: NextFlight) -> String {
    let card = next.card
    let head = [String(localized: "Next flight"), card.designator, String(localized: "\(card.depCity) to \(card.arrCity)")]
        .joined(separator: ", ")
    if next.arrival.isActive {
        return "\(head). \(spokenBelt(next.arrival)). \(statusWord(card.statusWord))."
    }
    let numeral = heroNumeral(next)
    let when = ([FlightTimeFormat.fullWeekdayDayMonth(card.departureDate, locale: appLocale), card.departure?.time] as [String?])
        .compactMap { $0 }
        .joined(separator: ", ")
    let figure = ([numeral.caption, numeral.value, numeral.unit] as [String?]).compactMap { $0 }.joined(separator: " ")
    return "\(head). \(figure), \(when). \(statusWord(card.statusWord))."
}

// MARK: - belt hero

/// The landed / baggage-belt moment (docs/UI_LIVELY_SPEC.md 6.3): where it landed, then the belt in an 88 pt numeral,
/// the terminal and arrival gate, and on the detail screen a way to the terminal map. When the belt arrives on screen
/// the numeral rises from 92% and fades in (a cross-fade with Reduce Motion), glows once, taps once and VoiceOver
/// says "Your bags: belt 7".
struct ArrivalHeroContent: View {
    var card: FlightCard
    var moment: ArrivalMoment
    /// Detail screen only: the terminal map with the belt.
    var openMap: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reveals = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                FlyCaption(text: landedCaption, color: FlyColor.tone(.landed))
                    .accessibilityRemoveTraits(.isHeader)
                Spacer(minLength: 8)
                StatusPill(text: statusWord(card.statusWord), tone: .landed)
            }
            Text(String(localized: "\(card.designator) from \(card.depCity)"))
                .font(FlyFont.sans(13, relativeTo: .footnote))
                .foregroundStyle(FlyColor.muted)
                .padding(.top, 4)
            FlyCaption(text: String(localized: "Baggage belt"))
                .accessibilityRemoveTraits(.isHeader)
                .padding(.top, 18)
            numeral
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spokenBelt(moment))
            if let line = lineUnder {
                Text(line)
                    .font(FlyFont.sans(15, relativeTo: .callout))
                    .foregroundStyle(FlyColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            if let openMap {
                Button(action: openMap) {
                    HStack(spacing: 6) {
                        Text(String(localized: "Find your belt on the map"))
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).accessibilityHidden(true)
                    }
                    .font(FlyFont.sans(15, weight: .semibold, relativeTo: .callout))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(FlyColor.primary)
                .hitTarget()
                .padding(.top, 14)
            }
        }
        .sensoryFeedback(FlyHaptics.beltRevealed, trigger: reveals)
        .onChange(of: belt) { old, new in
            guard old == nil, let new else { return }
            if FlyHaptics.claimAnnouncement() { reveals += 1 }
            FlyHaptics.announceOnce(String(localized: "Your bags: belt \(new)"), key: "\(card.flightId):\(new)")
        }
    }

    private var belt: String? {
        if case .belt(let belt, _, _, _) = moment { return belt }
        return nil
    }

    @ViewBuilder
    private var numeral: some View {
        ZStack(alignment: .leading) {
            if case .belt(let belt, _, let isNew, _) = moment {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: belt)
                        .numeralFont(88, weight: .bold)
                        .tracking(-2)
                        .foregroundStyle(FlyColor.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    if isNew {
                        Text(String(localized: "New"))
                            .font(FlyFont.sans(11, weight: .medium, relativeTo: .caption2))
                            .foregroundStyle(FlyColor.pillText(.active))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(FlyColor.pillContainer(.active), in: Capsule())
                    }
                }
                .highlightOnChange(of: belt, isActive: true, in: RoundedRectangle(cornerRadius: 12), outset: 6)
                .transition(reduceMotion ? AnyTransition.opacity : AnyTransition.scale(scale: 0.92, anchor: .leading).combined(with: .opacity))
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "—")
                        .numeralFont(88, weight: .bold)
                        .foregroundStyle(FlyColor.faint)
                        .lineLimit(1)
                    Text(String(localized: "Belt not announced yet"))
                        .font(FlyFont.sans(17, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlyColor.ink)
                }
                .transition(.opacity)
            }
        }
        // The reveal: a calm spring (no bounce), or a cross-fade with Reduce Motion.
        .animation(reduceMotion ? .easeInOut(duration: 0.25) : FlyMotion.spring, value: belt)
    }

    private var landedCaption: String {
        let time = moment.landedAt.map { FlightTimeFormat.time($0, tz: card.arrTz) } ?? card.arrival?.time ?? "--:--"
        return String(localized: "Landed in \(card.arrCity) · \(time)")
    }

    private var lineUnder: String? {
        switch moment {
        case .belt(_, let terminal, _, _):
            let gate = card.info.first { $0.field == .arrGate }?.value
            switch (terminal, gate) {
            case let (terminal?, gate?): return String(localized: "Terminal \(terminal) · Arrival gate \(gate)")
            case let (terminal?, nil): return String(localized: "Terminal \(terminal)")
            case let (nil, gate?): return String(localized: "Arrival gate \(gate)")
            case (nil, nil): return nil
            }
        case .awaitingBelt(_, let expected?):
            return String(localized: "Bags expected ~\(FlightTimeFormat.time(expected, tz: card.arrTz))")
        case .awaitingBelt(_, nil):
            return String(localized: "Bags usually arrive about 10 min after the plane reaches the gate")
        case .taxiing:
            return String(localized: "Heading to the gate")
        case .none:
            return nil
        }
    }
}

/// "Baggage belt 7, Terminal 1" / "Baggage belt not announced yet".
func spokenBelt(_ moment: ArrivalMoment) -> String {
    guard case .belt(let belt, let terminal, _, _) = moment else {
        return String(localized: "Baggage belt not announced yet")
    }
    guard let terminal else { return String(localized: "Baggage belt \(belt)") }
    return String(localized: "Baggage belt \(belt), Terminal \(terminal)")
}

// MARK: - compact rows

/// A compact list row (docs/UI_LIVELY_SPEC.md 5.4): plane badge, route and time, flight and date, the status once.
/// Past rows are muted and say "Landed 13:12" or the status word. One VoiceOver element.
struct FlightRowView: View {
    var card: FlightCard
    var isPast = false
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                PlaneBadge(phase: card.phase, isPast: isPast)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "\(card.depCode) → \(card.arrCode)")
                            .font(FlyFont.sans(17, weight: .semibold, relativeTo: .headline))
                            .foregroundStyle(isPast ? FlyColor.muted : FlyColor.ink)
                        Spacer(minLength: 8)
                        if !isPast, let time = card.departure?.time {
                            Text(verbatim: time)
                                .numeralFont(20)
                                .foregroundStyle(FlyColor.ink)
                                .rollingDigits(value: time)
                        }
                    }
                    HStack(alignment: .center, spacing: 8) {
                        Text(verbatim: "\(card.designator) · \(FlightTimeFormat.weekdayDayMonth(card.departureDate, locale: appLocale))")
                            .font(FlyFont.sans(13, relativeTo: .footnote))
                            .foregroundStyle(FlyColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if isPast {
                            Text(pastStatus)
                                .font(FlyFont.sans(13, relativeTo: .footnote))
                                .foregroundStyle(FlyColor.muted)
                                .monospacedDigit()
                        } else {
                            StatusPill(text: statusWord(card.statusWord), tone: card.tone)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableCardStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenRow)
    }

    private var pastStatus: String {
        if card.phase == .landed, let arrival = card.arrival, arrival.kind == .actual {
            return String(localized: "Landed \(arrival.time)")
        }
        return statusWord(card.statusWord)
    }

    /// "6E 331, Bengaluru to Bareilly, Saturday 12 December, 10:20, Scheduled".
    private var spokenRow: String {
        ([
            card.designator,
            String(localized: "\(card.depCity) to \(card.arrCity)"),
            FlightTimeFormat.fullWeekdayDayMonth(card.departureDate, locale: appLocale),
            isPast ? nil : card.departure?.time,
            isPast ? pastStatus : statusWord(card.statusWord),
        ] as [String?]).compactMap { $0 }.joined(separator: ", ")
    }
}
