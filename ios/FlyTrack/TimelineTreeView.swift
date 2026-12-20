import FlyTrackCore
import SwiftUI

// The collapsible timeline (docs/UI_LIVELY_SPEC.md section 4): four journey groups with a one-line summary each,
// one group open for the phase, manual choices that stick while the screen lives. FlyTrackCore builds the tree
// (`timelineTree`); this file only draws and words it.

struct TimelineTreeCard: View {
    var flight: Flight
    var tree: TimelineTree
    var isLocal: Bool
    var showsProHint: Bool
    var now: Date
    var openTerminalMap: (TerminalMapRequest) -> Void
    var checkinURL: URL?
    /// Opens the paywall from the Pro hint. Nil in crew mode or when the hint is hidden.
    var openPaywall: (() -> Void)? = nil
    /// Groups the user opened or closed. The detail screen is per flight, so this is per flight id too.
    @State private var overrides: [TimelineGroupKind: Bool] = [:]
    @State private var toggles = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                FlyCaption(text: String(localized: "Timeline"))
                Spacer(minLength: 8)
                Button(allExpanded ? String(localized: "Collapse all") : String(localized: "Expand all")) {
                    let open = !allExpanded
                    change { for group in tree.groups { overrides[group.kind] = open } }
                }
                .font(FlyFont.sans(13, weight: .semibold, relativeTo: .footnote))
                .foregroundStyle(FlyColor.primary)
                .hitTarget()
            }
            .padding(.bottom, 4)
            ForEach(tree.groups) { group in
                groupView(group, isLast: group.id == tree.groups.last?.id)
            }
            if isLocal {
                footnote(String(localized: "From the latest flight data on this phone."))
                    .padding(.top, 10)
            }
            if showsProHint {
                // A real button, like Android (docs/UI_FRIENDLY_PASS.md T3); plain text when there is nowhere to go.
                if let openPaywall {
                    Button(action: openPaywall) {
                        footnote(String(localized: "Pro adds the gate and the delay at each step."))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .hitTarget()
                    .accessibilityHint(String(localized: "Opens FlightNudge Pro plans"))
                    .padding(.top, isLocal ? 2 : 10)
                } else {
                    footnote(String(localized: "Pro adds the gate and the delay at each step."))
                        .padding(.top, isLocal ? 2 : 10)
                }
            }
        }
        .flyCard()
        .sensoryFeedback(FlyHaptics.timelineToggle, trigger: toggles)
    }

    private var allExpanded: Bool { tree.groups.allSatisfy { isExpanded($0.kind) } }

    private func isExpanded(_ kind: TimelineGroupKind) -> Bool {
        overrides[kind] ?? (kind == tree.autoExpanded)
    }

    private func change(_ body: () -> Void) {
        if reduceMotion {
            body()
        } else {
            withAnimation(FlyMotion.standard, body)
        }
        toggles += 1
    }

    @ViewBuilder
    private func groupView(_ group: TimelineGroup, isLast: Bool) -> some View {
        let expanded = isExpanded(group.kind)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                change { overrides[group.kind] = !expanded }
            } label: {
                header(group, expanded: expanded)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenHeader(group))
            .accessibilityValue(expanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(expanded ? String(localized: "Collapse") : String(localized: "Expand"))
            // Children slide down from under the header inside a clipped container (instant with Reduce Motion).
            VStack(alignment: .leading, spacing: 0) {
                if expanded {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(group.rows.enumerated()), id: \.element.key) { index, row in
                            child(row, group: group, isLastChild: index == group.rows.count - 1)
                        }
                    }
                    .padding(.leading, 9)
                    .padding(.bottom, 6)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
        }
        .padding(.top, 6)
        .overlay(alignment: .bottom) {
            if !isLast { Hairline().padding(.leading, 40) }
        }
    }

    private func header(_ group: TimelineGroup, expanded: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            StateGlyph(state: group.state, kind: group.kind, pulses: pulses(group))
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            Image(systemName: groupIcon(group.kind))
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(group.state == .later ? FlyColor.faint : FlyColor.ink)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(groupTitle(group.kind))
                    .font(FlyFont.sans(17, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlyColor.ink)
                summaryText(group.summary)
                    .font(FlyFont.sans(15, relativeTo: .callout))
                    .foregroundStyle(FlyColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 8)
            if group.kind != .cancelled {
                Text(verbatim: "\(group.doneCount)/\(group.total)")
                    .font(FlyFont.sans(13, relativeTo: .footnote))
                    .monospacedDigit()
                    .foregroundStyle(FlyColor.faint)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FlyColor.muted)
                .rotationEffect(.degrees(expanded ? 90 : 0))
        }
        .padding(.vertical, 10)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    /// One live pulse per screen: the "now" group while boarding, in the air, or in the arrival window.
    private func pulses(_ group: TimelineGroup) -> Bool {
        guard group.state == .now else { return false }
        switch group.kind {
        case .atDeparture, .inTheAir: return true
        case .atArrival: return arrivalMoment(flight.arrivalInputs(newFields: []), now: now).isActive
        case .beforeYouFly, .cancelled: return false
        }
    }

    @ViewBuilder
    private func child(_ row: TimelineRow, group: TimelineGroup, isLastChild: Bool) -> some View {
        let destination = destination(row)
        let content = ChildRow(row: row, isLast: isLastChild, tappable: destination != nil)
        if let destination {
            Button(action: destination) { content }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isLink)
        } else {
            content
        }
    }

    /// Only where a destination already exists: gates and the belt open the terminal map, check-in the airline's page.
    private func destination(_ row: TimelineRow) -> (() -> Void)? {
        switch row.key {
        case .gateAssigned, .boarding, .gateClosed:
            guard flight.value(of: .depGate) != nil else { return nil }
            return { openTerminalMap(.departure(flight)) }
        case .belt:
            guard flight.value(of: .baggageBelt) != nil else { return nil }
            return { openTerminalMap(.arrival(flight)) }
        case .checkinOpen:
            guard let checkinURL else { return nil }
            return { openURL(checkinURL) }
        default:
            return nil
        }
    }

    private func groupTitle(_ kind: TimelineGroupKind) -> String {
        switch kind {
        case .beforeYouFly: String(localized: "Before you fly")
        case .atDeparture: String(localized: "At \(flight.depAirport?.displayCity ?? flight.depIata)")
        case .inTheAir: String(localized: "In the air")
        case .atArrival: String(localized: "At \(flight.arrAirport?.displayCity ?? flight.arrIata)")
        case .cancelled: String(localized: "Cancelled")
        }
    }

    /// "At Bengaluru. Gate not announced yet. 0 of 3 done."
    private func spokenHeader(_ group: TimelineGroup) -> String {
        var parts = [groupTitle(group.kind), summaryString(group.summary)]
        if group.kind != .cancelled {
            parts.append(String(localized: "\(group.doneCount) of \(group.total) done"))
        }
        return parts.joined(separator: ". ") + "."
    }

    private func summaryText(_ summary: TimelineSummary) -> Text {
        // A planned delay: under 15 min in slate, 15 or more in the delayed colour.
        if case .planned(_, _, let delay?) = summary, delay != 0 {
            var clause = AttributedString(" · \(delayClause(delay))")
            let color: Color = delay >= delayThresholdMinutes ? FlyColor.delayed : FlyColor.muted
            clause.foregroundColor = color
            return Text(AttributedString(summaryString(summary, includeDelay: false)) + clause)
        }
        return Text(summaryString(summary))
    }

    private func delayClause(_ minutes: Int) -> String {
        minutes > 0 ? String(localized: "\(minutes) min late") : String(localized: "\(-minutes) min early")
    }

    private func summaryString(_ summary: TimelineSummary, includeDelay: Bool = true) -> String {
        let locale = appLocale
        func t(_ time: MilestoneTime?) -> String { time?.summaryLabel(now: now, locale: locale) ?? "–" }
        switch summary {
        case .checkinOpen(let closes?):
            return String(localized: "Check-in open · closes \(t(closes))")
        case .checkinOpen(nil):
            return String(localized: "Check-in open")
        case .checkinClosed:
            return String(localized: "Web check-in closed")
        case .checkinOpened:
            return String(localized: "Check-in opened")
        case .checkinOpens(let time, .today):
            return String(localized: "Check-in opens \(t(time))")
        case .checkinOpens(let time, let day):
            return String(localized: "Check-in opens \(t(time)) · \(dayText(day))")
        case .checkinUnknown:
            return String(localized: "Check-in time not announced yet")
        case .gateClosed(let gate?):
            return String(localized: "Gate \(gate) closed")
        case .gateClosed(nil):
            return String(localized: "Gate closed")
        case .boarding(let gate?):
            return String(localized: "Boarding now · Gate \(gate)")
        case .boarding(nil):
            return String(localized: "Boarding now")
        case .gate(let gate, let terminal?):
            return String(localized: "Gate \(gate) · Terminal \(terminal)")
        case .gate(let gate, nil):
            return String(localized: "Gate \(gate)")
        case .gateUnknown(let terminal?):
            return String(localized: "Gate not announced yet · Terminal \(terminal)")
        case .gateUnknown(nil):
            return String(localized: "Gate not announced yet")
        case .diverted(let to?):
            return String(localized: "Diverted to \(to)")
        case .diverted(nil):
            return String(localized: "Diverted")
        case .flown(let takeoff, let landing):
            return "\(t(takeoff)) → \(t(landing))"
        case .arrivalUnconfirmed: return String(localized: "Arrival unconfirmed")
        case .inAir(let landsIn, let landing):
            // "Lands in 1 hr · 13:20": the relative phrase already carries "in", as on Android.
            if let landsIn, landing != nil {
                return String(localized: "Lands \(relative(landsIn)) · \(t(landing))")
            }
            // No time left to count (landing time passed or unknown): "Lands 13:20", never "Lands in 13:20".
            guard landing != nil else { return String(localized: "In the air") }
            return String(localized: "Lands \(t(landing))")
        case .planned(let departs, let lands, let delay):
            let base = String(localized: "Departs \(t(departs)) · lands \(t(lands))")
            guard includeDelay, let delay, delay != 0 else { return base }
            return "\(base) · \(delayClause(delay))"
        case .arrived(let atGate?, let belt?):
            return String(localized: "At gate \(t(atGate)) · Belt \(belt)")
        case .arrived(let atGate?, nil):
            return String(localized: "At gate \(t(atGate)) · Belt not announced yet")
        case .arrived(nil, let belt?):
            return String(localized: "Belt \(belt)")
        case .arrived(nil, nil), .beltPending:
            return String(localized: "Belt not announced yet")
        case .beltAfterLanding:
            return String(localized: "Belt shown after landing")
        case .cancelled:
            return String(localized: "This flight is cancelled")
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(FlyFont.sans(13, relativeTo: .footnote))
            .foregroundStyle(FlyColor.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private func groupIcon(_ kind: TimelineGroupKind) -> String {
    switch kind {
    case .beforeYouFly: "checkmark.seal"
    case .atDeparture: "door.left.hand.open"
    case .inTheAir: "airplane"
    case .atArrival: "suitcase.rolling"
    case .cancelled: "xmark.octagon"
    }
}

/// done = a check in sage; now = the active hue (pulsing only when live); next = a 10 pt ink ring; later = an
/// outline ring. Cancelled "now" is a rose dot.
private struct StateGlyph: View {
    var state: TimelineGroupState
    var kind: TimelineGroupKind
    var pulses: Bool

    var body: some View {
        Group {
            switch state {
            case .done:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(FlyColor.onTimeLine)
            case .now:
                PulsingDot(color: kind == .cancelled ? FlyColor.cancelledLine : FlyColor.activeLine, size: 10, isActive: pulses)
            case .next:
                Circle().stroke(FlyColor.ink, lineWidth: 1.5).frame(width: 10, height: 10)
            case .later:
                Circle().stroke(FlyColor.outline, lineWidth: 1.5).frame(width: 10, height: 10)
            }
        }
        .frame(width: 20, height: 20)
        .motionAnimation(FlyMotion.standard, value: state)
        .accessibilityHidden(true)
    }
}

/// One milestone under its group: a dot on the spine, the title, the time (with its date when it is on another day)
/// and the Pro notes. VoiceOver: "Check-in opens, Thursday 10 December, 10:20, expected".
private struct ChildRow: View {
    var row: TimelineRow
    var isLast: Bool
    var tappable: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            spine
            VStack(alignment: .leading, spacing: 2) {
                if typeSize.isAccessibilitySize {
                    title
                    if let time = row.time { timeText(time) }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        title
                        Spacer(minLength: 8)
                        if let time = row.time { timeText(time) }
                    }
                }
                ForEach(row.notes, id: \.self) { note in
                    Text(noteText(note))
                        .font(FlyFont.sans(13, relativeTo: .footnote))
                        .foregroundStyle(noteColor(note))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 8)
            if tappable {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FlyColor.faint)
                    .padding(.top, 12)
            }
        }
        .padding(.leading, 18)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var title: some View {
        Text(milestoneTitle(row.key))
            .font(FlyFont.sans(16, weight: row.state == .current ? .semibold : .regular, relativeTo: .body))
            .foregroundStyle(row.state == .next ? FlyColor.muted : FlyColor.ink)
    }

    private func timeText(_ time: MilestoneTime) -> some View {
        Text(verbatim: time.label(locale: appLocale))
            .font(FlyFont.sans(15, weight: .medium, relativeTo: .subheadline))
            .monospacedDigit()
            .foregroundStyle(row.state == .next ? FlyColor.muted : FlyColor.ink)
            .multilineTextAlignment(.trailing)
            .contentTransition(.numericText())
    }

    /// Done segments sage, the segment into the current row dusk blue, future segments a hairline.
    private var spine: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(lineColor)
                .frame(width: row.state == .next ? 1 : 2, height: 14)
            Circle()
                .fill(row.state == .next ? Color.clear : dotColor)
                .overlay(Circle().stroke(row.state == .next ? FlyColor.outline : dotColor, lineWidth: row.state == .next ? 1.5 : 0))
                .frame(width: row.state == .current ? 10 : 8, height: row.state == .current ? 10 : 8)
            Rectangle()
                .fill(isLast ? Color.clear : (row.state == .done ? FlyColor.onTimeLine : FlyColor.outlineVariant))
                .frame(width: row.state == .done ? 2 : 1)
                .frame(maxHeight: .infinity)
        }
        .frame(width: 10)
        .motionAnimation(FlyMotion.standard, value: row.state)
        .accessibilityHidden(true)
    }

    private var dotColor: Color {
        switch row.state {
        case .done: FlyColor.onTimeLine
        case .current: row.key == .cancelled || row.key == .diverted ? FlyColor.cancelledLine : FlyColor.activeLine
        case .next: FlyColor.outline
        }
    }

    private var lineColor: Color {
        switch row.state {
        case .done: FlyColor.onTimeLine
        case .current: FlyColor.activeLine
        case .next: FlyColor.outlineVariant
        }
    }

    private func noteColor(_ note: TimelineNote) -> Color {
        if case .delay(let minutes) = note, minutes >= delayThresholdMinutes { return FlyColor.delayed }
        return FlyColor.muted
    }

    private var spoken: String {
        var parts = [milestoneTitle(row.key)]
        if let time = row.time { parts.append(time.spoken(locale: appLocale)) }
        parts.append(stateWord(row.state))
        parts.append(contentsOf: row.notes.map(noteText))
        return parts.joined(separator: ", ")
    }
}

