import FlyTrackCore
import SwiftUI

// Shared pieces of the Air Time surfaces (docs/AIR_TIME_SPEC.md section 2): the year chips, the boarding-pass stub
// card with its perforation, the label-over-value fields, the three cards of the tab, the Pro prompt, the airline
// monogram tile and the Flight log row. Midnight & Pearl tokens only; the airline tile colours are the one addition.

extension Color {
    /// 0xRRGGBB.
    init(rgb: UInt32) {
        self.init(red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

// MARK: - wording

/// "11d 15h", "21h 24m", "45m".
func airTimeDisplay(_ minutes: Int) -> String {
    let parts = airTimeParts(minutes)
    if parts.days > 0 { return String(localized: "\(parts.days)d \(parts.hours)h") }
    if parts.hours > 0 { return String(localized: "\(parts.hours)h \(parts.minutes)m") }
    return String(localized: "\(parts.minutes)m")
}

/// "52 min", "12 h": the one big figure of time lost.
func lostTimeDisplay(_ minutes: Int) -> String {
    let parts = lostTimeParts(minutes)
    return parts.unit == .minutes ? String(localized: "\(parts.value) min") : String(localized: "\(parts.value) h")
}

/// "52 min", "1 h 12 min", "2 h".
func durationDisplay(_ minutes: Int) -> String {
    let m = max(0, minutes)
    if m < 60 { return String(localized: "\(m) min") }
    if m % 60 == 0 { return String(localized: "\(m / 60) h") }
    return String(localized: "\(m / 60) h \(m % 60) min")
}

/// A duration as VoiceOver should say it: "11 days, 15 hours".
func spokenDuration(_ minutes: Int) -> String {
    Duration.seconds(max(0, minutes) * 60).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide))
}

/// "29 Nov 2026" by default; `pattern` is a date format pattern ("d MMMM yyyy" for VoiceOver).
func airTimeDate(_ date: LocalDate, pattern: String = "d MMM yyyy") -> String {
    let formatter = DateFormatter()
    formatter.locale = appLocale
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = pattern
    return formatter.string(from: date.startOfDayUTC())
}

/// The scope line under a figure: "All time", "Last 12 months" or the year.
func airTimeScopeLine(_ airTime: AirTime) -> String {
    switch airTime.base.scope {
    case .all: return String(localized: "All time")
    case .last12: return String(localized: "Last 12 months")
    case .year: return String(airTime.base.year)
    }
}

// MARK: - year chips (2.3)

/// The chips row: the overview chip, then each year, newest first. It scrolls sideways and never wraps.
struct AirTimeChipsRow: View {
    let chips: [AirTimeChip]
    let selection: AirTimeSelection
    var gutter: CGFloat = 16
    let select: (AirTimeSelection) -> Void
    @State private var ticks = 0

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(chips, id: \.self) { chip in
                    let selected = chip.selection == selection
                    Button {
                        guard !selected else { return }
                        ticks += 1
                        select(chip.selection)
                    } label: {
                        HStack(spacing: 4) {
                            if chip.locked {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(selected ? FlyColor.paper : FlyColor.faint)
                            }
                            Text(verbatim: title(chip))
                                .font(FlyFont.text(.headline))
                                .monospacedDigit()
                                .foregroundStyle(selected ? FlyColor.paper : FlyColor.muted)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .background(selected ? FlyColor.primary : Color.clear, in: .rect(cornerRadius: 8))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(spoken(chip))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, gutter)
        }
        .sensoryFeedback(FlyHaptics.timelineToggle, trigger: ticks)
    }

    private func title(_ chip: AirTimeChip) -> String {
        switch chip.kind {
        case .all: return String(localized: "All time")
        case .last12: return String(localized: "Last 12 months")
        case .year(let year): return String(year)
        }
    }

    private func spoken(_ chip: AirTimeChip) -> String {
        if case .year(let year) = chip.kind, chip.locked {
            return String(localized: "\(String(year)), older flights need Pro")
        }
        return title(chip)
    }
}

// MARK: - stub card (2.1)

/// The colours a stub card is drawn with: the app's tokens on screen, the fixed share palette in a share image.
struct StubPalette {
    var surface: Color
    var line: Color
    /// What shows through the notches: the background the card sits on.
    var backdrop: Color

