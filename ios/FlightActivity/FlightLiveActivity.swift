import ActivityKit
import SwiftUI
import WidgetKit

// System fonts only: the app's fonts are not bundled in this extension. Colours are the "Midnight & Pearl" tokens
// (docs/UI_LIVELY_SPEC.md 2.1): a midnight tint with ivory and pearl text in both appearances.

/// Midnight #0E1117, ivory #F2EEE6, pearl #A7ADB8, mint #A1DBBE (the app's dark primary, for the Open Uber pill).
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
        CabReminderActivity()
    }
}

private struct CabReminderActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CabReminderAttributes.self) { context in
            VStack(alignment: .leading, spacing: 6) {
                Label(title(context), systemImage: "car.fill").font(.headline)
                flightDetails(context.state)
                uberAction(context)
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .widgetURL(link(context))
        } dynamicIsland: { context in
            // Two short rows, like other apps' expanded Islands: place and time up top, flight and action below.
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(islandPlace(context.state), systemImage: "car.fill")
                        .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                        // The leading and trailing regions run into the Island's rounded corners: keep text clear of them.
                        .padding(.leading, 6)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Group {
                        if context.isStale {
                            Text("Check flight")
                        } else if let time = departureTime(context.state) {
                            Label(time, systemImage: "airplane.departure")
                        }
                    }
                    .font(.subheadline).foregroundStyle(ActivityColor.pearl).lineLimit(1).minimumScaleFactor(0.75)
                    .padding(.trailing, 6)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        if let line = flightLine(context.state) {
                            Text(line).font(.footnote).foregroundStyle(ActivityColor.pearl).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        Spacer(minLength: 8)
                        uberAction(context)
                    }
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
            } compactLeading: {
                Image(systemName: "car.fill")
            } compactTrailing: {
                Text(context.state.airport)
            } minimal: {
                Image(systemName: "car.fill")
            }
            .widgetURL(link(context))
        }
    }

    private func flightDetails(_ state: CabReminderAttributes.ContentState) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let number = state.flightNumber, let arrival = state.arrival {
                Text("\(number) · \(state.airport) → \(arrival)").font(.subheadline.weight(.semibold))
            }
            HStack {
                if let date = state.departure, let zone = state.departureZone.flatMap(TimeZone.init(identifier:)) {
                    Text("Departs \(date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone)))")
                }
                if let gate = state.gate, !gate.isEmpty { Text("Gate \(gate)") }
            }
            .font(.caption)
        }
    }

    /// "BLR · T1": short enough for the Island's leading region.
    private func islandPlace(_ state: CabReminderAttributes.ContentState) -> String {
        [state.airport, state.terminal.map { "T\($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    /// "2:18 AM" in the departure airport's zone; the plane icon says "departs".
    private func departureTime(_ state: CabReminderAttributes.ContentState) -> String? {
        guard let date = state.departure, let zone = state.departureZone.flatMap(TimeZone.init(identifier:)) else { return nil }
        return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone))
    }

    /// "ZZ 9001 · BLR → DEL · Gate 4"
    private func flightLine(_ state: CabReminderAttributes.ContentState) -> String? {
        guard let number = state.flightNumber, let arrival = state.arrival else { return nil }
        let gate = state.gate.flatMap { $0.isEmpty ? nil : "Gate \($0)" }
        return ["\(number) · \(state.airport) → \(arrival)", gate].compactMap { $0 }.joined(separator: " · ")
    }

    private func title(_ context: ActivityViewContext<CabReminderAttributes>) -> String {
        let target = [context.state.airport, context.state.terminal.map { "Terminal \($0)" }].compactMap { $0 }.joined(separator: " · ")
        return context.isStale ? "Check flight · \(target)" : "Airport cab · \(target)"
    }

    private func link(_ context: ActivityViewContext<CabReminderAttributes>) -> URL? {
        URL(string: "flightnudge://flight")?.appendingPathComponent(context.attributes.flightId)
    }

    @ViewBuilder private func uberAction(_ context: ActivityViewContext<CabReminderAttributes>) -> some View {
        if !context.isStale, let url = link(context) {
            // FlightNudge's mint pill (FlyColor.primary, dark) with the ↗ "opens another app" icon the flight screen uses.
            Link(destination: url.appending(queryItems: [URLQueryItem(name: "action", value: "open-uber")])) {
                Label("Open Uber", systemImage: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(ActivityColor.midnight)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(ActivityColor.mint, in: Capsule())
            }
        }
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
                    } else if let range = state.journeyRange, state.isAirborne || projected {
                        HStack {
                            FlightProgress(range: range)
                            if projected { Text("Unconfirmed").font(.caption) }
                            else { CountdownLabel(state: state).font(.caption) }
                        }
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
    if context.isStale || (state.checkinCloses ?? .distantPast) <= .now ||
        !["scheduled", "check_in", "unknown"].contains(state.status) {
        state.checkinCloses = nil
    }
    return state
}

private func deepLink(_ flight: FlightActivityAttributes) -> URL? {
    URL(string: "flightnudge://flight/\(flight.flightId)")
}

/// System timer progress continues between renders. Plane position is an estimate at render time.
private struct FlightProgress: View {
    let range: ClosedRange<Date>

    var body: some View {
        let duration = range.upperBound.timeIntervalSince(range.lowerBound)
        let fraction = min(1, max(0, Date.now.timeIntervalSince(range.lowerBound) / duration))
        ProgressView(timerInterval: range, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
            .progressViewStyle(.linear)
            .tint(ActivityColor.mint)
            .padding(.horizontal, 9)
            .overlay {
                GeometryReader { proxy in
                    Image(systemName: "airplane")
                        .font(.caption)
                        .foregroundStyle(ActivityColor.mint)
                        .background(Circle().fill(ActivityColor.midnight))
                        .position(x: 9 + max(0, proxy.size.width - 18) * fraction, y: proxy.size.height / 2)
                }
            }
            .frame(height: 18)
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityLabel("Estimated flight progress")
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
                if let range = state.journeyRange, state.isAirborne || projected {
                    FlightProgress(range: range)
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
            Text("Updated \(state.updatedAt, style: .time)")
                .font(.caption2)
                .foregroundStyle(ActivityColor.pearl)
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