private func milestoneTitle(_ key: TimelineKey) -> String {
    switch key {
    case .scheduled: String(localized: "Planned times")
    case .checkinOpen: String(localized: "Check-in opens")
    case .gateAssigned: String(localized: "Gate announced")
    case .boarding: String(localized: "Boarding")
    case .gateClosed: String(localized: "Gate closed")
    case .pushback: String(localized: "Leaves the gate")
    case .takeoff: String(localized: "Take-off")
    case .diverted: String(localized: "Diverted")
    case .landing: String(localized: "Landing")
    case .atGate: String(localized: "Reached the gate")
    case .belt: String(localized: "Baggage belt")
    case .cancelled: String(localized: "Cancelled")
    }
}

private func noteText(_ note: TimelineNote) -> String {
    switch note {
    case .gate(let gate, let terminal?): String(localized: "Gate \(gate), Terminal \(terminal)")
    case .gate(let gate, nil): String(localized: "Gate \(gate)")
    case .delay(let minutes) where minutes > 0: String(localized: "\(minutes) min late")
    case .delay(let minutes): String(localized: "\(-minutes) min early")
    case .taxiOut(let minutes): String(localized: "Gate to take-off \(minutes) min")
    case .taxiIn(let minutes): String(localized: "Landing to gate \(minutes) min")
    case .belt(let belt): String(localized: "Belt \(belt)")
    case .checkinCloses(let time): String(localized: "Closes \(time.label(locale: appLocale))")
    case .divertedTo(_, let to?): String(localized: "Diverted to \(to)")
    case .divertedTo(_, nil): String(localized: "New destination not announced yet")
    }
}

/// "done" / "now" / "expected" for VoiceOver.
private func stateWord(_ state: TimelineState) -> String {
    switch state {
    case .done: String(localized: "done")
    case .current: String(localized: "now")
    case .next: String(localized: "expected")
    }
}

/// While the timeline loads and nothing is cached: three placeholder rows at a fixed height, so the cards under it
/// do not jump.
struct TimelinePlaceholder: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: "Timeline").font(FlyFont.sans(12, weight: .medium, relativeTo: .caption))
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 12) {
                    Circle().fill(FlyColor.highlight).frame(width: 10, height: 10)
                    Text(verbatim: "Before you fly · Check-in opens").font(FlyFont.sans(15, relativeTo: .callout))
                }
            }
        }
        .frame(minHeight: 132, alignment: .top)
        .shimmering()
        .foregroundStyle(FlyColor.muted)
        .flyCard()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Loading…"))
    }
}