    static let screen = StubPalette(surface: FlyColor.paperRaised, line: FlyColor.outlineVariant, backdrop: FlyColor.paper)
}

private struct PerforationLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

/// A dashed tear line from edge to edge with a half-circle notch at each end.
struct Perforation: View {
    var palette = StubPalette.screen

    var body: some View {
        PerforationLine()
            .stroke(palette.line, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            .frame(height: 16)
            .overlay(alignment: .leading) { notch.offset(x: -8) }
            .overlay(alignment: .trailing) { notch.offset(x: 8) }
            .accessibilityHidden(true)
    }

    private var notch: some View {
        Circle()
            .fill(palette.backdrop)
            .overlay(Circle().strokeBorder(palette.line, lineWidth: 1))
            .frame(width: 16, height: 16)
    }
}

/// A card cut in two by a perforation, like a boarding-pass stub.
struct StubCard<Top: View, Bottom: View>: View {
    var palette = StubPalette.screen
    /// Share images have no shadow.
    var raised = true
    @ViewBuilder var top: () -> Top
    @ViewBuilder var bottom: () -> Bottom
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        VStack(spacing: 0) {
            top()
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            Perforation(palette: palette)
            bottom()
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background {
            ZStack {
                shape.fill(palette.surface)
                shape.strokeBorder(palette.line, lineWidth: 1)
            }
        }
        .clipShape(shape)
        .shadow(color: Color(rgb: 0x1C2433).opacity(raised && colorScheme != .dark ? 0.08 : 0), radius: 18, y: 8)
    }
}

// MARK: - fields

/// One printed field: a small label over a value, with an optional line under it.
struct AirTimeField: Identifiable {
    var id: String
    var label: String
    var value: String
    var sub: String? = nil
    /// The value as VoiceOver should say it, when it differs from `value`.
    var spokenValue: String? = nil

    var spoken: String {
        [label, spokenValue ?? value, sub].compactMap { $0 }.joined(separator: ", ")
    }
}

/// The fields of the summary card (2.4). `includesTime` puts time in the air first (Route map, share images).
@MainActor
func airTimeFields(_ airTime: AirTime, crewMode: Bool, includesTime: Bool = false) -> [AirTimeField] {
    let base = airTime.base
    var fields: [AirTimeField] = []
    if includesTime {
        fields.append(AirTimeField(
            id: "time", label: String(localized: "Time in the air"), value: airTimeDisplay(base.airborneMinutes),
            spokenValue: spokenDuration(base.airborneMinutes)
        ))
    }
    fields.append(AirTimeField(
        id: "flights", label: String(localized: "Flights"), value: base.flights.formatted(),
        sub: airTime.longHaul > 0 ? String(localized: "\(airTime.longHaul) long-haul") : nil
    ))
    fields.append(AirTimeField(
        id: "distance", label: String(localized: "Distance"), value: String(localized: "\(base.distanceKm.formatted()) km"),
        sub: showsEarthLaps(airTime.earthLaps)
            ? String(localized: "\(earthLapsText(airTime.earthLaps, locale: appLocale))× around the world") : nil
    ))
    fields.append(AirTimeField(id: "airports", label: String(localized: "Airports"), value: base.airports.count.formatted()))
    fields.append(AirTimeField(id: "airlines", label: String(localized: "Airlines"), value: base.airlines.count.formatted()))
    fields.append(AirTimeField(id: "countries", label: String(localized: "Countries"), value: base.countries.count.formatted()))
    // P3 B12: crew count gate-to-gate hours.
    if crewMode && base.blockMinutes > 0 {
        fields.append(AirTimeField(
            id: "block", label: String(localized: "Gate-to-gate hours"),
            value: String(localized: "\(blockHours(minutes: base.blockMinutes)) h")
        ))
    }
    return fields
}

/// Fields in two columns; one column at accessibility text sizes. Each field is one VoiceOver element.
struct AirTimeFieldGrid: View {
    let fields: [AirTimeField]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let columns = typeSize.isAccessibilitySize
            ? [GridItem(.flexible(), alignment: .topLeading)]
            : [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
            ForEach(fields) { field in
                VStack(alignment: .leading, spacing: 2) {
                    Text(field.label)
                        .font(FlyFont.caption)
                        .foregroundStyle(FlyColor.accent)
                    Text(verbatim: field.value)
                        .numeralFont(30)
                        .foregroundStyle(FlyColor.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .rollingDigits(value: field.value)
                    if let sub = field.sub {
                        Text(verbatim: sub)
                            .font(FlyFont.text(.footnote))
                            .foregroundStyle(FlyColor.muted)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(field.spoken)
            }
        }
    }
}

/// A full-width row button on a sunken fill with a chevron ("Route map and all stats", "Delay report").
struct AirTimeRowButton: View {
    var title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(FlyFont.text(.headline))
                    .foregroundStyle(FlyColor.ink)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(FlyColor.faint)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(FlyColor.paperSunken, in: .rect(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableCardStyle())
    }
}

// MARK: - the tab's cards (2.4 to 2.7)

/// Time in the air over the perforation, the printed fields under it, and the way into the Route map.
struct AirTimeSummaryCard: View {
    let airTime: AirTime
    let crewMode: Bool
    /// Shares the Air Time card image; nil hides the button.
    var share: (() -> Void)?
    let openRouteMap: () -> Void

    var body: some View {
        let time = airTimeDisplay(airTime.base.airborneMinutes)
        StubCard {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center) {
                    FlyCaption(text: String(localized: "Time in the air"))
                    Spacer(minLength: 8)
                    if let share {
                        Button(action: share) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 17))
                                .foregroundStyle(FlyColor.muted)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Share my Air Time"))
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: time)
                        .numeralFont(64, weight: .bold)
                        .foregroundStyle(FlyColor.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .rollingDigits(value: time)
                    Text(verbatim: airTimeScopeLine(airTime))
                        .font(FlyFont.text(.footnote))
                        .foregroundStyle(FlyColor.muted)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel([
                    String(localized: "Time in the air"), spokenDuration(airTime.base.airborneMinutes), airTimeScopeLine(airTime),
                ].joined(separator: ", "))
            }
        } bottom: {
            VStack(alignment: .leading, spacing: 20) {
                AirTimeFieldGrid(fields: airTimeFields(airTime, crewMode: crewMode))
                AirTimeRowButton(title: String(localized: "Route map and all stats"), action: openRouteMap)
            }
        }
    }
}

/// A big figure with its unit in a smaller, muted style on the same baseline ("12 h", "52 min").
struct LostTimeFigure: View {
    let minutes: Int

