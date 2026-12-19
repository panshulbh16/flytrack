import FlyTrackCore
import SwiftUI

// The Delay report (docs/AIR_TIME_SPEC.md section 5), from the selected chip's `my_passport` answer. Delayed means
// the flight reached the gate 15 minutes or more after the planned arrival time, and the screen says so in words.

/// A 6 pt capsule track with a fill for a share of 0...1 (at least 6 pt wide when above 0). Decorative: the figures
/// next to it carry the meaning.
struct ShareBar: View {
    var fraction: Double
    var fill: Color

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(FlyColor.highlight)
                Capsule()
                    .fill(fill)
                    .frame(width: fraction > 0 ? max(6, geometry.size.width * min(1, fraction)) : 0)
            }
        }
        .frame(height: 6)
        .motionAnimation(FlyMotion.standard, value: fraction)
        .accessibilityHidden(true)
    }
}

struct DelayReportScreen: View {
    @ObservedObject var shell: AppShell
    @State private var screenWidth: CGFloat = 0
    @State private var shareItem: ShareImageItem?
    @State private var shareFailed = false

    private var store: AirTimeStore { shell.airTimeStore }

    /// 16 pt, or 20 pt on wide phones (400 pt and up).
    private var gutter: CGFloat { screenWidth >= 400 ? 20 : 16 }

