import FlyTrackCore
import SwiftUI

// The app shell (docs/AIR_TIME_SPEC.md section 1): three tabs and the round Search button at the bottom, one
// navigation stack per tab, and the profile button at the top right of each tab root.

/// The tabs of the bar. `search` is the system's round search button; it holds Add flight.
enum AppTab: Hashable {
    case flights, friends, airTime, search
}

// MARK: - destinations

/// The one `Route` switch, shared by every tab's navigation stack. Every pushed screen hides the tab bar.
struct AppDestinations: ViewModifier {
    @ObservedObject var shell: AppShell
    let flightZoom: Namespace.ID

    func body(content: Content) -> some View {
        content.navigationDestination(for: Route.self) { route in
            destination(route)
                .toolbarVisibility(.hidden, for: .tabBar)
        }
    }

    @ViewBuilder
    private func destination(_ route: Route) -> some View {
        switch route {
        case .firstManual(let token):
            AddFlightScreen(shell: shell, prefill: AddFlightPrefill(), firstManual: token)
        case .savedDetail(let item):
            DetailScreen(shell: shell, flightId: item.flight, firstSave: item)
        case .add(let prefill):
            AddFlightScreen(shell: shell, prefill: prefill)
        case .detail(let id):
            DetailScreen(shell: shell, flightId: id)
        case .detailFromCard(let id, let sourceID):
            DetailScreen(shell: shell, flightId: id)
                .flightZoomDestination(sourceID: sourceID, in: flightZoom)
        case .settings:
            SettingsScreen(shell: shell)
        case .importTicket:
            ImportScreen(shell: shell)
        case .scanBoardingPass:
            ScanScreen(shell: shell)
        case .gmailImport:
            GmailImportScreen(shell: shell)
        case .paywall:
            if shell.billing.isAvailable { PaywallScreen(shell: shell) }
            else { Form { ProSettingsSection(shell: shell) } }
        case .passport:
            // Nothing pushes this any more (Air Time is a tab); an old push still shows the same screen.
            AirTimeScreen(shell: shell, isTabRoot: false)
        case .friends:
            FriendsScreen(shell: shell)
        case .familyPickup(let key):
            FamilyPickupScreen(shell: shell, reminders: shell.pickupReminders, key: key)
        case .acceptInvite(let code):
            AcceptInviteScreen(shell: shell, prefill: code)
        case .forwarding:
            ForwardingScreen(shell: shell)
        case .connections:
            ConnectionsScreen(shell: shell)
        case .airportTrends(let iata):
            AirportTrendsScreen(shell: shell, iata: iata)
        case .calendarImport:
            CalendarImportScreen(shell: shell)
        case .friendCompare(let id, let name):
            FriendCompareScreen(shell: shell, friendId: id, friendName: name)
        case .family(let code):
            FamilyScreen(shell: shell, prefillCode: code)
        case .radar(let target):
            RadarScreen(shell: shell, target: target)
        case .terminalMap(let request):
            TerminalMapScreen(shell: shell, request: request)
        case .redeemGift(let code):
            RedeemGiftScreen(shell: shell, prefill: code)
        case .myGifts:
            MyGiftsScreen(shell: shell)
        case .giftPro:
            if shell.billing.isAvailable { PaywallScreen(shell: shell, initialTab: .gift) }
            else { Form { ProSettingsSection(shell: shell) } }
        case .flightLog:
            FlightLogScreen(shell: shell)
        case .routeMap:
            RouteMapScreen(shell: shell)
        case .delayReport:
            DelayReportScreen(shell: shell)
        case .editProfile:
            EditProfileScreen(shell: shell)
        case .deleteAccount:
            DeleteAccountScreen(shell: shell)
        }
    }
}

extension View {
    /// Adds the shared `Route` destinations to the root of a tab's navigation stack.
    func appDestinations(shell: AppShell, flightZoom: Namespace.ID) -> some View {
        modifier(AppDestinations(shell: shell, flightZoom: flightZoom))
    }
}

// MARK: - profile button

/// The round avatar: the initials of the display name on pearl, or a person glyph when there is no name.
struct ProfileAvatar: View {
    var name: String?
    var size: CGFloat = 32

    var body: some View {
        ZStack {
            Circle().fill(FlyColor.highlight)
            if let letters = initials(name) {
                Text(verbatim: letters)
                    .font(size >= 64 ? FlyFont.text(.title, weight: .semibold) : FlyFont.text(.footnote, weight: .semibold))
                    .foregroundStyle(FlyColor.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, 2)
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.45))
                    .foregroundStyle(FlyColor.muted)
            }
        }
        .frame(width: size, height: size)
    }
}

/// The profile button of a tab root (section 1.3): a menu with Edit profile, Manage friends, Settings and
/// Planes near me. Place it in a `ToolbarItem(placement: .topBarTrailing)`, which gives it the 44 pt target.
struct ProfileMenuButton: View {
    @ObservedObject var shell: AppShell

    var body: some View {
        Menu {
            Button {
                shell.path.append(Route.editProfile)
            } label: {
                Text(verbatim: shell.displayName ?? String(localized: "Add your name"))
                Text(String(localized: "Edit profile"))
            }
            Button(String(localized: "Manage flight sharing"), systemImage: "person.2") { shell.showFriends() }
            Button(String(localized: "Settings"), systemImage: "gearshape") { shell.path.append(Route.settings) }
            Button(String(localized: "Planes near me"), systemImage: "dot.radiowaves.left.and.right") {
                shell.path.append(Route.radar(.nearMe))
            }
        } label: {
            ProfileAvatar(name: shell.displayName)
        }
        .accessibilityLabel(String(localized: "Profile and settings"))
    }
}
