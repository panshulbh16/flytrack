import ActivityKit
import SwiftUI
import WidgetKit

// System fonts only: the app's fonts are not bundled in this extension. Colours are the "Midnight & Pearl" tokens
// (docs/UI_LIVELY_SPEC.md 2.1): a midnight tint with ivory and pearl text in both appearances.

/// Midnight #0E1117, ivory #F2EEE6, pearl #A7ADB8, mint #A1DBBE.
private enum ActivityColor {
    static let midnight = Color(red: 0x0E / 255, green: 0x11 / 255, blue: 0x17 / 255)
    static let ivory = Color(red: 0xF2 / 255, green: 0xEE / 255, blue: 0xE6 / 255)
    static let pearl = Color(red: 0xA7 / 255, green: 0xAD / 255, blue: 0xB8 / 255)
    /// The app's primary accent in dark mode (FlyTrack Theme.swift FlyColor.primary, #A1DBBE).
    static let mint = Color(red: 0xA1 / 255, green: 0xDB / 255, blue: 0xBE / 255)
}

@main
struct FlightActivityBundle: WidgetBundle {
    var body: some Widget {
        FlightLiveActivity()
    }
}

struct FlightLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FlightActivityAttributes.self) { context in
            LockScreenView(flight: context.attributes, state: displayState(context), stale: context.isStale)
                .padding(16)
                .foregroundStyle(ActivityColor.ivory)
                .activityBackgroundTint(ActivityColor.midnight.opacity(0.92))
                .activitySystemActionForegroundColor(ActivityColor.ivory)
                .widgetURL(deepLink(context.attributes))
        } dynamicIsland: { context in
            let flight = context.attributes
            let state = displayState(context)
            let overdue = state.pastETA(stale: context.isStale)
            let projected = state.scheduleOnly()
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Endpoint(code: flight.dep, time: state.estDep ?? state.schedDep, tz: flight.depTz, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Endpoint(code: flight.arr, time: state.estArr ?? state.schedArr, tz: flight.arrTz, alignment: .trailing)
                }
                DynamicIslandExpandedRegion(.center) {
                    HStack(spacing: 4) {
                        Text("\(flight.carrier) \(flight.number)")
                        Text("·")
                        if overdue { Text("ETA passed") }
                        else if projected { Text("Schedule only") }
                        else { StatusText(state: state) }
                    }
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if state.isLanded {
                        // After landing the belt is the hero (docs/UI_LIVELY_SPEC.md 6.4).
                        HStack(alignment: .bottom) {
                            LandedLine(flight: flight, state: state)
                            Spacer()
                            BeltBlock(belt: state.belt)
                        }
                    } else if overdue {
                        Text("Arrival unconfirmed").font(.caption)
                    } else if state.journeyRange != nil, state.isAirborne || projected {
                        VStack(spacing: 2) {
                            HStack {
                                FlightProgress(state: state)
                                if projected { Text("Unconfirmed").font(.caption) }
                                else { CountdownLabel(state: state).font(.caption) }
                            }
                            ProgressCaption(state: state)
                                .padding(.horizontal, 22)
                        }
                        .padding(.bottom, 4)
                    } else {
                        HStack {
                            Details(state: state)
                            Spacer()
                            CountdownLabel(state: state)
                        }
                        .font(.callout)
                    }
                }
            } compactLeading: {
                let next = NextThing(flight: flight, state: state)
                Label(next.text, systemImage: next.icon)
                    .font(.caption.weight(.semibold))
                    .accessibilityLabel(next.spoken)
            } compactTrailing: {
                if overdue || projected {
                    Text("ETA?").font(.caption)
                } else if let target = countdownTarget(state) {
                    Countdown(to: target.date)
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: 56)
                } else {
                    StatusText(state: state).font(.caption.weight(.semibold))
                }
            } minimal: {
                Image(systemName: NextThing(flight: flight, state: state).icon)
            }
            .widgetURL(deepLink(flight))
        }
    }
}

/// ActivityKit re-renders at the stale date even when no further flight message arrives.
private func displayState(_ context: ActivityViewContext<FlightActivityAttributes>) -> FlightActivityAttributes.ContentState {
    var state = context.state
    if context.isStale {
        state.routeProgress = nil
        state.positionAt = nil
    }
    if context.isStale || (state.checkinCloses ?? .distantPast) <= .now ||
        !["scheduled", "check_in", "unknown"].contains(state.status) {
        state.checkinCloses = nil
    }
    return state
}

private func deepLink(_ flight: FlightActivityAttributes) -> URL? {
    URL(string: "flightnudge://flight/\(flight.flightId)")
}