    var body: some View {
        let whole = lostTimeDisplay(minutes)
        let pieces = whole.split(separator: " ", maxSplits: 1).map { String($0) }
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: pieces.first ?? whole)
                .numeralFont(64, weight: .bold)
                .foregroundStyle(FlyColor.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .rollingDigits(value: whole)
            if pieces.count > 1 {
                Text(verbatim: pieces[1])
                    .font(FlyFont.text(.title2))
                    .foregroundStyle(FlyColor.muted)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenDuration(lostTimeParts(minutes).unit == .hours ? lostTimeParts(minutes).value * 60 : minutes))
    }
}

/// A flyCard with a 3 pt leading rule in a status hue.
struct RuledCard<Content: View>: View {
    var rule: Color
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .flyCard()
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(rule)
                    .frame(width: 3)
                    .padding(.vertical, 14)
                    .accessibilityHidden(true)
            }
    }
}

/// "Late flights arrived 25 min late on average"; nil when no flight was late.
@MainActor
func averageDelayLine(_ airTime: AirTime) -> String? {
    airTime.avgDelayMin.map { String(localized: "Late flights arrived \(durationDisplay($0)) late on average") }
}

/// Time lost to delays (2.5): the figure, the average, and the way into the Delay report.
struct AirTimeDelayCard: View {
    let airTime: AirTime
    let openReport: () -> Void