    var body: some View {
        let state = store.state
        PaperScreen {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    content(state)
                }
                .padding(.horizontal, gutter)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                AirTimePinnedChips(shell: shell, gutter: gutter)
            }
            .pullToRefresh { await store.refresh() }
        }
        .navigationTitle(String(localized: "Delay report"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Share (docs/AIR_TIME_SPEC.md 5.4): only once there is a report (a flight with a known arrival).
            if let airTime = state.airTime, airTime.delayed.known > 0 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "Share delay report"), systemImage: "square.and.arrow.up") { share(airTime) }
                }
            }
        }
        .sheet(item: $shareItem) { item in
            ImageActivitySheet(image: item.image, text: item.text).ignoresSafeArea()
        }
        .alert(String(localized: "Couldn't share the card. Try again."), isPresented: $shareFailed) {
            Button(String(localized: "OK"), role: .cancel) {}
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { screenWidth = $0 }
        .airTimeAnnouncement(state)
        .task { await store.load() }
    }

    private func share(_ airTime: AirTime) {
        guard let image = renderDelayReportCard(airTime) else {
            shareFailed = true
            return
        }
        shareItem = ShareImageItem(image: image, text: delayReportShareText(airTime))
    }

    @ViewBuilder
    private func content(_ state: AirTimeState) -> some View {
        if let airTime = state.airTime {
            if state.problem != nil {
                AirTimeStaleNotice { Task { await store.refresh() } }
            }
            // P3 B12: crew mode hides Pro offers.
            if airTime.base.proLimited && !shell.pro.state.isPro && !shell.hidesUpsells {
                AirTimeProPrompt { shell.path.append(Route.paywall) }
            }
            let delayed = airTime.delayed
            if delayed.known == 0 {
                FlyStateView(
                    title: String(localized: "No delays to report"),
                    message: String(localized: "Delays show up after flights you track have landed."),
                    systemImage: "clock"
                )
                .padding(.top, 24)
            } else {
                shareCard(airTime)
                if delayed.count > 0 {
                    lostCard(airTime)
                    if let worst = delayed.worst { worstCard(worst) }
                    if !airTime.airlineDelay.isEmpty { airlinesCard(airTime.airlineDelay) }
                }
            }
        } else if let problem = state.problem, !state.isLoading {
            FlyStateView(
                title: String(localized: "Couldn't load your Air Time"),
                message: airTimeProblemText(problem),
                systemImage: problem == .offline ? "wifi.slash" : "exclamationmark.triangle",
                actionTitle: String(localized: "Try again"),
                action: { Task { await store.refresh() } }
            )
            .padding(.top, 24)
        } else {
            AirTimeSkeleton()
        }
    }

    // MARK: cards

    /// The share of late flights (card 3).
    private func shareCard(_ airTime: AirTime) -> some View {
        let delayed = airTime.delayed
        let percent = delayed.pct ?? 0
        let percentText = String(localized: "\(percent)%")
        let allOnTime = delayed.count == 0
        let caption = allOnTime ? String(localized: "Every flight arrived on time") : String(localized: "of your flights arrived late")
        let detail = String(localized: "\(delayed.count) of \(delayed.known) flights arrived 15 minutes or more after the planned time")
        let unknown = max(0, airTime.base.flights - delayed.known)
        let unknownLine = unknown > 0 ? String(localized: "\(unknown) flights have no arrival time and are left out.") : nil
        let spokenPercent = String(localized: "\(percent) percent")
        var spokenParts: [String] = ["\(spokenPercent) \(caption).", "\(detail)."]
        if let unknownLine { spokenParts.append(unknownLine) }
        let spoken = spokenParts.joined(separator: " ")
        return VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: percentText)
                .numeralFont(64, weight: .bold)
                .foregroundStyle(FlyColor.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .rollingDigits(value: percentText)
            Text(verbatim: caption)
                .font(FlyFont.text(.title3, weight: .semibold))
                .foregroundStyle(allOnTime ? FlyColor.onTime : FlyColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: detail)
                .font(FlyFont.text(.footnote))
                .foregroundStyle(FlyColor.muted)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            if let unknownLine {
                Text(verbatim: unknownLine)
                    .font(FlyFont.text(.footnote))
                    .foregroundStyle(FlyColor.muted)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .flyCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    /// Time lost and its share of the time in the air (card 4).
    private func lostCard(_ airTime: AirTime) -> some View {
        let lost = airTime.delayed.totalMin
        let airborne = airTime.base.airborneMinutes
        let share = lostShare(lostMin: lost, airborneMin: airborne)
        let percent = lostSharePercent(lostMin: lost, airborneMin: airborne)
        let shareLine: String?
        if airborne > 0 && lost > 0 {
            shareLine = percent == 0
                ? String(localized: "That is less than \(1)% of your time in the air")
                : String(localized: "That is \(percent)% of your time in the air")
        } else {
            shareLine = nil
        }
        let average = averageDelayLine(airTime)
        let lostTitle = String(localized: "Time lost to delays")
        var spokenParts: [String] = ["\(lostTitle), \(spokenDuration(lost))."]
        if let shareLine { spokenParts.append("\(shareLine).") }
        if let average { spokenParts.append("\(average).") }
        let spoken = spokenParts.joined(separator: " ")
        return RuledCard(rule: FlyColor.delayedLine) {
            VStack(alignment: .leading, spacing: 8) {
                FlyCaption(text: String(localized: "Time lost to delays"))
                LostTimeFigure(minutes: lost)
                if let shareLine {
                    ShareBar(fraction: share, fill: FlyColor.delayedLine)
                        .padding(.top, 2)
                    Text(verbatim: shareLine)
                        .font(FlyFont.text(.footnote))
                        .foregroundStyle(FlyColor.muted)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let average {
                    Text(verbatim: average)
                        .font(FlyFont.text(.callout))
                        .foregroundStyle(FlyColor.ink)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    /// The longest delay (card 5). Opens the flight when the server named one.
    @ViewBuilder
    private func worstCard(_ worst: DelayedWorst) -> some View {
        let duration = durationDisplay(worst.arrDelayMin)
        let flight = [worst.carrier, worst.number].filter { !$0.isEmpty }.joined(separator: " ")
        let route = "\(worst.dep) → \(worst.arr)"
        let detail = ([flight.isEmpty ? nil : flight, route, worst.date.map { airTimeDate($0) }] as [String?])
            .compactMap { $0 }
            .joined(separator: " · ")
        let spoken = [String(localized: "Longest delay"), spokenDuration(worst.arrDelayMin), detail].joined(separator: ", ")
        let card = VStack(alignment: .leading, spacing: 6) {
            FlyCaption(text: String(localized: "Longest delay"))
            Text(verbatim: duration)
                .numeralFont(30)
                .foregroundStyle(FlyColor.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .rollingDigits(value: duration)
            Text(verbatim: detail)
                .font(FlyFont.text(.footnote))
                .foregroundStyle(FlyColor.muted)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .flyCard()
        if let flightId = worst.flightId {
            Button { shell.openFlight(flightId) } label: { card }
                .buttonStyle(PressableCardStyle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken)
        } else {
            card
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken)
        }
    }

    /// Airlines by time lost (card 6): up to five rows in the server's order, each with a bar relative to the first.
    private func airlinesCard(_ airlines: [AirlineDelay]) -> some View {
        let rows = Array(airlines.prefix(5))
        let longest = Double(rows.map(\.totalMin).max() ?? 0)
        return VStack(alignment: .leading, spacing: 14) {
            FlyCaption(text: String(localized: "Airlines by time lost"))
            ForEach(Array(rows.enumerated()), id: \.element.carrier) { index, airline in
                let name = airlineDisplayName(name: airline.name, carrier: airline.carrier) ?? airline.carrier
                let duration = durationDisplay(airline.totalMin)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 10) {
                        AirlineMonogramTile(carrier: airline.carrier, size: 28)
                        Text(verbatim: name)
                            .font(FlyFont.text(.headline))
                            .foregroundStyle(FlyColor.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text(verbatim: duration)
                            .font(FlyFont.text(.subheadline, weight: .medium))
                            .foregroundStyle(FlyColor.ink)
                            .monospacedDigit()
                            .rollingDigits(value: duration)
                    }
                    ShareBar(
                        fraction: barFraction(Double(airline.totalMin), max: longest),
                        fill: index == 0 ? FlyColor.delayedLine : FlyColor.accentLine
                    )
                    Text(String(localized: "\(airline.delayed) of \(airline.flights) flights late"))
                        .font(FlyFont.text(.footnote))
                        .foregroundStyle(FlyColor.muted)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "\(name), \(spokenDuration(airline.totalMin)) lost, \(airline.delayed) of \(airline.flights) flights late"))
            }
        }
        .flyCard()
    }
}
