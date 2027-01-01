import FlyTrackCore
import SwiftUI

// The presenting Flights screen handles navigation after the cover closes.
struct FirstRunTourView: View {
    var finish: (TourExit) -> Void
    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            FlyColor.paper.ignoresSafeArea()
            GeometryReader { bounds in
                ScrollView {
                    pages(height: bounds.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .foregroundStyle(FlyColor.ink)
    }

    private func pages(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                if tourShowsSkip(page: page) {
                    Button { finish(.dismissed) } label: {
                        Text(String(localized: "Skip"))
                            .font(FlyFont.text(.body, weight: .semibold))
                            .hitTarget()
                    }
                    .buttonStyle(.borderless)
                    .tint(FlyColor.primary)
                    .accessibilityLabel(String(localized: "Skip the introduction"))
                }
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 16)

            TabView(selection: $page) {
                ForEach(TourCard.all.indices, id: \.self) { index in
                    TourCardView(card: TourCard.all[index], index: index)
                        .tag(index)
                }
            }
            // The page dots are drawn below; the system ones would be read out too.
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(minHeight: 255)
            .animation(reduceMotion ? nil : .default, value: page)

            PageDots(count: tourPages, current: page)
                .padding(.vertical, 16)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                switch tourPrimaryAction(page: page) {
                case .next:
                    primary(String(localized: "Next")) {
                        if reduceMotion { page += 1 } else { withAnimation { page += 1 } }
                    }
                case .addByNumber:
                    primary(String(localized: "Add a flight by number"), systemImage: "airplane") { finish(.addByNumber) }
                    Button { finish(.findMyFlights) } label: {
                        Label(String(localized: "Find flights in Calendar"), systemImage: "calendar")
                            .font(FlyFont.text(.body, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(FlyColor.primary)
                    Button { finish(.dismissed) } label: {
                        Text(String(localized: "Not now"))
                            .font(FlyFont.text(.body, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .tint(FlyColor.primary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .frame(minHeight: height)
        .multilineTextAlignment(.center)
        .lineLimit(nil)
    }

    private func primary(_ title: String, systemImage: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                } else {
                    Text(title)
                }
            }
            .font(FlyFont.text(.body, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(FlyColor.primary)
        .foregroundStyle(FlyColor.paper)
        .controlSize(.large)
    }
}

/// One card's words and icon.
struct TourCard {
    let systemImage: String
    let title: String
    let body: String

    static var all: [TourCard] {
        [
            TourCard(
                systemImage: "airplane",
                title: String(localized: "Add a flight"),
                body: String(localized: "Type your flight number and date. FlightNudge keeps an eye on it for you.")
            ),
            TourCard(
                systemImage: "bell.badge",
                title: String(localized: "Get alerts — gate, delay, belt"),
                body: String(localized: "We tell you when your gate changes, when your flight is late, and which belt your bags come on.")
            ),
            TourCard(
                systemImage: "airplane.departure",
                title: String(localized: "Track a flight"),
                body: String(localized: "Enter the flight number and departure date from your ticket. You can also look for flights in Calendar.")
            ),
        ]
    }
}

private struct TourCardView: View {
    let card: TourCard
    let index: Int

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: card.systemImage)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(FlyColor.primary)
                    .frame(width: 72, height: 72)
                    .background(FlyColor.highlight, in: .circle)
                Text(card.title)
                    .font(FlyFont.text(.title, weight: .bold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text(card.body)
                    .font(FlyFont.text(.body))
                    .foregroundStyle(FlyColor.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 32)
            .padding(.top, 48)
            .frame(maxWidth: .infinity)
        }
        // One VoiceOver element per card: "Card 1 of 3. Add a flight. Type your flight number…"
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var spoken: String {
        [String(localized: "Card \(index + 1) of \(tourPages)"), card.title, card.body].joined(separator: ". ")
    }
}

private struct PageDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { index in
                Circle()
                    .fill(index == current ? FlyColor.primary : FlyColor.outlineVariant)
                    .frame(width: 8, height: 8)
            }
        }
    }
}