    var body: some View {
        let delayed = airTime.delayed
        RuledCard(rule: rule(delayed)) {
            VStack(alignment: .leading, spacing: 8) {
                FlyCaption(text: String(localized: "Time lost to delays"))
                if delayed.known == 0 {
                    Text(String(localized: "No arrival times yet. Delays show up after flights you track have landed."))
                        .font(FlyFont.text(.callout))
                        .foregroundStyle(FlyColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else if delayed.count == 0 {
                    Text(String(localized: "Every flight arrived on time"))
                        .font(FlyFont.statusWord)
                        .foregroundStyle(FlyColor.onTime)
                        .fixedSize(horizontal: false, vertical: true)
                    AirTimeRowButton(title: String(localized: "Delay report"), action: openReport)
                        .padding(.top, 4)
                } else {
                    LostTimeFigure(minutes: delayed.totalMin)
                    if let line = averageDelayLine(airTime) {
                        Text(verbatim: line)
                            .font(FlyFont.text(.callout))
                            .foregroundStyle(FlyColor.muted)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    AirTimeRowButton(title: String(localized: "Delay report"), action: openReport)
                        .padding(.top, 4)
                }
            }
        }
    }

    private func rule(_ delayed: DelayedStats) -> Color {
        if delayed.known == 0 { return FlyColor.outlineVariant }
        return delayed.count == 0 ? FlyColor.onTimeLine : FlyColor.delayedLine
    }
}

/// The plane flown most (2.6). No action.
struct AirTimePlaneCard: View {
    let plane: CountedAircraft

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                FlyCaption(text: String(localized: "Most-flown plane"))
                Text(verbatim: plane.model)
                    .font(FlyFont.text(.title, weight: .bold))
                    .foregroundStyle(FlyColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(String(localized: "\(plane.count) flights"))
                    .font(FlyFont.text(.footnote))
                    .foregroundStyle(FlyColor.muted)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            Image(systemName: "airplane")
                .font(.system(size: 28))
                .foregroundStyle(FlyColor.faint)
                .accessibilityHidden(true)
        }
        .flyCard()
        .accessibilityElement(children: .combine)
    }
}

/// The free plan covers the last 12 months (2.7). Not dismissible. Hidden by the caller in crew mode and for Pro.
struct AirTimeProPrompt: View {
    let openPaywall: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "See your full Air Time"))
                .font(FlyFont.text(.title3, weight: .semibold))
                .foregroundStyle(FlyColor.ink)
            Text(String(localized: "The free plan covers your last 12 months. FlightNudge Pro adds every older flight to your map and numbers."))
                .font(FlyFont.text(.subheadline))
                .foregroundStyle(FlyColor.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button(String(localized: "See plans"), action: openPaywall)
                .font(FlyFont.text(.headline))
                .hitTarget()
        }
        .flyCard()
    }
}

/// "Couldn't load your Air Time" over numbers kept from earlier, with "Try again".
struct AirTimeStaleNotice: View {
    let retry: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(FlyColor.muted)
                .accessibilityHidden(true)
            Text(String(localized: "Couldn't load your Air Time"))
                .font(FlyFont.text(.subheadline))
                .foregroundStyle(FlyColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(String(localized: "Try again"), action: retry)
                .font(FlyFont.text(.subheadline, weight: .semibold))
                .hitTarget()
        }
        .flyCard(padding: 12)
    }
}