/// A timestamp remains accurate even when iOS holds a snapshot on screen.
private struct ProgressCaption: View {
    let state: FlightActivityAttributes.ContentState

    var body: some View {
        Group {
            if let fix = state.reportedPosition() {
                let percent = Int((fix.progress * 100).rounded(.down))
                Text("\(percent)% · Reported \(fix.at, style: .time)")
            } else {
                Text("Estimated progress")
            }
        }
        .font(.caption2)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .foregroundStyle(ActivityColor.pearl)
    }
}

/// Keep the marker and fill on the same route fraction, including during corrections.
/// The separate countdown still advances between ActivityKit renders.
private struct FlightProgress: View {
    let state: FlightActivityAttributes.ContentState
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        if let fraction = state.markerFraction() {
            GeometryReader { proxy in
                let width = max(0, proxy.size.width - 18)
                let x = 9 + width * fraction
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.15)).frame(width: width, height: 4)
                    Capsule().fill(ActivityColor.mint).frame(width: width * fraction, height: 4)
                }
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                .animation(reduced ? nil : .easeInOut(duration: 0.65), value: fraction)
                Image(systemName: "airplane")
                    .font(.caption)
                    .foregroundStyle(ActivityColor.mint)
                    .background(Circle().fill(ActivityColor.midnight))
                    .position(x: x, y: proxy.size.height / 2)
                    .animation(reduced ? nil : .easeInOut(duration: 0.65), value: fraction)
            }
            .frame(height: 18)
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Flight progress")
            .accessibilityValue(Text("\(Int((fraction * 100).rounded(.down)))%"))
        }
    }
}

private struct LockScreenView: View {
    let flight: FlightActivityAttributes
    let state: FlightActivityAttributes.ContentState

    let stale: Bool
    private var overdue: Bool { state.pastETA(stale: stale) }
    private var projected: Bool { state.scheduleOnly() }

    var body: some View {
        if state.isLanded {
            arrival
        } else {
            journey
        }
    }

    /// After landing: where it landed on the left, the belt big on the right.
    private var arrival: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(flight.carrier) \(flight.number)").font(.subheadline.weight(.semibold))
            HStack(alignment: .bottom) {
                LandedLine(flight: flight, state: state)
                Spacer()
                BeltBlock(belt: state.belt)
            }
            Text("Updated \(state.updatedAt, style: .time)")
                .font(.caption2)
                .foregroundStyle(ActivityColor.pearl)
        }
    }

    private var journey: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(flight.carrier) \(flight.number)").font(.subheadline.weight(.semibold))
                Spacer()
                if overdue { Text("Arrival unconfirmed").font(.caption) }
                else if projected { Text("Schedule only").font(.caption) }
                else { StatusText(state: state).font(.subheadline.weight(.semibold)) }
            }
            HStack(alignment: .firstTextBaseline) {
                Endpoint(code: flight.dep, time: state.estDep ?? state.schedDep, tz: flight.depTz, alignment: .leading)
                Spacer()
                if state.journeyRange != nil, !overdue, state.isAirborne || projected {
                    FlightProgress(state: state)
                } else {
                    Image(systemName: "airplane").foregroundStyle(.secondary).accessibilityHidden(true)
                }
                Spacer()
                Endpoint(code: flight.arr, time: state.estArr ?? state.schedArr, tz: flight.arrTz, alignment: .trailing)
            }
            HStack {
                Details(state: state)
                Spacer()
                if overdue { Text("ETA passed") }
                else if projected { Text("Unconfirmed") }
                else { CountdownLabel(state: state) }
            }
            .font(.footnote)
            if !overdue, state.isAirborne, state.journeyRange != nil {
                ProgressCaption(state: state)
            } else {
                Text("Updated \(state.updatedAt, style: .time)")
                    .font(.caption2)
                    .foregroundStyle(ActivityColor.pearl)
            }
        }
    }
}

/// "BEK · Landed 13:12", the time at the arrival airport.
private struct LandedLine: View {
    let flight: FlightActivityAttributes
    let state: FlightActivityAttributes.ContentState

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: flight.arr).font(.title3.weight(.semibold)).monospaced()
            Text(verbatim: "·").foregroundStyle(ActivityColor.pearl)
            Text("Landed").font(.subheadline)
            if let landed = state.estArr {
                Text(landed, style: .time)
                    .font(.subheadline)
                    .monospacedDigit()
                    .environment(\.timeZone, flight.arrTz.flatMap(TimeZone.init(identifier:)) ?? .current)
            }
        }
    }
}

/// "Belt" (sentence case) over the belt in a 40 pt bold tabular numeral, or "Belt not announced yet".
private struct BeltBlock: View {
    let belt: String?

