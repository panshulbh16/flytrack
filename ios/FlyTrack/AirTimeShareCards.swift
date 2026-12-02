import FlyTrackCore
import SwiftUI
import UIKit

// Share images of Air Time (docs/AIR_TIME_SPEC.md 2.9 and 4.5). Every share image uses one fixed dark palette in
// both themes, so a shared image always looks the same. Fixed sizes (not Dynamic Type), drawn at 360 × 450 points and
// rendered at 3× (1080 × 1350 px), like the Year in the air card.

/// The fixed share palette (4.5).
enum SharePalette {
    static let background = Color(rgb: 0x0E1117)
    static let card = Color(rgb: 0x171B23)
    static let sunken = Color(rgb: 0x141821)
    static let land = Color(rgb: 0x2A303C)
    static let hairline = Color(rgb: 0x2A303C)
    static let text = Color(rgb: 0xF2EEE6)
    static let secondary = Color(rgb: 0xA7ADB8)
    static let line = Color(rgb: 0xB4BAC4)
    static let delayed = Color(rgb: 0xD9A65E)

    /// The stub card on the image background.
    static let stub = StubPalette(surface: card, line: hairline, backdrop: background)
}

/// The printed fields of a share image: two columns, fixed type.
private struct ShareFieldGrid: View {
    let fields: [AirTimeField]

    var body: some View {
        let rows = stride(from: 0, to: fields.count, by: 2).map { Array(fields[$0..<min($0 + 2, fields.count)]) }
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 12) {
                    ForEach(row) { field in
                        cell(field).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if row.count == 1 {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                    }
                }
            }
        }
    }

    private func cell(_ field: AirTimeField) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: field.label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(SharePalette.secondary)
                .lineLimit(1)
            Text(verbatim: field.value)
                .font(.system(size: 24, weight: .semibold).monospacedDigit())
                .foregroundStyle(SharePalette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let sub = field.sub {
                Text(verbatim: sub)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(SharePalette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }
}

/// The Air Time card image (2.9): the time in the air over the perforation, the printed fields under it. No name,
/// no member-since line, no code strip.
struct AirTimeShareCard: View {
    let airTime: AirTime

    var body: some View {
        let time = airTimeDisplay(airTime.base.airborneMinutes)
        let flights = airTime.base.flights
        let distance = airTime.base.distanceKm
        ZStack {
            SharePalette.background
            StubCard(palette: SharePalette.stub, raised: false) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: "Airbourne")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(SharePalette.line)
                        Spacer(minLength: 8)
                        Text(verbatim: airTimeScopeLine(airTime))
                            .font(.system(size: 13).monospacedDigit())
                            .foregroundStyle(SharePalette.secondary)
                    }
                    Spacer().frame(height: 14)
                    Text(verbatim: time)
                        .font(.system(size: 72, weight: .bold).monospacedDigit())
                        .foregroundStyle(SharePalette.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Text(String(localized: "in the air"))
                        .font(.system(size: 17))
                        .foregroundStyle(SharePalette.secondary)
                }
            } bottom: {
                VStack(alignment: .leading, spacing: 0) {
                    ShareFieldGrid(fields: airTimeFields(airTime, crewMode: false))
                    Spacer(minLength: 8)
                    Text(String(localized: "Tracked with Airbourne"))
                        .font(.system(size: 11))
                        .foregroundStyle(SharePalette.secondary)
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(24)
        }
        .frame(width: shareCardSize.width, height: shareCardSize.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(airTimeShareText(flights: flights, distanceKm: distance))
    }
}

/// The Air Time card as a 3× image. ImageRenderer must run on the main actor.
@MainActor
func renderAirTimeCard(_ airTime: AirTime) -> UIImage? {
    let renderer = ImageRenderer(content: AirTimeShareCard(airTime: airTime).environment(\.colorScheme, .dark))
    renderer.scale = 3
    renderer.proposedSize = ProposedViewSize(shareCardSize)
    return renderer.uiImage
}