/// Placeholder cards while a chip loads: they keep the cards' frames (2.10). One VoiceOver element.
struct AirTimeSkeleton: View {
    var cards = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(0..<cards, id: \.self) { index in
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: "Time in the air")
                        .font(FlyFont.caption)
                    Text(verbatim: "11d 15h")
                        .numeralFont(index == 0 ? 64 : 38, weight: .bold)
                    Text(verbatim: "Last 12 months of flights")
                        .font(FlyFont.text(.footnote))
                    if index == 0 {
                        Text(verbatim: "Flights and distance")
                            .font(FlyFont.text(.title))
                            .padding(.top, 24)
                        Text(verbatim: "Airports and airlines")
                            .font(FlyFont.text(.title))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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

// MARK: - airline monogram tile (3.7)

/// The two-character airline code in white on one flat colour. Not a logo. Hidden from VoiceOver: the row's label
/// names the airline. The text does not follow Dynamic Type (it is a mark).
struct AirlineMonogramTile: View {
    var carrier: String?
    var size: CGFloat = 40

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size >= 40 ? 8 : 6)
        ZStack {
            if let code = monogramCode(carrier), let color = monogramColor(code) {
                shape.fill(Color(rgb: color))
                Text(verbatim: code)
                    .font(.system(size: size >= 40 ? 15 : 11, weight: .semibold))
                    .foregroundStyle(Color.white)
            } else {
                shape.fill(FlyColor.highlight)
                Image(systemName: "airplane")
                    .font(.system(size: size * 0.42))
                    .foregroundStyle(FlyColor.muted)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Flight log row (3.5)

/// "IndiGo 6E 1248, Singapore to Bengaluru, 29 November 2026", plus "added from your calendar".
@MainActor
func spokenLogRow(_ row: PastFlight) -> String {
    let cities = String(localized: "\(row.depCity ?? row.dep) to \(row.arrCity ?? row.arr)")
    let who = [airlineDisplayName(name: row.airlineName, carrier: row.carrier), row.flightLabel]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
    var parts: [String] = []
    if !who.isEmpty { parts.append(who.joined(separator: " ")) }
    parts.append(cities)
    if let date = row.date { parts.append(airTimeDate(date, pattern: "d MMMM yyyy")) }
    if row.src == .calendar { parts.append(String(localized: "added from your calendar")) }
    return parts.joined(separator: ", ")
}

/// A Flight log row. Comfortable: the airline tile, "6E 1248 · SIN → BLR" with the date, and the two cities.
/// Compact (3.4, 3.5): one line with a small tile, the flight, the route and a short date.
/// Tappable only for a tracked flight (`open` is nil for a calendar flight).
struct FlightLogRowView: View {
    let row: PastFlight
    var sort: FlightLogSort = .dateDesc
    /// The caller passes the effective density (comfortable at accessibility text sizes).
    var density: FlightLogDensity = .comfortable
    var open: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let open {
            Button(action: open) { content }
                .buttonStyle(PressableCardStyle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spokenLogRow(row))
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spokenLogRow(row))
        }
    }

    @ViewBuilder
    private var content: some View {
        if density == .compact && !typeSize.isAccessibilitySize {
            compactContent
        } else {
            comfortableContent
        }
    }

    /// One line, at least 44 pt: "6E 1248", "SIN → BLR" and "29 Nov" (with the year when the group is not a year).
    private var compactContent: some View {
        HStack(alignment: .center, spacing: 10) {
            AirlineMonogramTile(carrier: row.carrier, size: 28)
            if let flight = row.flightLabel {
                Text(verbatim: flight)
                    .font(FlyFont.text(.callout, weight: .semibold))
                    .foregroundStyle(FlyColor.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            Text(verbatim: row.routeCodes)
                .font(FlyFont.text(.callout))
                .foregroundStyle(FlyColor.muted)
                .lineLimit(1)
            Spacer(minLength: 8)
            dateLabel(pattern: sort.groupsByYear ? "d MMM" : "d MMM yyyy")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var comfortableContent: some View {
        HStack(alignment: .center, spacing: 12) {
            AirlineMonogramTile(carrier: row.carrier, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                if typeSize.isAccessibilitySize {
                    Text(verbatim: firstLine).font(FlyFont.text(.footnote)).foregroundStyle(FlyColor.muted)
                    dateLabel()
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: firstLine)
                            .font(FlyFont.text(.footnote))
                            .foregroundStyle(FlyColor.muted)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        dateLabel()
                    }
                }
                Text(String(localized: "\(row.depCity ?? row.dep) to \(row.arrCity ?? row.arr)"))
                    .font(FlyFont.text(.headline))
                    .foregroundStyle(FlyColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// "6E 1248 · SIN → BLR", with the plane or its registration under those sorts; the route alone without a number.
    private var firstLine: String {
        var parts: [String] = []
        if let flight = row.flightLabel { parts.append(flight) }
        parts.append(row.routeCodes)
        if sort == .plane, let model = row.aircraftModel { parts.append(model) }
        if sort == .reg, let registration = row.aircraftReg { parts.append(registration) }
        return parts.joined(separator: " · ")
    }

    /// The date ("29 Nov 2026" by default), after a calendar glyph for a flight added from the calendar.
    private func dateLabel(pattern: String = "d MMM yyyy") -> some View {
        HStack(spacing: 4) {
            if row.src == .calendar {
                Image(systemName: "calendar")
                    .font(.system(size: 14))
                    .foregroundStyle(FlyColor.faint)
            }
            if let date = row.date {
                Text(verbatim: airTimeDate(date, pattern: pattern))
                    .font(FlyFont.text(.footnote))
                    .foregroundStyle(FlyColor.muted)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .layoutPriority(1)
    }
}
