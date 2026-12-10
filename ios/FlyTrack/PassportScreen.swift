import FlyTrackCore
import SwiftUI
import UIKit

/// The "All stats" sections of the Route map screen (docs/AIR_TIME_SPEC.md 4.4), moved here from the old stats screen
/// with the same data and wording: highlights, flights by month, airports, airlines, planes, carbon footprint, the
/// Year in the air card with "Share my year", and the flights added from the calendar.
struct AirTimeAllStats: View {
    @ObservedObject var shell: AppShell
    let airTime: AirTime
    let today: LocalDate
    /// Calendar import v2 section 7.7: flights added from the calendar (`my_logbook()`).
    let logbookLegs: [LogbookLeg]
    let removeLeg: (LogbookLeg) -> Void
    @State private var palette = CardPalette.light
    @State private var shareItem: ShareImageItem?
    @State private var shareFailed = false

    private var passport: Passport { airTime.base }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !passport.isEmpty {
                highlights
                MonthChart(bars: passport.monthBars(today: today))
                    .flyCard()
                countedList(String(localized: "Airports"), passport.airports.prefix(passportListLimit).map { CountedRow(title: $0.iata, count: $0.count) })
                countedList(String(localized: "Airlines"), passport.airlines.prefix(passportListLimit).map {
                    CountedRow(title: airlineDisplayName(name: $0.name, carrier: $0.carrier) ?? $0.carrier, count: $0.count, carrier: $0.carrier, showsTile: true)
                })
                countedList(String(localized: "Planes"), passport.aircraft.prefix(passportListLimit).map { CountedRow(title: $0.model, count: $0.count) })
                section(String(localized: "Carbon footprint")) {
                    Text(String(localized: "About \(passport.co2Kg.formatted()) kg CO₂"))
                        .font(FlyFont.sans(17, weight: .medium, relativeTo: .headline))
                        .monospacedDigit()
                    Text(String(localized: "Estimate for one economy seat, from the distance flown. Real emissions depend on the plane, the cabin and how full the flight was."))
                        .font(FlyFont.sans(13, relativeTo: .footnote))
                        .foregroundStyle(FlyColor.muted)
                }
                // Year in the air: the current year's card, as before.
                if passport.year == today.year, let card = passport.yearInReviewCard(today: today) {
                    shareSection(card)
                }
            }
            LogbookSection(legs: logbookLegs, remove: removeLeg)
        }
        .sheet(item: $shareItem) { item in
            ImageActivitySheet(image: item.image, text: item.text).ignoresSafeArea()
        }
        .alert(String(localized: "Couldn't share the card. Try again."), isPresented: $shareFailed) {
            Button(String(localized: "OK"), role: .cancel) {}
        }
    }

    @ViewBuilder
    private var highlights: some View {
        let showsBlock = shell.p3.crewMode && passport.blockMinutes > 0
        let hasAny = showsBlock || passport.longest != nil || passport.topRoute != nil || passport.delay.onTimePct != nil
            || passport.delay.worst != nil
        if hasAny {
            section(String(localized: "Highlights")) {
                // P3 B12: crew count block hours (off-block to on-block).
                if showsBlock {
                    highlightRow(String(localized: "Gate-to-gate hours"), String(localized: "\(blockHours(minutes: passport.blockMinutes)) h"))
                }
                if let longest = passport.longest {
                    // A calendar flight without a number shows the route only (calendar import v2).
                    highlightRow(String(localized: "Longest flight"), "\(longest.routeLabel) · \(longest.distanceKm.formatted()) km")
                }
                if let route = passport.topRoute {
                    highlightRow(String(localized: "Most flown route"), String(localized: "\(route.dep) → \(route.arr), \(route.count) times"))
                }
                if let onTime = passport.delay.onTimePct {
                    highlightRow(String(localized: "Departed on time"), "\(onTime)%")
                }
                // No departure-based "Time lost to delays" row here (docs/AIR_TIME_SPEC.md 4.4): the Air Time delay card
                // shows the arrival-based figure under that label, and two numbers with one name would not agree.
                if let worst = passport.delay.worst {
                    highlightRow(String(localized: "Longest delay"), "\(worst.carrier) \(worst.number) · \(durationText(minutes: worst.depDelayMin))")
                }
            }
        }
    }

    private func highlightRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(FlyFont.sans(14, relativeTo: .subheadline)).foregroundStyle(FlyColor.muted)
            Spacer(minLength: 12)
            Text(value).font(FlyFont.sans(15, weight: .medium, relativeTo: .body)).monospacedDigit().multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    /// One row of a counted list; airlines carry their monogram tile.
    private struct CountedRow {
        var title: String
        var count: Int
        var carrier: String? = nil
        var showsTile = false
    }

    @ViewBuilder
    private func countedList(_ title: String, _ items: [CountedRow]) -> some View {
        if !items.isEmpty {
            section(title) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 10) {
                        if item.showsTile { AirlineMonogramTile(carrier: item.carrier, size: 28) }
                        highlightRow(item.title, String(localized: "\(item.count)×"))
                    }
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            FlyCaption(text: title)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .flyCard()
    }

    private func shareSection(_ card: YearInReviewCardModel) -> some View {
        section(String(localized: "Year in the air")) {
            ScaledShareCard(model: card, palette: palette)
                .frame(maxWidth: shareCardSize.width)
                .clipShape(.rect(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(FlyColor.outlineVariant, lineWidth: 1))
                .frame(maxWidth: .infinity)
            Picker(String(localized: "Card style"), selection: $palette) {
                Text(String(localized: "Paper")).tag(CardPalette.light)
                Text(String(localized: "Night")).tag(CardPalette.night)
            }
            .pickerStyle(.segmented)
            Button {
                share(card)
            } label: {
                Label(String(localized: "Share my year"), systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(FlyColor.paper)
            .hitTarget()
        }
    }

    private func share(_ card: YearInReviewCardModel) {
        guard let image = renderShareCard(card, palette: palette) else {
            shareFailed = true
            return
        }
        shareItem = ShareImageItem(image: image, text: shareText(card))
    }
}

// MARK: - month chart

private struct MonthChart: View {
    let bars: [MonthBar]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Flights by month"))
                .font(FlyFont.sans(12, weight: .medium, relativeTo: .caption))
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(bars, id: \.month) { bar in
                    VStack(spacing: 4) {
                        if bar.flights > 0 {
                            Text("\(bar.flights)").font(FlyFont.sans(11, relativeTo: .caption2)).monospacedDigit()
                        }
                        RoundedRectangle(cornerRadius: 2)
                            .fill(bar.flights == 0 ? FlyColor.outlineVariant : FlyColor.accentLine)
                            .frame(height: bar.flights == 0 ? 2 : 6 + 70 * bar.fraction)
                        Text(monthInitial(bar.month))
                            .font(FlyFont.sans(11, relativeTo: .caption2))
                            .foregroundStyle(FlyColor.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(monthName(bar.month)): \(bar.flights)")
                }
            }
            .frame(height: 110, alignment: .bottom)
        }
    }
}

// MARK: - share card

/// Fixed palettes of the share card (docs/design-brief.md): HeyTurbulence's paper card and its "Night" card. The
/// card keeps its own colours so the image looks the same whatever the app theme. Same values as Android.
struct CardPalette: Hashable {
    var paper: Color
    var ink: Color
    var muted: Color
    var hairline: Color
    var decoration: Color
    var accentText: Color
    private var name: String

    static let light = CardPalette(
        paper: hex(0xF7F4EE), ink: hex(0x1C2433), muted: hex(0x5B6472),
        hairline: hex(0xE4E6EA), decoration: hex(0x8E96A3), accentText: hex(0x5B6472), name: "light"
    )
    static let night = CardPalette(
        paper: hex(0x0E1117), ink: hex(0xF2EEE6), muted: hex(0xA7ADB8),
        hairline: hex(0x2A303C), decoration: hex(0xB4BAC4), accentText: hex(0xB4BAC4), name: "night"
    )

    static func == (lhs: CardPalette, rhs: CardPalette) -> Bool { lhs.name == rhs.name }
    func hash(into hasher: inout Hasher) { hasher.combine(name) }

    private static func hex(_ value: UInt32) -> Color {
        Color(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

/// Share card proportions (portrait 4:5, fine for Instagram and WhatsApp). Drawn for a 360-point width.
let shareCardSize = CGSize(width: 360, height: 450)

/// Adapted from HeyTurbulence's share card: caption row, hairline, big bold title, the little numbers, a by-month
/// strip and three highlights. Fixed sizes (not Dynamic Type) so the shared image never overflows.
struct ShareCardView: View {
    let model: YearInReviewCardModel
    let palette: CardPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: "FLIGHTNUDGE")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(palette.ink)
                Spacer()
                Text(caption)
                    .font(.system(size: 8))
                    .foregroundStyle(palette.muted)
            }
            Spacer().frame(height: 9)
            Rectangle().fill(palette.hairline).frame(height: 1)
            Spacer().frame(height: 14)
            Text(titleHead)
                .font(.system(size: model.scope == .year ? 64 : 46, weight: .bold).monospacedDigit())
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(titleTail)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(palette.accentText)
            Spacer().frame(height: 16)
            HStack(alignment: .top, spacing: 12) {
                number(model.flights.formatted(), String(localized: "Flights")).frame(maxWidth: .infinity, alignment: .leading)
                number(model.distanceKm.formatted(), String(localized: "Km flown")).frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
                number(model.hours.formatted(), String(localized: "Hours in the sky")).frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer().frame(height: 10)
            HStack(alignment: .top, spacing: 12) {
                number(model.airports.formatted(), String(localized: "Airports")).frame(maxWidth: .infinity, alignment: .leading)
                number(model.countries.formatted(), String(localized: "Countries")).frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(maxWidth: .infinity)
            }
            Spacer().frame(height: 14)
            strip
            Spacer(minLength: 8)
            if let route = model.topRoute {
                highlight(String(localized: "Top route"), String(localized: "\(route.dep) → \(route.arr), \(route.count) times"))
            }
            if let longest = model.longest {
                highlight(String(localized: "Longest"), "\(longest.dep) → \(longest.arr) · \(longest.distanceKm.formatted()) km")
            }
            if let airline = model.topAirline {
                highlight(String(localized: "Flew most with"), airline)
            }
            Spacer().frame(height: 10)
            Rectangle().fill(palette.hairline).frame(height: 1)
            Spacer().frame(height: 8)
            Text(String(localized: "Tracked with FlightNudge"))
                .font(.system(size: 8.5))
                .foregroundStyle(palette.muted)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 22)
        .frame(width: shareCardSize.width, height: shareCardSize.height, alignment: .topLeading)
        .background(palette.paper)
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shareText(model))
    }

    private var caption: String {
        switch model.scope {
        case .year: String(localized: "Year in review")
        case .all: String(localized: "Air Time")
        case .last12: String(localized: "Last 12 months")
        }
    }

    private var titleHead: String {
        switch model.scope {
        case .year: String(model.year)
        case .all: String(localized: "My Air Time")
        case .last12: String(localized: "My year")
        }
    }

    private var titleTail: String { String(localized: "in the air") }

    private func number(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 24))
                .tracking(-0.5)
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.system(size: 7.5))
                .foregroundStyle(palette.muted)
                .lineLimit(1)
        }
    }

    private var strip: some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(model.bars, id: \.month) { bar in
                VStack(spacing: 3) {
                    UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2)
                        .fill(bar.flights == 0 ? palette.hairline : palette.decoration)
                        .frame(width: 11, height: bar.flights == 0 ? 1.5 : 4 + 24 * bar.fraction)
                    Text(monthInitial(bar.month))
                        .font(.system(size: 7))
                        .foregroundStyle(palette.muted)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 42, alignment: .bottom)
    }

    private func highlight(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 7.5))
                .foregroundStyle(palette.muted)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 11))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.vertical, 2)
    }
}