    var body: some View {
        if let belt {
            VStack(alignment: .trailing, spacing: 0) {
                Text("Belt")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ActivityColor.pearl)
                Text(verbatim: belt)
                    .font(.system(size: 40, weight: .bold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .contentTransition(.numericText())
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Baggage belt \(belt)"))
        } else {
            Text("Belt not announced yet")
                .font(.subheadline)
                .foregroundStyle(ActivityColor.pearl)
                .multilineTextAlignment(.trailing)
        }
    }
}

private struct Endpoint: View {
    let code: String
    let time: Date?
    let tz: String?
    let alignment: HorizontalAlignment

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(code).font(.title2.weight(.semibold)).monospaced()
            if let time {
                // Airport-local, like the departures board, whatever zone the phone is in.
                Text(time, style: .time)
                    .font(.subheadline)
                    .monospacedDigit()
                    .environment(\.timeZone, tz.flatMap(TimeZone.init(identifier:)) ?? .current)
            }
        }
    }
}

/// Gate before departure, belt after landing.
private struct Details: View {
    let state: FlightActivityAttributes.ContentState

    var body: some View {
        if state.isLanded || state.isAirborne {
            if let belt = state.belt { Text("Belt \(belt)") }
        } else {
            HStack(spacing: 6) {
                if let terminal = state.depTerminal {
                    Text("T\(terminal)").accessibilityLabel(Text("Terminal \(terminal)"))
                }
                Text(state.depGate.map { String(localized: "Gate \($0)") } ?? String(localized: "Gate not announced"))
            }
        }
    }
}

private struct StatusText: View {
    let state: FlightActivityAttributes.ContentState

    var body: some View {
        switch state.status {
        case "cancelled": Text("Cancelled")
        case "diverted": Text("Diverted")
        case "landed", "arrived": Text("Landed")
        case "departed", "en_route", "approaching": Text("In the air")
        case "boarding": Text("Boarding")
        case "gate_closed": Text("Gate closed")
        default:
            let late = delayMinutes(state)
            if late >= 5 {
                Text("\(late) min late")
            } else {
                if state.checkinCloses != nil {
                    Text("Check-in open")
                } else {
                    Text(state.estDep == nil ? "Scheduled" : "On time")
                }
            }
        }
    }
}

private func delayMinutes(_ state: FlightActivityAttributes.ContentState) -> Int {
    guard let est = state.estDep, let sched = state.schedDep else { return 0 }
    return Int(est.timeIntervalSince(sched) / 60)
}

/// Departure until wheels-up, then arrival. Nothing once landed or cancelled.
private func countdownTarget(_ state: FlightActivityAttributes.ContentState) -> (label: LocalizedStringKey, date: Date)? {
    if state.isLanded || state.status == "cancelled" || state.status == "diverted" { return nil }
    if state.isAirborne { return (state.estArr ?? state.schedArr).map { ("ETA in", $0) } }
    return (state.estDep ?? state.schedDep).map { ("Departs in", $0) }
}

private struct CountdownLabel: View {
    let state: FlightActivityAttributes.ContentState

    var body: some View {
        if let target = countdownTarget(state) {
            HStack(spacing: 4) {
                Text(target.label).foregroundStyle(.secondary)
                Countdown(to: target.date)
            }
        }
    }
}

/// Ticks on its own between pushes.
private struct Countdown: View {
    let to: Date

    var body: some View {
        if to > .now {
            Text(timerInterval: Date.now...to, countsDown: true)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        } else {
            Text("Now")
        }
    }
}

/// The one thing to look for next, for the compact and minimal Dynamic Island.
private struct NextThing {
    let text: String
    let icon: String
    let spoken: String

    init(flight: FlightActivityAttributes, state: FlightActivityAttributes.ContentState) {
        if state.isLanded {
            text = state.belt ?? flight.arr
            icon = "suitcase"
            spoken = state.belt.map { String(localized: "Belt \($0)") } ?? String(localized: "Landed at \(flight.arr)")
        } else if state.isAirborne {
            text = flight.arr
            icon = "airplane"
            spoken = String(localized: "Flying to \(flight.arr)")
        } else if state.checkinCloses != nil && state.depGate == nil {
            text = String(localized: "Check in")
            icon = "ticket"
            spoken = String(localized: "Check-in is open for \(flight.carrier) \(flight.number)")
        } else {
            text = state.depGate ?? flight.dep
            icon = "airplane.departure"
            spoken = state.depGate.map { String(localized: "Gate \($0)") } ?? String(localized: "Departs \(flight.dep)")
        }
    }
}