/// The card scaled down to the width available (the image itself is always drawn at 360 × 450 points).
private struct ScaledShareCard: View {
    let model: YearInReviewCardModel
    let palette: CardPalette

    var body: some View {
        GeometryReader { geometry in
            ShareCardView(model: model, palette: palette)
                .scaleEffect(min(1, geometry.size.width / shareCardSize.width), anchor: .topLeading)
        }
        .aspectRatio(shareCardSize.width / shareCardSize.height, contentMode: .fit)
    }
}

/// The card as a 3× PNG-ready image. ImageRenderer must run on the main actor.
@MainActor
func renderShareCard(_ model: YearInReviewCardModel, palette: CardPalette) -> UIImage? {
    let renderer = ImageRenderer(content: ShareCardView(model: model, palette: palette).environment(\.colorScheme, .light))
    renderer.scale = 3
    renderer.proposedSize = ProposedViewSize(shareCardSize)
    return renderer.uiImage
}

/// "My Air Time on FlightNudge: 53 flights, 196,901 km." (docs/AIR_TIME_SPEC.md 2.9), for every Air Time share image.
func airTimeShareText(flights: Int, distanceKm: Int) -> String {
    String(localized: "My Air Time on FlightNudge: \(flights.formatted()) flights, \(distanceKm.formatted()) km.")
}

private func shareText(_ model: YearInReviewCardModel) -> String {
    let flights = model.flights.formatted()
    let km = model.distanceKm.formatted()
    switch model.scope {
    case .year: return String(localized: "My \(String(model.year)) in the air: \(flights) flights, \(km) km. Tracked with FlightNudge.")
    case .all: return airTimeShareText(flights: model.flights, distanceKm: model.distanceKm)
    case .last12: return String(localized: "My last 12 months in the air: \(flights) flights, \(km) km. Tracked with FlightNudge.")
    }
}

/// "1 hr 5 min", "45 min" for delay totals.
private func durationText(minutes: Int) -> String {
    let hours = minutes / 60
    let rest = minutes % 60
    if hours == 0 { return String(localized: "\(rest) min") }
    if rest == 0 { return String(localized: "\(hours) hr") }
    return String(localized: "\(hours) hr \(rest) min")
}

private func calendarDate(_ month: YearMonth) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: passportTimeZone) ?? .current
    return calendar.date(from: DateComponents(year: month.year, month: month.month, day: 15)) ?? Date()
}

/// "J", "F", … in the phone's language.
private func monthInitial(_ month: YearMonth) -> String {
    calendarDate(month).formatted(.dateTime.month(.narrow))
}

private func monthName(_ month: YearMonth) -> String {
    calendarDate(month).formatted(.dateTime.month(.wide).year())
}

func countryName(_ code: String) -> String {
    Locale.current.localizedString(forRegionCode: code) ?? code
}

struct ShareImageItem: Identifiable {
    let id = UUID()
    let image: UIImage
    let text: String
}

/// The system share sheet with the card image and a line of text.
struct ImageActivitySheet: UIViewControllerRepresentable {
    let image: UIImage
    let text: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image, text], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
