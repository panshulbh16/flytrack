# Air Time: build spec (binding)

Status: **final**, binding for three parallel builders (backend, iOS, Android) on branch `feat/air-time`
(up to date with `main`). The builders do not talk to each other, so this file is the only agreement between
them. Inputs: `docs/AIR_TIME_PLAN.md` (owner-approved plan, sections A to E), `docs/UI_LIVELY_SPEC.md`
(Midnight & Pearl tokens), `docs/UI_FRIENDLY_PASS.md` (system font, plain wording), `docs/PRO_TIERS.md`
(free = last 12 months, Pro = full history), and the owner's screen recording of another app's stats tab (six
contact sheets). Where this file and the plan disagree, this file wins.

Owner decisions that are final (they override anything older in the plan or in other docs):

- **English only.** FlightNudge is a worldwide app and ships in English. No Hindi or Hinglish anywhere: no
  `values-hi`, no `hi` entries in a string catalog, no translation check. Ignore Hindi columns in older docs.
- **Android gets a flat world route map.** Its MapLibre has no globe. **iOS gets the MapKit globe** (after
  the MVP line, section 0.2).
- **Friends' flights live in the Friends tab**, not in the My flights list.
- **Screen names:** Air Time (tab), Flight log, Route map, Delay report, Year in the air (yearly share card).

Rules that bind every builder:

1. **The feature is called Air Time.** No user-facing text says "Passport" (section 9.2 lists every string to
   rename; a guard test keeps the word out). Internal names (`passport_core`, `my_passport`,
   `feature/passport`, `PassportScreen.swift`, `Route.passport`, `strings_passport.xml`, Android key names) stay.
2. **Same functions, original design.** The recording tells us which functions to build. It is not a design
   reference. Do not reproduce its artwork, colours (blue/red/lilac gradient cards, purple map), layout, wording,
   passport-page header, stamp, "pass/pasaporte" line, machine-readable code line, split-flap counter, or airline
   tail illustrations. No passport imagery of any kind. Our look is a flight log with a boarding-pass feel in
   Midnight & Pearl (section 2.1).
3. **The server decides** the numbers, the year list and the 12-month cut. Apps never recount flights on the device.
4. **Tokens only.** Colours, type, radii and motion come from `UI_LIVELY_SPEC.md` sections 2 and 8 and
   `UI_FRIENDLY_PASS.md` section 1. System font only, no italic, no gold or champagne, no confetti, nothing that
   loops for decoration. The only new colours in this spec are the airline monogram colours (section 3.7) and the
   fixed share-image palette (section 4.5).
5. **English only** for every new or changed string (section 9). One key per platform, one English text.
6. **No new third-party dependencies** on either platform.
7. **Nobody commits, pushes, deploys or calls live services.** The main session does that. Migrations 01 to 41
   are live and must not be edited.
8. If a builder finds a contradiction, they take the more conservative reading and list it in their summary.

Sections marked **(after the MVP line)** are built only when every MVP step of section 0.2 is done and green.
Sections marked **(out of scope)** are not built in this pass at all.

---

## 0. Ownership and order of work

### 0.1 Exact file ownership

| Builder | Owns | Must not edit |
|---|---|---|
| Backend | `supabase/migrations/20261202000042_air_time.sql`, `supabase/tests/sql/99z1_air_time.sql` (new) | everything else, including migrations 01 to 41, `scripts/**`, `supabase/functions/**`, `android/**`, `ios/**`, `docs/**` |
| Android | `android/**` | `ios/**`, `supabase/**`, `scripts/**`, `docs/**`, `.github/**`, `web/**` |
| iOS | `ios/**` | `android/**`, `supabase/**`, `scripts/**`, `docs/**`, `.github/**`, `web/**` |

Nobody edits `docs/**`, `.github/**` or `web/**` (the website already says Air Time). Store text is not part of
this pass.

**Backend files.** The work list is section 13.

- `supabase/migrations/20261202000042_air_time.sql` exists as a draft. It is not live yet, so it is edited in
  place. It is already registered in `scripts/test-sql.sh` after `…041_english_only.sql`; that script needs no
  change.
- **new** `supabase/tests/sql/99z1_air_time.sql` (`99y1` is taken by `99y1_english_only.sql`; the test runner
  picks up `supabase/tests/sql/[1-9]*.sql` in name order, so no registration is needed).
- No Edge Function changes.

**Android files** (package root `android/app/src/main/kotlin/app/flytrack/`; new unless marked):

- `feature/airtime/AirTime.kt` (pure models, parsers, formatters), `AirTimeRepository.kt`, `AirTimeModule.kt`
  (Hilt bindings), `AirTimeViewModel.kt`, `AirTimeRoute.kt` (the tab), `AirTimeCards.kt`, `FlightLog.kt` (pure),
  `FlightLogViewModel.kt`, `FlightLogRoute.kt`, `AirlineMonogram.kt` (pure + composable), `RouteMapRoute.kt`,
  `RouteMapStyle.kt`, `DelayReportRoute.kt`, `AirTimeShareCards.kt`. After the MVP line only: `WorldProjection.kt`
  (pure, for the route map share image).
- `feature/profile/Initials.kt` (pure), `EditProfileRoute.kt`, `EditProfileViewModel.kt`, `ProfileMenu.kt`.
- `feature/friends/FriendsTabRoute.kt`; `ui/nav/BottomBar.kt`.
- edited: `ui/nav/FlyTrackNavHost.kt`, `ui/nav/Routes.kt`, `ui/nav/AppNavigator.kt`,
  `feature/flights/FlightsRoute.kt` (top bar, FAB removed, friends' flights section removed),
  `feature/passport/*` (its composables are reused by the Route map screen; the package stays),
  `feature/settings/SettingsRoute.kt` and `AlertPrefsSection.kt` (remove `PassportSettingsEntry`),
  `feature/calendarimport/*` only where "See my Air Time" navigates, `data/repo/OtherRepositories.kt`
  (`ProfileRepository.updateDisplayName`), `data/remote/*` (the profile name update; `my_past_flights`).
- resources: **new** `res/values/strings_airtime.xml` for every new string; edited `res/values/strings_*.xml`
  for the renames of 9.2; **new** `res/drawable/ic_airtime.xml` (and, after the MVP line,
  `ic_density_comfortable.xml`, `ic_density_compact.xml`). There is no `values-hi` folder and none is created.
- tests under `android/app/src/test/kotlin/app/flytrack/`: `feature/airtime/AirTimeTest.kt`, `FlightLogTest.kt`,
  `AirlineMonogramTest.kt`, `AirTimeViewModelTest.kt`, `FlightLogViewModelTest.kt`, `RouteMapStyleTest.kt`,
  `AirTimeWordingTest.kt`; `feature/profile/InitialsTest.kt`, `EditProfileViewModelTest.kt`; fixtures in
  `android/app/src/test/resources/airtime/air_time.json` and `past_flights.json`; existing tests that the
  changes touch are updated, not deleted.

**iOS files** (new unless marked). New Swift files under `ios/FlyTrack/` are picked up by `project.yml`
automatically (the target's sources are the whole `FlyTrack` folder), and new files under
`ios/FlyTrackCore/Sources/FlyTrackCore/` by the Swift package. **`project.yml` is not edited.**

- `FlyTrackCore/Sources/FlyTrackCore/AirTime.swift` (pure models, parsers, formatters, the `AirTimeModel` state
  holder), `FlightLog.swift` (pure + `FlightLogModel`), `AirlineMonogram.swift`, `Initials.swift`; after the MVP
  line only: `WorldProjection.swift`.
- tests: `FlyTrackCore/Tests/FlyTrackCoreTests/AirTimeTests.swift`, plus
  `FlyTrackCore/Tests/FlyTrackCoreTests/Fixtures/air_time.json` and `past_flights.json` (the `Fixtures` folder is
  already copied into the test bundle; load them with `Bundle.module` as `P2Tests.swift` does).
- `FlyTrack/AppTabs.swift` (tab shell, shared destination modifier, profile button and menu),
  `AirTimeScreen.swift`, `AirTimeCards.swift`, `FlightLogScreen.swift`, `RouteMapScreen.swift`,
  `DelayReportScreen.swift`, `AirTimeShareCards.swift`, `EditProfileScreen.swift`, `AirTimeServices.swift`
  (live sources for `my_past_flights` and the profile name update). After the MVP line only: `GlobeScreen.swift`
  and `FlyTrack/Resources/land-110m.json` (a byte-for-byte copy of
  `android/app/src/main/assets/map/land-110m.geojson`, Natural Earth, public domain, saved with the `.json`
  extension so it is bundled like `airports.json`).
- edited: `FlyTrackApp.swift` (`RootView`, `AppShell`, `Route`), `Screens.swift` (`FlightsScreen` toolbar and
  floating button), `PassportScreen.swift` (its section views are reused by the Route map screen),
  `FriendsScreen.swift`, `SettingsPages.swift`, `P2Services.swift`, `P3Screens.swift`, `P4Screens.swift` and
  `CalendarImportScreens.swift` ("Back to my flights", "See my Air Time"), `PaywallScreen.swift`, `Backend.swift`,
  `FlyTrack/Localizable.xcstrings`.

iOS code cannot be compiled locally (no Swift toolchain here) and **will** be compiled by CI on every pull
request: `swift test` in `ios/FlyTrackCore`, then `xcodegen` and `xcodebuild` of scheme `FlyTrack` for the
simulator (Xcode 27, Swift 6, strict concurrency). So the iOS builder writes conservative Swift: copy the
actor-isolation annotations, `Sendable` conformances and store patterns of the nearest existing type
(`PassportModel`, `PassportSource`, `LivePassport`, `PassportScreen`) instead of inventing new ones; use only
APIs that the existing code already uses or that this spec names; re-read every new file once for missing
imports, non-exhaustive `switch`es (a new `Route` case must be handled in the one shared destination switch)
and non-`Sendable` captures.

### 0.2 Order of work (each step compiles and passes its tests before the next)

Backend: section 13, top to bottom.

Apps (both platforms, same order):

| Step | What | Sections |
|---|---|---|
| 1 | Rename "Passport" → "Air Time" in every user-facing string, plus the guard test | 9.2, 9.3 |
| 2 | Pure logic and its tests, with the fixtures of 8.6 | 8.7, 3.7, 7.2, 11.2 |
| 3 | App shell: three bottom tabs, the round Search button, the profile button and menu, Edit profile, the Friends tab; every old entry re-homed | 1, 7 |
| 4 | Air Time tab: year chips, summary card, delay card, most-flown plane card, Pro prompt, flight log preview | 2 |
| 5 | Flight log with search and sort (comfortable rows only) | 3 |
| 6 | Delay report | 5 |
| 7 | Route map (flat map on both platforms) with the flags row and the moved stats sections | 4.1 to 4.4 |
| 8 | Share image for the summary card, and the share button on the Air Time tab | 2.9 |
| **— MVP line —** | **Steps 1 to 8 are must-haves. A pull request is acceptable when they are done and CI is green.** | |
| 9 | iOS only: the globe | 6 |
| 10 | Share images for the route map and the delay report, and their share buttons | 4.5, 5.4 |
| 11 | Compact / comfortable row toggle in the Flight log | 3.4 |
| 12 | Extras: share buttons on My flights and Friends (1.4), per-friend filter chips (1.5), removing a calendar leg from the Flight log (3.5), the Delay report's opening count-up (5.2) | |

Out of scope for this pass: the promotion banner (1.9), miles, the website, store text.

A control that belongs to a later step is **not drawn at all** until that step is built (no disabled or
dead buttons). If time runs short, stop at the end of a finished step.

### 0.3 Do not change

- Existing wire formats: every field `passport_core` returns today keeps its name, type and meaning
  (`delay.total_min`, `delay.on_time_pct` and `delay.worst` stay **departure**-based). New fields are additions.
- `friend_passport`'s response. It picks fields one by one, so none of the new fields reach a friend.
- The tracking limit, the trial, polling, push, Live Activities, widgets, the watch apps, Gmail and calendar
  import logic, the first-run tour logic, crew mode rules (crew mode keeps hiding Pro offers).
- Flight detail, add-flight, radar, terminal map, family and gift screens (only how they are reached changes).
- `profiles.alert_language` and anything else migration 41 (English only) settled.

---

## 1. App shell

Today: one navigation stack, "My flights" as the root, Friends / Passport / Settings / Planes near me as top-bar
icons and a floating "Add flight" button. New: three tabs and a round Search button at the bottom, and a share
button plus a profile button at the top right of each tab.

### 1.1 Tabs

| Order | Tab id | Title (string) | iOS symbol | Android icon | Root screen |
|---|---|---|---|---|---|
| 1 | `flights` | My flights | `airplane.departure` | `ic_takeoff` | the existing flights list |
| 2 | `friends` | Friends | `person.2` | `ic_social_family` | new Friends tab (1.5) |
| 3 | `airTime` | Air Time | `globe` | new `ic_airtime` (24 dp globe outline, one path, `fillColor` from the theme) | Air Time tab (section 2) |
| (button) | `search` | Search (a11y: "Search or add a flight") | system search role | `ic_search` | opens Add flight |

- The app opens on `flights`. The selected tab is not persisted across launches.
- Re-selecting the current tab pops its stack to the root; at the root it scrolls to the top.
- The bar is shown on the three tab roots only. Every pushed screen (detail, settings, add flight, flight log,
  route map, delay report, and so on) hides it.
- The Search button opens the existing Add flight screen with an empty prefill, pushed on the current tab's
  stack. It replaces the floating "Add flight" capsule (iOS) and the extended FAB (Android), which are removed.
  The iOS empty-state toolbar "+" is removed as well. The empty state keeps its own buttons.
- Crew mode, guest accounts and "backend not configured" builds show the same shell.

### 1.2 iOS specifics (iOS 26 only, as today)

- New `enum AppTab: Hashable { case flights, friends, airTime, search }`.
- `RootView` becomes a `TabView(selection:)` built with the `Tab` API: three
  `Tab(title, systemImage:, value:)` entries and one `Tab(value: AppTab.search, role: .search) { Color.clear }`.
  The system draws the floating glass bar and the separate round search button. Do not draw a custom bar.
- Each of the three tabs holds its own `NavigationStack(path:)`. Move today's
  `navigationDestination(for: Route.self)` switch out of `RootView` into one shared `ViewModifier` in
  `AppTabs.swift`, applied to each tab's root, so the three stacks use the same code. The modifier also applies
  `.toolbarVisibility(.hidden, for: .tabBar)` to every destination it builds. `.environment(\.flightZoomNamespace,
  flightZoom)`, `.tint`, `.preferredColorScheme` and `.task { await shell.bootstrap() }` stay on the `TabView`.
- `AppShell` today has `@Published var path = NavigationPath()` (a `NavigationPath`, because `SettingsPage`
  values are pushed too; it stays a `NavigationPath`). Replace it with:
  - `@Published var tab: AppTab = .flights` (it only ever holds one of the first three cases);
  - `@Published var flightsPath = NavigationPath()`, `friendsPath`, `airTimePath`;
  - `var path: NavigationPath` as a **computed** property that reads and writes the path of the current `tab`.
    Every existing `shell.path.append(…)`, `shell.path.removeLast()` and `shell.path.isEmpty` keeps compiling and
    acts on the tab the user is looking at.
- Each stack binds to its own stored path (`$shell.flightsPath`, and so on), not to `$shell.path`.
- The search tab is never selected. The `TabView` selection is a custom `Binding<AppTab>`: `get` returns
  `shell.tab`; `set` with `.search` leaves `tab` unchanged and appends `Route.add(AddFlightPrefill())` to the
  current path; `set` with the current tab replaces that tab's path with an empty `NavigationPath()` (pop to
  root); any other value sets `shell.tab`. If the system still shows an empty search tab on a device, the
  fallback is: make the search tab's content the Add flight screen in its own stack and return to `.flights`
  after tracking. Build the fallback only if the first form fails on a device; it cannot be told from CI.
- New helpers on `AppShell`: `showFlights()` (`tab = .flights`, clear `flightsPath`) and `openAirTime()`
  (`tab = .airTime`, clear `airTimePath`).
  - The four `shell.path = NavigationPath()` call sites ("Back to my flights" in `P4Screens.swift`, "done" in
    `CalendarImportScreens.swift`) become `shell.showFlights()`.
  - Entry points that start outside the UI set `shell.tab = .flights` before they touch the path:
    `open(_ url:)`, the share-inbox branch of `bootstrap()`, `openGmailSuggestion`. `openFlight(_:zoomFrom:)`
    itself does **not** switch tabs: a friend's flight opened from the Friends tab, or a row of the Flight log,
    pushes on the tab it was opened from.
- `Route.passport` stays and its destination becomes `AirTimeScreen`, so an old push still shows something
  sensible; nothing pushes it any more. `CalendarImportScreens.swift`
  "See my Air Time" calls `shell.openAirTime()`. New `Route` cases: `flightLog`, `routeMap`, `delayReport`,
  `editProfile`.
- Top bar on each tab root: large system title, then `ToolbarItem(placement: .topBarTrailing)` items in this
  order: share button (1.4, where built), profile button (1.3). Toolbar items already have a 44 pt target.

### 1.3 Profile button and menu (both platforms)

- A 32 pt / 32 dp circle (inside a 44 pt / 48 dp target) at the top right of each tab root. Fill `highlight`,
  text `ink`, `footnote` semibold, showing the initials from section 7.2. With no name it shows the person glyph
  (`person.fill` / `ic_person`) in `muted`.
- Accessibility label: "Profile and settings". It is a button that opens a menu.
- iOS: a SwiftUI `Menu`. Android: a `DropdownMenu` anchored to the avatar.
- Menu content, in order:

| # | Row | Action |
|---|---|---|
| 1 | Header: the display name (or "Add your name"), with "Edit profile" as the second line | opens Edit profile (section 7) |
| 2 | Manage friends | iOS: selects the Friends tab and pops it to its root (that screen holds invites, codes, the friends list, Compare Air Time, remove). Android: opens the existing `Friends` route (the same content) |
| 3 | Settings | opens the existing Settings screen |
| 4 | Planes near me | opens radar "near me", exactly as the old entry did (iOS: always shown; Android: shown for Pro users only, as today; free Android users keep the entry in Settings) |

### 1.4 Share button per tab

A share icon button (`square.and.arrow.up` / `ic_share`) left of the profile button. The Air Time row is built in
step 8. The My flights and Friends rows are **after the MVP line (step 12)**; until then those two tabs have no
share button.

| Tab | What it shares | When hidden |
|---|---|---|
| My flights | the hero flight (the one picked by the existing hero rule), through the same share action as the flight detail screen's Share | no hero flight |
| Friends | the friend invite, through the existing "Share invite…" action | never |
| Air Time | the Air Time card image for the selected chip (section 2.9) | Air Time is empty or still loading |

Accessibility labels: "Share my next flight", "Invite a friend", "Share my Air Time".

### 1.5 Friends tab

The tab shows friends' flights. No backend change: it uses the existing `friends_flights()` source and the
existing friends list.

- **iOS:** the tab root is the **existing `FriendsScreen`** (it already lists friends' flights above the
  invite and the friends list). Only its place changes: it is the root of the Friends stack instead of a pushed
  screen, with the large title "Friends" and the profile button. Profile menu row "Manage friends" selects the
  Friends tab and pops it to its root. `Route.friends` stays and still pushes the same screen (deep links).
- **Android:** new `FriendsTabRoute`: large title "Friends", then the friends' flight rows (the existing
  `friendsFlightsItems` rows and `FriendsFlightsViewModel`), earliest departure first, then a text button
  "Add friend" with a plus glyph that opens the existing `Friends` route (invite, codes, list). Profile menu
  row "Manage friends" opens that same `Friends` route. The "Friends' flights" section is **removed from the
  My flights list** (`FlightsRoute.kt`): My flights shows its empty state when the user has no flights of their
  own, even if friends have flights. Update the affected tests.
- States (both): loading = the list skeleton; error = the standard error block with "Try again"; no friends'
  flights = empty state, headline "See where your friends are flying", body "Add a friend on FlightNudge to see
  their flights here.", primary button "Add friend" (opens the invite flow / the `Friends` route), secondary
  text button "Enter a friend's code" (existing action). On iOS the existing `FriendsScreen` content below the
  flights section stays as it is; the new empty-state headline and body replace its current "no flights" text
  only.
- **(after the MVP line, step 12)** a chip row under the title: "Everyone" (selected by default) and one chip
  per friend who has a flight in the list; it filters the rows. With a friend selected and no rows: "No flights
  from {name} right now".

### 1.6 Where every existing entry goes (nothing is lost)

| Today | iOS today | Android today | New home |
|---|---|---|---|
| Friends | leading toolbar icon | Settings row | Friends tab; profile menu → Manage friends; the Android Settings row stays |
| Passport | leading toolbar icon; Settings → Friends & privacy row | Settings entry (`PassportSettingsEntry`) | Air Time tab. Both Settings rows are removed |
| Add flight | floating capsule; toolbar "+" when empty | extended FAB | round Search button; the empty state's own buttons stay |
| Settings | "…" menu | top-bar icon | profile menu → Settings |
| Planes near me | "…" menu | top-bar icon (Pro only) | profile menu → Planes near me (same visibility rule) |
| Import a ticket | inside Add flight and the empty state | top-bar icon (with the Gmail chooser) | Android keeps the `ic_ticket` top-bar action on My flights, left of share. iOS unchanged |
| Friends' flights section | at the top of the Friends screen | in the flights list | Friends tab (1.5) |
| Year in review card and "Share my year" | Passport screen | Passport screen | Route map screen, "Year in the air" section (4.4) |
| Month bars, highlights, airports, airlines, planes, countries, CO₂, gate-to-gate hours (crew) | Passport screen | Passport screen | Route map screen, below the stats block (4.4) |
| "Added from your calendar" list with remove | Passport screen | Passport screen | Flight log (calendar rows, 3.3) and Route map screen (4.4) |
| Compare with a friend | Friends screen | Friends screen | unchanged (Manage friends) |
| First-run tour | over the flights screen | over the flights screen | unchanged; it covers the tab bar |
| Calendar / Gmail banners | flights screen | flights screen | unchanged, on the My flights tab |

Android top bar on My flights after the change, left to right: Import a ticket, Share, Profile.

### 1.7 Android specifics

- `FlyTrackNavHost` wraps the `NavHost` in a `Scaffold` whose `bottomBar` is the new `FlightNudgeBottomBar`. It is
  shown only when the current destination is one of `Flights`, `FriendsTab` (new route), `AirTime` (new route;
  the `Passport` route object is kept and redirects to it).
- `FlightNudgeBottomBar` (Material 3 parts and our tokens, no new dependency): a `Row` with 16 dp side padding and
  12 dp above the navigation-bar inset. Left: a capsule `Surface` (height 64 dp, `surfaceContainerLow`, 1 dp
  `outlineVariant` border, 8 dp shadow in light only) holding three equal-width items. Each item is an icon over
  a `labelMedium` label; the selected item has a `secondaryContainer` capsule behind it and `onSurface` content,
  the others use `onSurfaceVariant`. Right, 12 dp away: a 64 dp circle, `primary` fill, `onPrimary` `ic_search`.
- Semantics: the three items are `Role.Tab` with `selected`; the Search button is `Role.Button` with the content
  description "Search or add a flight". Targets are at least 48 dp.
- Tab switch to Friends or Air Time: `navigate(route) { popUpTo<Flights> { saveState = true }; launchSingleTop = true; restoreState = true }`.
  Tab switch to My flights (the start destination): `popBackStack<Flights>(inclusive = false, saveState = true)`,
  never a restoring navigate (that can bring the tab just left straight back; `ShellNavigationTest` covers it).
  System back on Friends or Air Time goes to My flights; back on My flights leaves the app.
- `AppNavigator.openPassport()` becomes "switch to the Air Time tab". Add `openFriendsTab()`, `openEditProfile()`,
  `openFlightLog()`, `openRouteMap()`, `openDelayReport()` (each with a default `= Unit` body in the interface, as
  the existing optional methods have). New routes in `Routes.kt`: `FriendsTab`, `AirTime`, `FlightLog`,
  `RouteMap`, `DelayReport`, `EditProfile` (all `data object`s).
- The bar animates in and out with `FlyMotion.standard()` (slide + fade); with reduced motion it appears instantly.
- Content on tab roots adds bottom padding equal to the bar height so the last row is not covered.

### 1.8 Empty My flights

The existing empty state stays (illustration, buttons, calendar and Gmail cards). Only its text changes so that
it points at the Search button: headline "Where to next?", body "Tap Search and add your flight number. FlightNudge will watch the gate, delays
and baggage belt for you." (strings in 9.1)

### 1.9 Promotion banner (out of scope)

Not built in this pass: no banner in the apps, no `promo_banner()` on the server, no strings. The draft
migration's banner code is removed (section 13). A later pass can add it on its own.

---

## 2. Air Time tab

### 2.1 Visual concept: the flight log

Air Time reads like a page from a flight log, laid out as boarding-pass stubs. The ingredients, used on every
Air Time surface:

- **Stub card.** A `heroCard` (radius 20, `paperRaised`, hero shadow in light, hairline in dark) cut into two
  parts by a **perforation**: a 1 pt dashed line in `outlineVariant` (dash 4, gap 4) that runs edge to edge, with
  a half-circle notch of radius 8 cut out of the card at each end (the notch shows the screen background).
- **Fields.** Small label over a value, like the fields printed on a boarding pass. Label: `caption` token
  (sentence case, slate, no tracking). Value: tabular numerals, `ink`.
- **One big number per card**, in `numeralHero` (64) or `numeralL` (30).
- **Pearl line work**: route arcs, rules and bars are drawn in `accentLine`. Status hues appear only where they
  carry meaning (the `delayed` hue on delay figures).
- No gradients, no photos, no aircraft drawings, no flags as decoration (flags appear only in the countries row).

### 2.2 Screen layout (top to bottom)

1. Large title "Air Time"; share (step 8) and profile buttons (1.3, 1.4).
2. Year chips (2.3). They stay pinned under the title while the content scrolls.
3. (No promotion banner: it is out of scope, 1.9.)
4. The map, as a rounded card (radius 20, 1 pt `outlineVariant` stroke), 340 tall (260 on short screens; on
   Android windows under 600 dp tall, such as landscape, 0.4 × the height, at least 140). iOS:
   the globe (section 6) with the Flat map/Globe toggle and an expand button ("Open globe", opens the full-screen
   globe) at the top right, clear of the Apple Maps legal label; VoiceOver hint "Drag to look around. Your
   numbers are below the map." Android (O3): the flat offline Route map (section 4.1), no globe. A drag that
   starts on the map moves the map, not the page. Exception: on Android windows under 600 dp tall the map can
   cover all that is visible, so there an up or down drag scrolls the page (the Route map screen too).
5. One line of numbers, "53 flights · 196,901 km · 11d 15h" (not when empty). It wraps at large text sizes.
6. Pro prompt (2.7), only when the answer is limited: one line, "See your full Air Time" with a chevron, that
   opens the plans (hidden in crew mode).
7. Empty state (2.10) when there is nothing flown; otherwise a collapsible header **"Your stats"** (chevron like
   Past flights on My flights; closed by default; the choice is kept: iOS `@SceneStorage`, Android
   `rememberSaveable`). Open, it holds, in order: the summary card (2.4), the delay card (2.5), the most-flown
   plane card (2.6) and the "Flight log" preview (2.8). The loading skeleton sits inside it too.

Gutter 16 (20 on widths of 400 pt and up), 16 between cards. Pull to refresh reloads the selected chip.

### 2.3 Year chips

- Source: `years` and `locked_years` from the server (section 8.2). Order: the overview chip first, then each
  year, newest first.
- Overview chip label: "All time" when the account is Pro, "Last 12 months" when it is not (existing strings).
  It requests `my_passport(null)`. A year chip shows the year in ASCII digits and requests `my_passport(year)`.
- A year in `locked_years` shows a 12 pt lock glyph (`lock.fill` / `ic_lock`) before the year, in `faint`. It can
  still be selected: the server returns what falls inside the last 12 months with `pro_limited = true`, and the
  Pro prompt (2.7) explains the rest. Accessibility label: "2024, older flights need Pro".
- Chip style: height 36 inside a 44 pt / 48 dp target, radius 8, horizontal padding 14, `headline` type.
  Selected: `primary` fill, on-primary text. Unselected: no fill, `muted` text. The row scrolls horizontally and
  never wraps. iOS: a horizontal `ScrollView` of buttons with `.accessibilityAddTraits(.isSelected)`; Android: a
  `LazyRow` of `Role.Tab` items.
- Selection is shared by the tab, the Flight log, the Route map, the Delay report and the globe (one store /
  view model scoped to the Air Time tab's navigation graph). Opening one of those screens starts on the chip
  selected in the tab; changing it there changes it everywhere.
- Each chip's answer is cached in memory for the session. Selecting a cached chip shows it at once and refreshes
  in the background; a chip with no cache shows the card skeletons (2.10) under the map, which stays mounted.
- Haptic on chip change: `.selection` / `SegmentTick` (through `FlyHaptics`).
- If the selected year is no longer in `years` after a refresh, fall back to the overview chip.

### 2.4 Summary card (stub card)

Top part (padding 20):

- Row: caption "Time in the air" on the left; on the right a share icon button (44 pt / 48 dp, `muted`) that
  shares the Air Time card image (2.9; step 8, not drawn before).
- The big number: time in the air, `numeralHero`, formatted by `airTimeText` (section 8.7): "11d 15h", "21h 24m",
  "45m". `minimumScaleFactor(0.6)` / auto-size down to 40 sp.
- Under it, `footnote` in `muted`: the scope line: "All time", "Last 12 months" or the year.

Perforation.

Bottom part (padding 20): a field grid, two columns, 16 between rows.

| Field | Value (`numeralL`, 30) | Sub-line (`footnote`, `muted`) |
|---|---|---|
| Flights | `flights` | "11 long-haul" (hidden when `long_haul` is 0) |
| Distance | "196,901 km" (grouped with the device locale) | "4.9× around the world" (hidden when `earth_laps` < 0.1) |
| Airports | count of `airports` | |
| Airlines | count of `airlines` | |
| Countries | count of `countries` | |
| Gate-to-gate hours (crew mode only) | hours from `block_minutes` (existing rule and string) | |

Then a full-width row button (height 48, `paperSunken` fill, radius 14, `headline` text, trailing chevron):
"Route map and all stats". It opens the Route map screen (section 4).

At accessibility text sizes (iOS `dynamicTypeSize.isAccessibilitySize`, Android font scale ≥ 1.3) the grid
becomes one column.

VoiceOver / TalkBack: the top part is one element ("Time in the air, 11 days 15 hours, all time"; the spoken
duration comes from the platform's duration formatter, wide style). Each field is one element ("Flights, 53, 11
long-haul"). The share button and the row button are separate elements.

### 2.5 Delay card

A `flyCard` (radius 14) with a 3 pt leading rule in the `delayed` base hue.

- Row: caption "Time lost to delays" (existing string); share icon button on the right (shares the Delay report
  image, section 5.4; **step 10**, not drawn before).
- Big number: `lostTimeText(delayed.total_min)` (section 8.7) in `numeralHero` 64, e.g. "12 h" or "52 min". The
  unit is drawn in `title2`, `muted`, on the same baseline.
- `callout`, `muted`: "Late flights arrived 25 min late on average" (from `avg_delay_min`).
- Row button: "Delay report" (string `delayreport_title`; opens section 5).

Variants:

- `delayed.known == 0`: no number, no button. Body text: "No arrival times yet. Delays show up after flights you
  track have landed." The leading rule is `outlineVariant`.
- `delayed.known > 0` and `delayed.count == 0`: the number is replaced by the status word "Every flight arrived
  on time" in the `onTime` text colour, leading rule in the `onTime` hue, and the row button stays.

### 2.6 Most-flown plane card

A `flyCard`. Caption "Most-flown plane"; the model in `title1` (e.g. "A321neo"); `footnote`, `muted`: "16
flights". A trailing `airplane` / `ic_plane` glyph, 28 pt, in `faint`, is the only decoration. The card is hidden
when `aircraft_top` is null. It has no share button and no tap action.

### 2.7 Pro prompt

Shown above the summary card when the selected chip's answer has `pro_limited = true`, the account is not Pro
and crew mode is off. Use the existing upsell surface (Android `ProUpsell`, iOS the existing notice row):

- Title: "See your full Air Time".
- Body: "The free plan covers your last 12 months. FlightNudge Pro adds every older flight to your map and numbers."
- Action: "See plans" (existing) → the paywall.

It is not dismissible. It replaces the old `passport_pro_*` card (the old title and body strings are deleted).

### 2.8 Flight log preview

Section header row: `title3` "Flight log" on the left, text button "See all" on the right. Below it the first
five rows of `my_past_flights` for the selected chip (`date_desc`, limit 5) in comfortable density, inside one
row group (radius 14, hairline separated). "See all" and the header open the Flight log screen (section 3).
When there are no rows the section is hidden.

### 2.9 Air Time card image (share)

Rendered like the existing Year in Review card: iOS `ImageRenderer` at 360 × 450 pt, scale 3; Android the same
off-screen bitmap path at 1080 × 1350 px, shared through the existing `FileProvider` (`cache/shared_cards`). Fixed
palette from section 4.5, in both themes. Layout: a stub card filling the image with 24 pt margins. Top part:
"FlightNudge" word mark text (`headline`, pearl) and the scope line; the time in the air in a 72 pt bold numeral;
"in the air" under it. Perforation. Bottom part: the same field grid as 2.4 (flights + long-haul, distance +
around-the-world line, airports, airlines, countries). Footer: "Tracked with FlightNudge" (existing string).
Share text: "My Air Time on FlightNudge: 53 flights, 196,901 km." No name, no member-since line, no code strip.

### 2.10 States

| State | What shows |
|---|---|
| First load | chips row as five grey capsules, then three card skeletons (existing shimmer rules: 30 fps, stops after 8 s) |
| Chip change without cache | the cards keep their frame and show skeleton content; chips stay interactive |
| Loaded | as above. Numbers roll on change (2.11) |
| Empty (`flights == 0`, overview chip) | chips row with only the overview chip; empty state with the existing texts ("No flights yet" / "Flights you track show up here once they take off.") and a primary button "Add flight" that opens Add flight |
| Empty year | the existing year message ("Nothing flown in 2024 yet. …"); when `pro_limited`, the Pro prompt is shown above it |
| Error with cache | the cached numbers stay; a snackbar / inline notice "Couldn't load your Air Time" with "Try again" |
| Error without cache | the standard error block: title "Couldn't load your Air Time", button "Try again" |
| Offline | same as error; the cache of the last session is not persisted to disk |
| Signed out / backend not configured | the existing `BackendNotConfigured` / sign-in states used by the old screen |

### 2.11 Rolling numbers and motion

- When the selected chip changes, every number on the three cards rolls from the old value to the new one: iOS
  the existing `.rollingDigits(value:)` (numeric content transition); Android the existing `RollingText`.
  Duration `FlyMotion.standard` (0.25 s). Labels and sub-lines cross-fade.
- First appearance uses the existing `riseIn` on iOS and a fade on Android. No count-up from zero.
- Reduce Motion (iOS) / animator duration scale 0 (Android, `rememberReducedMotion()`): values swap instantly,
  no roll, no rise.

---

## 3. Flight log (past flights)

A pushed screen, title "Flight log". Data: `my_past_flights` (section 8.3). The server sorts, searches, groups
and counts; the app only draws.

### 3.1 Layout

1. Inline title "Flight log". Trailing: the density toggle (3.4; step 11, not drawn before).
2. Year chips (2.3, shared selection).
3. Search field (3.2).
4. Sort chips (3.3), one horizontally scrolling row.
5. The list: sticky group headers and rows (3.5). Pull to refresh.
6. Footer: "load more" spinner while paging; the Pro row when the answer is limited (3.6).

### 3.2 Search

- Placeholder "Search flights, cities, airlines". A leading search glyph and a clear button when not empty.
  iOS: `.searchable` in the navigation bar drawer (always shown); Android: a `TextField` styled like the add-flight
  search field.
- The query is trimmed and cut to 40 characters, sent as `p_q` 300 ms after the last keystroke, and resets
  paging. An empty query sends `null`.
- The server matches, case-insensitively, a substring of: flight number with or without the space ("6E1248",
  "6E 1248"), the two IATA codes, the two city names, the two airport names, the airline name, the plane model
  and the plane registration.

### 3.3 Sort and group

| Chip | `p_sort` | Row order | Group key → header text |
|---|---|---|---|
| Date (default, newest first) | `date_desc` | date descending | year → "2026" |
| Date (tapped again: oldest first) | `date_asc` | date ascending | year → "2026" |
| From | `from` | departure code A→Z, then date descending | departure code → "BLR · Bengaluru" |
| To | `to` | arrival code A→Z, then date descending | arrival code → "SIN · Singapore" |
| Airline | `airline` | airline name A→Z (code when no name), then date descending | carrier code → airline name, or the code |
| Plane | `plane` | model A→Z, then date descending | model → "A321neo" |
| Plane registration | `reg` | registration A→Z, then date descending | registration → "VT-IUA" |

- Exactly one chip is selected. The Date chip shows a direction arrow (`arrow.down` / `arrow.up`); tapping the
  selected Date chip flips it. Accessibility: "Date, newest first" / "Date, oldest first"; the other chips read
  their label and "selected".
- Rows whose key is not known (no airline, model or registration) form the last group, header "Not known".
- Header: `caption` style, left the header text, right the count as "8 flights" (plural string). The count is
  the server's `groups[].count` for the whole filtered set, not the number of rows loaded so far.
- Changing sort keeps the query and the year and resets paging. The chosen sort is kept for the session only.

### 3.4 Density (after the MVP line, step 11)

Until this step is built, every row uses the comfortable layout and there is no toggle.

- A toggle button in the top bar with two states: comfortable (default) and compact. Icon: `rectangle.grid.1x2`
  / `list.bullet` on iOS; `ic_expand_more` rotated is not acceptable, so Android adds two small vector drawables
  `ic_density_comfortable` and `ic_density_compact`.
- Accessibility labels name the action: "Show compact rows" / "Show larger rows".
- Persisted on the device (iOS `@AppStorage("flightLogDensity")`, Android the existing settings DataStore key
  `flight_log_density`), values `comfortable` | `compact`.
- At accessibility text sizes the compact layout is not offered (the toggle is hidden and comfortable is used).

### 3.5 Row

Comfortable (min height 64):

- Leading: airline monogram tile, 40 × 40 (3.7).
- Line 1, `footnote`, `muted`: "6E 1248 · SIN → BLR". Trailing on the same line: the date, "29 Nov 2026"
  (locale medium date, ASCII digits).
- Line 2, `headline`, `ink`: "Singapore to Bengaluru" (cities; falls back to the IATA codes when a city is not
  known).
- Under the Plane sort, line 1 ends with " · A321neo"; under Plane registration, with " · VT-IUA".
- A calendar leg (`src = "calendar"`) shows a 14 pt `calendar` / `ic_calendar` glyph in `faint` before the date.
  A leg without a number shows only the route on line 1.

Compact (min height 44 pt / 48 dp), one line: tile 28 × 28, then "6E 1248" (`callout`, semibold), "SIN → BLR"
(`callout`, `muted`), and the date right-aligned as "29 Nov" (with the year only when the group is not a year).

Behaviour:

- Tap: a tracked leg (`flight_id` set) opens the flight detail. A calendar leg does nothing on tap.
- **(After the MVP line, step 12.)** Calendar leg: swipe (iOS trailing swipe action; Android long-press menu) "Remove from Air Time", with the
  existing confirm dialog and the existing `delete_logbook_leg` flow. After a removal, reload the list and
  invalidate the Air Time chip cache.
- Rows use press feedback (`PressableCardStyle` / `pressScale`) only when tappable.
- Accessibility: one element per row: "IndiGo 6E 1248, Singapore to Bengaluru, 29 November 2026", plus "added
  from your calendar" for calendar legs. Terminal and code jargon is not read out.

### 3.6 Paging, limits and states

- Page size 50. Load the next page when the last 10 rows come into view (`has_more`). Stop at offset 5000.
- Free plan: when `pro_limited` is true and `hidden > 0`, the list ends with one row card: "12 older flights are
  in Pro" and a "See plans" button (not in crew mode: there the row shows the text without the button).
- States: first load = eight skeleton rows; no flights at all = the Air Time empty state; a query with no result
  = "No flights match" / "Try a flight number, a city or an airline."; first-page error = the standard error
  block with "Try again"; next-page error = a footer row "Couldn't load more flights." with "Try again".

### 3.7 Airline monogram tiles

No airline logos or liveries are used anywhere. A tile is the two-character IATA airline code in white on a
flat colour.

Tile: rounded square, radius 8 (40 pt) or 6 (28 pt); text `#FFFFFF`, semibold, 15 pt (40) or 11 pt (28), not
scaled with Dynamic Type (it is a mark, and the row text carries the same information). No carrier → the
`highlight` fill with an `airplane` / `ic_plane` glyph in `muted`. Tiles are decorative for assistive tech
(hidden; the row label names the airline).

Colour algorithm, `monogramColor(code)` (pure, identical on both platforms):

1. `code` = the carrier code, upper-cased ASCII. If it is not exactly two characters from `A–Z0–9`, return nil
   (generic tile).
2. If the curated table below has the code, return that colour.
3. Otherwise hash the two ASCII bytes with 32-bit FNV-1a: `h = 2166136261`; for each byte `h = h XOR byte`, then
   `h = (h × 16777619) mod 2^32` (use unsigned 32-bit arithmetic: `UInt32` with `&*` in Swift, `UInt` in Kotlin).
   Return `fallbackPalette[h mod 12]`.

Fallback palette (index 0 to 11; white text is at least 6:1 on each):

| 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `#2F4A7A` | `#3F5E8C` | `#2E6474` | `#2F6B5A` | `#4A6B3F` | `#375A5A` | `#8A4B3A` | `#8C3F4E` | `#7A3F6B` | `#5A4585` | `#44508F` | `#4A5563` |

Curated table (a plain colour close to the airline's main colour, darkened where needed so white text is at
least 4.5:1; it is not a logo and must not be presented as one):

| Code | Airline | Colour | Code | Airline | Colour |
|---|---|---|---|---|---|
| 6E | IndiGo | `#1F2F86` | AI | Air India | `#B01E2C` |
| IX | Air India Express | `#B8451F` | UK | Vistara | `#5B2A5E` |
| SG | SpiceJet | `#B5202A` | QP | Akasa Air | `#5A2D82` |
| S5 | Star Air | `#1F5FA8` | I5 | AIX Connect | `#B5121B` |
| EK | Emirates | `#B01226` | QR | Qatar Airways | `#5C0632` |
| EY | Etihad Airways | `#3D3935` | SV | Saudia | `#0B5D3B` |
| WY | Oman Air | `#7A1F2B` | TK | Turkish Airlines | `#B30F16` |
| SQ | Singapore Airlines | `#1D3A6B` | CX | Cathay Pacific | `#005D63` |
| TG | Thai Airways | `#4B2A7B` | MH | Malaysia Airlines | `#1A3C8F` |
| AK | AirAsia | `#B5121B` | 3K | Jetstar Asia | `#B8400F` |
| VN | Vietnam Airlines | `#00607A` | KE | Korean Air | `#1B5E9E` |
| NH | ANA | `#13448F` | JL | Japan Airlines | `#A30018` |
| UL | SriLankan Airlines | `#8A1538` | QF | Qantas | `#B8001F` |
| NZ | Air New Zealand | `#1F1F1F` | ET | Ethiopian Airlines | `#1F6B36` |
| BA | British Airways | `#1B3E8A` | LH | Lufthansa | `#05164D` |
| AF | Air France | `#002157` | KL | KLM | `#00679A` |
| LX | SWISS | `#B01020` | VS | Virgin Atlantic | `#A8002A` |
| FR | Ryanair | `#073590` | U2 | easyJet | `#B34A00` |
| AA | American Airlines | `#0A4F8C` | DL | Delta Air Lines | `#003A70` |
| UA | United Airlines | `#0033A0` | WN | Southwest Airlines | `#304CB2` |
| AC | Air Canada | `#B81F1A` | AS | Alaska Airlines | `#01426A` |
| B6 | JetBlue | `#003876` | | | |

The table's airline name is also the **last** fallback for an airline's display name: server `airline_name` →
table name → the code.

---

## 4. Route map screen

A pushed screen, title "Route map", opened from the summary card's row button. Data: the selected chip's
`passport_core` answer.

### 4.1 Layout (top to bottom, one scroll view)

1. Inline title "Route map"; trailing share button (shares the route map image, 4.5; step 10, not drawn before).
2. Year chips (2.3).
3. The map (4.2), full width, height = 0.62 × width, clamped to 220 … 360 pt, radius 20, inside the gutters.
4. Countries row (4.3).
5. Airports row: up to 12 chips "BLR 31" (code, count; `caption` style, chip radius 8, `paperSunken`), most
   visited first, in a horizontally scrolling row. It does not move by itself.
6. Stats block: the same field grid as the summary card (2.4) on a `flyCard`, with time in the air as the first
   field.
7. Line, `footnote`, `muted`, centred: "Flying with FlightNudge since March 2025" (month and year of
   `member_since`, formatted with the locale's stand-alone month, pattern `LLLL yyyy`). Hidden when
   `member_since` is null.
8. "All stats" sections (4.4).

### 4.2 The map

A flat world map with one arc per route and one dot per airport, redrawn when the chip changes.

Common rules:

- Routes come from `routes[]` (section 8.2), which is already de-duplicated by unordered pair and capped.
- An arc is the great circle between the two airports, sampled with the existing great-circle helper (iOS
  `GreatCircle.interpolate`, Android `GreatCircle.path`, 48 segments) and split where it crosses the
  antimeridian. Stroke: the map `route` colour, width 1.5 pt, opacity `0.45 + 0.55 × min(n, 5) / 5`.
- Airport dot: the existing map dot (fill + ring from the map palette), 6 pt; airports with 10 or more visits 8 pt.
  Dots are drawn above arcs. No labels on dots.
- Initial camera: fit all dots with 12 % padding; with fewer than two dots, show the whole world. The user can
  pan and pinch-zoom. No rotation, no tilt.
- When the chip changes, arcs and dots cross-fade (0.25 s). Reduce Motion: they swap instantly.
- When `routes_total > routes.length`, show under the map, `footnote`, `muted`: "Showing your 300 most-flown
  routes".
- No routes: the map shows the plain world and the text "Routes show up here after your first flight."
- Accessibility: the map is one element: "Map of your routes: 24 routes between 17 airports". It is not a
  custom-rotor target; the airports and countries rows below carry the detail.

iOS (MapKit): `Map(position:, interactionModes: [.pan, .zoom])` with
`.mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))`,
as in `FlightMapView.swift`. Arcs are `MapPolyline` (one per split segment) with `FlyColor.mapRoute`; dots are
`Annotation`s with the existing dot view. Camera: `MapCameraPosition.rect` of the padded bounding box.

Android (MapLibre 13.7.1, offline): a new `RouteMapStyle` built like `FlightMapStyle` (ocean background,
graticule, land from `asset://map/land-110m.geojson`, `MapPalette.of(dark)`), with two GeoJSON sources:
`routes` (a `FeatureCollection` of `LineString`s with a numeric `n` property; line layer with
`line-opacity` interpolated from `n`) and `route-airports` (points with `count`; circle layer). No tiles, no
glyphs, no network. Rotation and tilt gestures are disabled. `FlightMapStyleTest` gets a sibling
`RouteMapStyleTest` (layer order: ocean, graticule, land, land-outline, routes, route-airports).

### 4.3 Countries row

- One flag per entry of `countries[]` (ISO 3166-1 alpha-2), in the server's order, as **emoji**:
  `flagEmoji("IN")` = the two regional-indicator scalars `U+1F1E6 + (letter − 'A')`. Codes that are not two
  letters `A–Z` are skipped.
- Size `title2`; up to 12 flags, then a "+5" chip. The row wraps to a second line at large text sizes.
- Leading label, `caption`: "Countries" (the existing `passport_tile_countries` string) and the count.
- Accessibility: one element, "Countries: India, Singapore, United States" (names from the device locale:
  `Locale.localizedString(forRegionCode:)` / `Locale("", code).displayCountry`). The emoji are hidden from
  assistive tech.

### 4.4 "All stats" sections (moved from the old screen, behaviour unchanged)

These are the existing views of `PassportScreen.swift` / `PassportRoute.kt`, reused as they are (same data,
same strings after the rename of 9.2). Do not restyle or rewrite them in this pass.

In this order, each a `flyCard` with a `caption` header, shown only when it has content: Highlights (longest
flight, most flown route, departed on time, longest delay: the existing rows and strings); Flights by month (the
existing bar chart); Airports; Airlines (each row gets a 28 pt monogram tile); Planes; Carbon footprint (with
the existing note); Year in the air (the existing Year in Review card preview with "Share my year"; shown for
the current year as today); Added from your calendar (the existing list with remove, show-all and its note).

### 4.5 Route map image (share) and the share palette

The palette is needed in step 8 (the Air Time card image, 2.9). The route map image itself is **after the MVP
line (step 10)**.

All three share images (Air Time card 2.9, route map, delay report 5.4) use one fixed dark palette in both
themes, so a shared image always looks the same:

| Role | Colour |
|---|---|
| image background | `#0E1117` |
| card | `#171B23` |
| sunken / map ocean | `#141821` |
| map land | `#2A303C` |
| hairline, perforation | `#2A303C` |
| text | `#F2EEE6` |
| secondary text | `#A7ADB8` |
| line work, arcs, dots ring | `#B4BAC4` |
| delayed figure | `#D9A65E` |

Route map image, 1080 × 1350 px (360 × 450 pt at 3×), a stub card with 24 pt margins:

- Top part (about 58 % of the height): "FlightNudge" and the scope line ("All time" / "Last 12 months" / "2026");
  then the map, drawn **on a canvas, not from a map snapshot**: equirectangular projection
  (`x = (lon + 180) / 360 × w`, `y = (90 − lat) / 180 × h`, section 8.7 `projectEquirect`), cropped to latitudes
  +75 … −58; land polygons from `land-110m.geojson` filled with the land colour; arcs (48-point great circles,
  split at the antimeridian) in the line colour at 1.5 pt; dots 5 pt. Then the flags row (up to 10 flags).
- Perforation.
- Bottom part: the field grid: flights, distance, time in the air, airports, airlines, countries.
- Footer: "Tracked with FlightNudge". Optional line above it when `member_since` is known: "Flying with FlightNudge
  since March 2025". No name, no code strip.

Share text: the same as 2.9.

---

## 5. Delay report screen

A pushed screen, title "Delay report", opened from the delay card. Data: `delayed`, `avg_delay_min`,
`airline_delay`, `airborne_minutes` from the selected chip's answer. **Delayed means the flight reached the gate
15 minutes or more after the planned arrival time** (section 8.1); the screen says so in words.

### 5.1 Layout

1. Inline title "Delay report"; trailing share button (5.4; step 10, not drawn before).
2. Year chips (2.3).
3. **Share of late flights** (`flyCard`): `numeralHero` "59%" in `ink`; `title3` "of your flights arrived
   late"; `footnote`, `muted`: "29 of 49 flights arrived 15 minutes or more after the planned time". When
   `delayed.known < flights`: a second `footnote`: "4 flights have no arrival time and are left out."
4. **Time lost** (`flyCard`, 3 pt leading rule in the `delayed` hue). This is our own counter, not a split-flap
   board:
   - caption "Time lost to delays";
   - `lostTimeText(delayed.total_min)` in `numeralHero`, unit in `title2` `muted` ("12 h", "52 min");
   - a **share bar**: a 6 pt capsule track (`highlight`) with a fill in the `delayed` base hue whose width is
     `lostShare = delayed.total_min / airborne_minutes`, clamped to 0 … 1, minimum visible width 6 pt when > 0;
   - `footnote`, `muted`: "That is 4% of your time in the air" (rounded; "less than 1%" when it rounds to 0 and
     the total is above 0);
   - `callout`: "Late flights arrived 25 min late on average".
5. **Longest delay** (`flyCard`, existing caption "Longest delay"): `numeralL` `durationText(arr_delay_min)`
   ("1 h 12 min"); `footnote`: "AI 174 · SFO → DEL · 23 Feb 2024". Tapping opens the flight detail when
   `flight_id` is present. Hidden when `delayed.worst` is null.
6. **Airlines by time lost** (`flyCard`): up to five rows from `airline_delay[]`, in the server's order. Each
   row: 28 pt monogram tile; the airline name (`headline`; name fallback from 3.7); on the right
   `durationText(total_min)` in tabular digits; under them a 6 pt bar (`highlight` track, `accentLine` fill; the
   first row's fill uses the `delayed` hue) with width `total_min / max(total_min)`; `footnote`, `muted`: "7 of
   12 flights late". Hidden when the list is empty.

### 5.2 Motion

- **(After the MVP line, step 12.)** When the screen opens, the two big numbers roll once from 0 to their value
  (0.4 s, `FlyMotion.emphasized`) and the bars grow from 0 width with the same timing. In the MVP they appear
  at their final values.
- When the chip changes, numbers roll and bars resize with
  `FlyMotion.standard`.
- Reduce Motion / animator scale 0: final values at once, no roll, no growing bars.
- No haptics on this screen other than the chip change.

### 5.3 States

- Loading: skeleton cards. Error: as in 2.10.
- `delayed.known == 0`: empty state, headline "No delays to report", body "Delays show up after flights you track
  have landed." No cards.
- `delayed.count == 0` with `known > 0`: card 3 shows "0%" and "Every flight arrived on time" in the `onTime`
  colour; cards 4 to 6 are hidden.

### 5.4 Delay report image (share; after the MVP line, step 10)

1080 × 1350 px, the share palette (4.5), a stub card. Top part: "FlightNudge" and "Delay report · 2026" (or the
overview scope line); the percent in a 96 pt bold numeral with "of my flights arrived late"; the time lost
("12 h lost to delays") in the delayed-figure colour. Perforation. Bottom part: the airline bars (up to three
rows: tile, name, bar, duration) and "Longest delay: 1 h 12 min · AI 174". Footer "Tracked with FlightNudge".
Share text: "My delay report on FlightNudge: 59% of my flights arrived late, 12 h lost."

Accessibility of the screen: each card is one element with a full sentence, for example "59 percent of your
flights arrived late. 29 of 49 flights arrived 15 minutes or more after the planned time." Bars are read as
"IndiGo, 5 hours 10 minutes lost, 7 of 12 flights late". Colour is never the only cue: every figure has words.

---

## 6. Globe (iOS only, after the MVP line)

**Android has no globe and no separate world view.** MapLibre Android 13.7.1 (the bundled version) has no
globe projection, and adding or upgrading a map dependency is not allowed. On Android the flat Route map
(section 4) is the map; nothing in this section is built there.

On iOS the globe is step 9. It is the first thing on the Air Time tab (2.2, item 4): an inline card, 26,000 km
out so the whole globe fits the wide card, that does not load Air Time itself. The card's expand button ("Open
globe") opens the full-screen view below.

A full-screen view of every route of the selected chip, behind a draggable sheet. It is presented with
`fullScreenCover`, so the tab bar is not involved.

### 6.1 The globe

- `Map(position:)` with `.mapStyle(.imagery(elevation: .realistic))`, filling the screen and ignoring safe
  areas. Camera: `MapCamera(centerCoordinate:, distance: 20_000_000, heading: 0, pitch: 0)`, so the earth is
  shown as a globe. Centre: the most visited airport (`airports[0]`, coordinates from the first route that has
  it), else latitude 20, longitude 0. Interaction: pan, zoom and rotate.
- Routes: one `MapPolyline` per route as a geodesic (the existing `geodesic()` helper), stroke `#E6E8EC` at
  80 %, width 1.5. Airport dots: `Annotation`, 6 pt, fill `#0E1117`, ring `#B4BAC4` (they sit on imagery, so
  they use the dark-map values in both themes).
- Top left: a close button (glass circle, `xmark`, label "Close"). Top right: a toggle (glass circle,
  `map` / `globe`, labels "Flat map" / "Globe") that switches the style between the globe and
  `.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll)` at the same centre.
- The sheet: `.sheet(isPresented: .constant(true))` on the cover, with
  `.presentationDetents([.height(132), .medium, .large], selection:)`, starting at `.medium`,
  `.presentationBackgroundInteraction(.enabled(upThrough: .medium))`, `.interactiveDismissDisabled()`,
  `.presentationDragIndicator(.visible)` and the `paperRaised` background. Content: the year chips, then the
  summary card's fields as a compact grid (time in the air first), then the countries row. At `.height(132)`
  only the chips and one line ("53 flights · 196,901 km · 11d 15h") are visible. Closing the cover dismisses
  the sheet first.
- Motion: when the screen opens, the camera moves once from a distance of 30,000,000 to 20,000,000 over 1.2 s
  (`.easeInOut`). When another chip's answer arrives, the camera re-centres over 0.6 s; it stays where
  it is while the chip loads and when the centre is the same airport. **The globe never spins by itself.**
- Reduce Motion: no opening move and no re-centre animation (the camera is set directly); arcs appear at once.
- VoiceOver: the map is one element, "Globe with your routes: 24 routes between 17 airports", with the hint
  "The numbers are in the sheet below". Close and the toggle come first in the focus order, then the sheet.
- The Apple Maps legal label must stay visible above the smallest detent.

### 6.2 States

Loading: the globe without routes and a skeleton line in the sheet. Empty: the plain globe and, in the sheet,
the Air Time empty text. Error: the sheet shows "Couldn't load your Air Time" with "Try again". Free plan and
a limited answer: the sheet shows one line with the text of `airtime_pro_title`. No network: MapKit may show a
blank globe; the sheet numbers still come from the cache.

---

## 7. Edit profile

### 7.1 Screen

Opened from the profile menu header. A pushed screen, title "Edit profile".

- A 72 pt / 72 dp avatar at the top (fill `highlight`, initials in `title1`, `ink`), updating as the user types.
- One text field, label "Your name", helper text "Friends you add see this name." Autocapitalisation: words. No
  autocorrect. Content type: name.
- A primary button "Save", enabled only when the cleaned name differs from the stored one. While saving it shows
  the existing loading state of the primary button.
- On success: go back, and show the snackbar / notice "Saved". The avatar on every tab updates at once.
- On failure: stay, show "Couldn't save your name. Try again." (inline notice), keep the typed text.
- Leaving with unsaved text does not ask for confirmation.
- Guests can set a name too (the profile row exists for every account).

Cleaning rule, `cleanDisplayName(text)` (pure): remove characters in `U+0000–U+001F`, `U+007F`,
`U+202A–U+202E` and `U+2066–U+2069`; collapse runs of whitespace to one space; trim. The result must be at most
40 characters (count user-perceived characters); longer input shows "Use 40 characters or fewer" under the field
and disables Save. An empty result disables Save. Display names are required.

Saving: update the caller's own `profiles.display_name` (section 8.4), then refresh the cached profile.

### 7.2 Initials, `initials(name)` (pure, identical on both platforms)

1. Clean the name with `cleanDisplayName`. If it is empty, return nil (the avatar shows the person glyph).
2. Split on spaces. Take the first user-perceived character (grapheme cluster: Swift `Character`; Kotlin
   `java.text.BreakIterator.getCharacterInstance()`) of the first word. If there are two or more words, also
   take the first grapheme of the **last** word.
3. Upper-case the result with the root locale (`uppercased()` / `uppercase(Locale.ROOT)`).

Examples are in section 11.2 (I1 to I8). The avatar's accessibility label is the full name, not the initials.

---

## 8. Data contract

Migration `supabase/migrations/20261202000042_air_time.sql`. It extends the existing functions (`create or
replace`, same signatures, same grants restated), adds one RPC (`my_past_flights`) and one internal function
(`air_time_legs`). All functions are `security definer`,
`set search_path = ''`, `stable`.

### 8.1 Definitions (used by SQL, both apps and all copy)

| Term | Definition |
|---|---|
| Counted leg | exactly what `passport_core` counts today: a tracked flight (`user_flights`, archived or not) with `act_dep is not null or (sched_dep < now() and status <> 'cancelled')`, plus every `logbook_legs` row that is not the same flight as a counted tracked flight (the existing "same flight" rule). Source `tracked` or `calendar` |
| Leg distance | tracked: great-circle km between the two airports (null when an airport is unknown); calendar: `distance_km` |
| Airborne minutes | as today (actual, else 0.9 × planned; calendar legs: `30 + km × 60 / 800`) |
| **Long haul** | leg distance **≥ 4000 km**, or airborne minutes **≥ 360** |
| **Earth lap** | **40 075 km**. `earth_laps = round(distance_km / 40075.0, 1)` |
| Arrival delay | tracked legs only: `act_arr − sched_arr` in minutes when both are known; else `flight_leg_history.arr_delay_min` for that flight when present; else unknown. Calendar legs: always unknown |
| **Delayed** | arrival delay **≥ 15 minutes**. A leg with an unknown arrival delay is neither delayed nor on time: it is left out of every delay figure |
| Time lost | the sum of the arrival delays of delayed legs (early and on-time legs do not reduce it) |
| Year of a leg | the year of `flight_date` (the local departure date) |
| Free 12-month rule | unchanged from migration 38: not Pro and no year → the last 12 months (`scope = "last12"`, `pro_limited = true`); not Pro and a year other than the current one → that year cut to the last 12 months (`pro_limited = true`); the current year → not limited. "Now" and "current year" use `Asia/Kolkata`, as today |

The existing `delay` object (`total_min`, `on_time_pct`, `worst`) stays **departure**-based and keeps feeding the
"Departed on time" highlight. The new Air Time cards and the Delay report use only the new, arrival-based
`delayed`, `avg_delay_min` and `airline_delay`.

Implementation (as in the draft migration): the set of counted legs comes from one internal function,
`public.air_time_legs(p_user uuid, p_from date, p_to date) returns table (…)` (executable by the service role
only), used by both `passport_core` and `my_past_flights`, so their counts always agree.

### 8.2 `passport_core` additions (also returned by `my_passport`)

Every field that exists today is unchanged. New top-level fields, computed over the same filtered set of legs
unless stated otherwise:

| Field | Type | Meaning |
|---|---|---|
| `long_haul` | integer | number of long-haul legs |
| `earth_laps` | number, one decimal | `round(distance_km / 40075.0, 1)`; `0` when there is no distance |
| `aircraft_top` | object or null | `{ "model": text, "count": integer }` = the first entry of `aircraft` (most legs, then model A→Z); null when no leg has a model |
| `delayed` | object | `{ "count": integer, "known": integer, "pct": integer or null, "total_min": integer, "worst": object or null }` |
| `delayed.count` | integer | delayed legs |
| `delayed.known` | integer | legs with a known arrival delay |
| `delayed.pct` | integer or null | `round(100.0 × count / known)`; null when `known = 0` |
| `delayed.total_min` | integer | time lost, rounded to whole minutes; `0` when there are no delayed legs |
| `delayed.worst` | object or null | the delayed leg with the largest arrival delay (ties: earlier date, then id): `{ "flight_id": uuid, "carrier": text, "number": text, "dep": text, "arr": text, "date": "YYYY-MM-DD", "arr_delay_min": integer }` |
| `avg_delay_min` | integer or null | `round(total_min / count)`; null when `count = 0` |
| `airline_delay` | array (max 5) | per carrier with at least one delayed leg: `{ "carrier": text, "name": text or null, "total_min": integer, "delayed": integer, "flights": integer }`. `flights` counts that carrier's legs with a known arrival delay. Order: `total_min` descending, then carrier. `name` as in `airlines` |
| `routes` | array (max 300) | unique **unordered** airport pairs where both airports have coordinates: `{ "dep": text, "arr": text, "dep_lat": number, "dep_lon": number, "arr_lat": number, "arr_lon": number, "n": integer }`. `dep` is the alphabetically smaller code of the pair and `arr` the larger; `n` counts legs in both directions. Order: `n` descending, then `dep`, then `arr`. Coordinates are rounded to 4 decimals |
| `routes_total` | integer | number of unique unordered pairs before the cap |
| `years` | array of integers | every year in which the user has at least one counted leg, newest first. **Not** cut by `p_year`, by the scope or by the 12-month rule (it only says that flights exist) |
| `locked_years` | array of integers | the years of `years` for which this caller's answer would be `pro_limited`: for a Pro caller `[]`; otherwise every year except the current one |
| `member_since` | "YYYY-MM-DD" or null | the date of `profiles.created_at` in `Asia/Kolkata` |

Example (`my_passport(null)`, Pro user; existing fields shortened):

```json
{
  "scope": "all",
  "year": 2026,
  "pro_limited": false,
  "flights": 53,
  "sources": { "tracked": 49, "calendar": 4 },
  "distance_km": 196901,
  "airborne_minutes": 16740,
  "block_minutes": 18010,
  "airports": [ { "iata": "BLR", "count": 31 }, { "iata": "DEL", "count": 18 } ],
  "countries": [ "AE", "IN", "MX", "MY", "SG", "US" ],
  "airlines": [ { "carrier": "6E", "name": "IndiGo", "count": 24 }, { "carrier": "AI", "name": "Air India", "count": 11 } ],
  "aircraft": [ { "model": "A321neo", "count": 16 }, { "model": "A320neo", "count": 9 } ],
  "longest": { "flight_id": "5f0c…", "carrier": "AI", "number": "173", "dep": "DEL", "arr": "SFO", "distance_km": 12380 },
  "top_route": { "dep": "BLR", "arr": "DEL", "count": 6 },
  "delay": { "total_min": 610, "on_time_pct": 61, "worst": { "carrier": "6E", "number": "6876", "dep_delay_min": 64 } },
  "co2_kg": 17820,
  "co2_method": "estimate-v1",
  "by_month": [ { "month": "2026-11", "flights": 3 } ],
  "first_flight_date": "2023-12-23",

  "long_haul": 11,
  "earth_laps": 4.9,
  "aircraft_top": { "model": "A321neo", "count": 16 },
  "delayed": {
    "count": 29,
    "known": 49,
    "pct": 59,
    "total_min": 725,
    "worst": { "flight_id": "9a1e…", "carrier": "AI", "number": "174", "dep": "SFO", "arr": "DEL", "date": "2024-02-23", "arr_delay_min": 72 }
  },
  "avg_delay_min": 25,
  "airline_delay": [
    { "carrier": "6E", "name": "IndiGo", "total_min": 310, "delayed": 14, "flights": 24 },
    { "carrier": "AI", "name": "Air India", "total_min": 185, "delayed": 7, "flights": 11 },
    { "carrier": "EK", "name": "Emirates", "total_min": 120, "delayed": 3, "flights": 4 }
  ],
  "routes": [
    { "dep": "BLR", "arr": "DEL", "dep_lat": 13.1979, "dep_lon": 77.7063, "arr_lat": 28.5665, "arr_lon": 77.1031, "n": 11 },
    { "dep": "DEL", "arr": "SFO", "dep_lat": 28.5665, "dep_lon": 77.1031, "arr_lat": 37.6188, "arr_lon": -122.375, "n": 4 }
  ],
  "routes_total": 24,
  "years": [ 2026, 2025, 2024, 2023 ],
  "locked_years": [],
  "member_since": "2025-03-14"
}
```

For a free user asking for 2024, the same shape comes back with `"scope": "year"`, `"year": 2024`,
`"pro_limited": true`, the numbers of whatever part of 2024 lies inside the last 12 months (often all zero,
`routes: []`, `delayed: { "count": 0, "known": 0, "pct": null, "total_min": 0, "worst": null }`,
`avg_delay_min: null`, `aircraft_top: null`), `years` still listing every year, and
`locked_years: [2025, 2024, 2023]`.

App parsing rules: every new field is optional on the wire (an old server omits them). Missing →
`long_haul = 0`, `earth_laps` computed locally with the existing helper, `aircraft_top` = first of `aircraft`,
`delayed` = `{0, 0, null, 0, null}`, `avg_delay_min = null`, `airline_delay = []`, `routes = []`,
`routes_total = routes.length`, `years = [year]`, `locked_years = []`, `member_since = null`. Unknown fields are
ignored. A route with a missing or non-numeric coordinate is dropped.

`friend_passport` is not changed and must not return any of the new fields (SQL test).

### 8.3 `my_past_flights`

```sql
public.my_past_flights(
  p_scope  text default 'all',     -- 'all' | 'year'
  p_year   int  default null,      -- required when p_scope = 'year', ignored when 'all'
  p_sort   text default 'date_desc',
  p_q      text default null,
  p_limit  int  default 50,
  p_offset int  default 0
) returns jsonb
```

Granted to `authenticated` only. It lists the caller's counted legs (8.1), tracked and calendar merged, under
the same free 12-month rule as `my_passport` (`p_scope = 'all'` behaves like `my_passport(null)`,
`p_scope = 'year'` like `my_passport(p_year)`).

Errors (same style as the existing functions): no session → `not_authenticated` (`28000`); `p_scope` not one of
the two values, or `'year'` without `p_year` → `invalid_scope` (`22023`); a year outside 1950 … current year + 1
→ `invalid_year` (`22023`); an unknown `p_sort` → `invalid_sort` (`22023`). `p_limit` is clamped to 1 … 100
(null → 50); `p_offset` is clamped to 0 … 5000 (null → 0). `p_q` is trimmed and cut to 40 characters; empty →
null.

Sort keys (every order ends with `date desc, id` so paging is stable; null or empty keys sort last):

| `p_sort` | Order | `group` value of a row |
|---|---|---|
| `date_desc` | `date desc` | the year, e.g. `"2026"` |
| `date_asc` | `date asc` | the year |
| `from` | `dep asc` | `dep` |
| `to` | `arr asc` | `arr` |
| `airline` | the carrier's one name (the name rule of the `airline_name` field below, else the carrier code), ascending, case-insensitive; then `carrier`, so all rows of a carrier stay together | `carrier`, or `""` when unknown |
| `plane` | `aircraft_model asc` (case-insensitive) | `aircraft_model`, or `""` |
| `reg` | `aircraft_reg asc` | `aircraft_reg`, or `""` |

Search: when `p_q` is not null, keep a leg when `lower(p_q)` is a substring of the lower-cased text of any of:
`carrier || number`, `carrier || ' ' || number`, `dep`, `arr`, departure city, arrival city, departure airport
name, arrival airport name, `airline_name`, `aircraft_model`, `aircraft_reg`. Use `position(… in …) > 0`, not
`like`, so `%` and `_` in the query are plain characters.

Response:

```json
{
  "scope": "all",
  "year": null,
  "sort": "date_desc",
  "q": null,
  "pro_limited": false,
  "visible_from": null,
  "hidden": 0,
  "total": 53,
  "limit": 50,
  "offset": 0,
  "has_more": true,
  "groups": [ { "key": "2026", "count": 8 }, { "key": "2025", "count": 18 }, { "key": "2024", "count": 25 }, { "key": "2023", "count": 2 } ],
  "rows": [
    {
      "id": "t:5f0c2a9e-0000-4000-8000-000000000001",
      "src": "tracked",
      "flight_id": "5f0c2a9e-0000-4000-8000-000000000001",
      "logbook_id": null,
      "carrier": "6E",
      "number": "1248",
      "airline_name": "IndiGo",
      "date": "2026-11-29",
      "dep": "SIN",
      "arr": "BLR",
      "dep_city": "Singapore",
      "arr_city": "Bengaluru",
      "dep_country": "SG",
      "arr_country": "IN",
      "distance_km": 3176,
      "aircraft_model": "A321neo",
      "aircraft_reg": "VT-IUA",
      "arr_delay_min": 22,
      "group": "2026"
    },
    {
      "id": "l:0b7d4c11-0000-4000-8000-000000000002",
      "src": "calendar",
      "flight_id": null,
      "logbook_id": "0b7d4c11-0000-4000-8000-000000000002",
      "carrier": null,
      "number": null,
      "airline_name": null,
      "date": "2026-10-06",
      "dep": "SFO",
      "arr": "CCU",
      "dep_city": "San Francisco",
      "arr_city": "Kolkata",
      "dep_country": "US",
      "arr_country": "IN",
      "distance_km": 12570,
      "aircraft_model": null,
      "aircraft_reg": null,
      "arr_delay_min": null,
      "group": "2026"
    }
  ]
}
```

Field rules:

| Field | Rule |
|---|---|
| `scope`, `year`, `sort`, `q` | the effective request: `scope` is `"all"`, `"last12"` (a free caller asking for `all`) or `"year"`; `year` is null unless `scope = "year"` |
| `pro_limited` | true when the 12-month rule cut the answer (same rule as `passport_core`) |
| `visible_from` | `"YYYY-MM-DD"`, the first visible date when `pro_limited`, else null |
| `hidden` | counted legs inside the requested scope/year that the 12-month rule hid (ignores `p_q`); `0` when not limited |
| `total` | legs that match scope, year, the 12-month rule and `p_q` |
| `has_more` | `offset + rows.length < total` |
| `groups` | one entry per distinct `group` value over the **whole** matching set (not just this page), in the same order as the rows, capped at 400 entries. Sent with every page |
| `rows[].id` | `"t:" || flight_id` or `"l:" || logbook_id`; stable, used as the list key |
| `carrier`, `number` | null together for an unnumbered calendar leg |
| `airline_name` | tracked: `flights.airline_name` of that flight. Calendar leg with a carrier: the carrier's one name = the newest non-null `airline_name` among the caller's own legs of that carrier, else one non-null `airline_name` of any `public.flights` row with that carrier, else null |
| `dep_city`, `arr_city`, `dep_country`, `arr_country` | from `public.airports`; null when the airport is unknown |
| `distance_km` | integer, null when unknown |
| `aircraft_model` | `flights.aircraft_model`, else `public.aircraft.model` for the flight's registration, else null (note: the `aircraft` list and `aircraft_top` of `passport_core` use only `flights.aircraft_model`, decision O14) |
| `aircraft_reg` | `flights.aircraft_reg`, else null |
| `arr_delay_min` | the arrival delay (8.1), rounded; may be negative; null when unknown |

`total` for `p_q = null` must equal `flights` of `my_passport` for the same scope and year (SQL test).

### 8.4 Display name

After interactive Google login or linking, call `initialize_google_display_name` with the expected account ID. Migration 65 fills only generated names from the signed-in account’s Google identity. When no usable name is available, a temporary Traveler label keeps existing shared flights identifiable. A fresh profile response prompts signed-in users to set a name. Guests can continue without that prompt.

`profiles.display_name` (max 80 characters in the table) is updatable by its owner
(column grant in the init migration). Apps send `update profiles set display_name = <cleaned name> where
id = auth.uid()` through PostgREST and then re-read the profile. The app-side limit is 40 characters (7.1).

### 8.5 Promotion banner

Out of scope (1.9). The migration contains no `promo_banner()`, no `is_json_text()` and no new constraint on
`app_config`.

### 8.6 Fixtures for the app tests

Both app builders save the example from 8.2 as `air_time.json` and the example from 8.3 as `past_flights.json`
**with the shortened ids (`"5f0c…"`, `"9a1e…"`) replaced** by `5f0c2a9e-0000-4000-8000-000000000001` and
`9a1e77b0-0000-4000-8000-000000000003`, and use them in the parser tests (11.2, P-cases).

### 8.7 Pure functions shared by both apps

Names are the Swift ones; Kotlin uses the same names in `AirTime.kt`. All are pure and have identical tests.

| Function | Rule |
|---|---|
| `airTimeParts(minutes) → (days, hours, minutes)` and `airTimeText` | `m < 60` → "45m"; `m < 1440` → "21h 24m"; else "11d 15h" (minutes dropped; hours = `(m mod 1440) / 60` floored). Units come from strings (section 9) |
| `lostTimeParts(minutes) → (value, unit)` and `lostTimeText` | `m < 60` → `(m, minutes)` "52 min"; else `((m + 30) / 60 floored, hours)` "12 h" |
| `durationText(minutes)` | `m < 60` → "52 min"; else "1 h 12 min", and "2 h" when the minutes are 0 |
| `lostShare(lostMin, airborneMin) → Double` | `0` when `airborneMin ≤ 0`; else `min(1, lost / airborne)`. `lostSharePercent` = rounded to a whole percent |
| `earthLapsText(laps)` | one decimal with the locale's decimal separator and ASCII digits, e.g. "4.9" |
| `airTimeChips(years, lockedYears, isPro) → [Chip]` | overview chip (kind `all` when Pro, `last12` otherwise) followed by one chip per year, newest first, `locked` when the year is in `lockedYears`; duplicate years removed |
| `monogramColor(code)` | section 3.7 |
| `flagEmoji(code)` | section 4.3; nil for an invalid code |
| `cleanDisplayName`, `initials` | section 7 |
| `flightLogSections(rows, groups) → [Section]` | walks the rows in order and starts a new section whenever `group` changes; the section count comes from `groups` (by key), falling back to the number of rows seen |
| `nextSort(current, tapped)` | tapping Date when `date_desc` is selected gives `date_asc` and the reverse; any other chip gives its key; tapping Date from another chip gives `date_desc` |
| `routeArcs(routes, segments = 48) → [[GeoPoint]]` | great-circle points per route, split into two lines where consecutive longitudes differ by more than 180° |
| `projectEquirect(lat, lon, width, height) → (x, y)` (step 10) | `x = (lon + 180) / 360 × width`, `y = (90 − lat) / 180 × height` |
| `barFraction(value, max)` | `0` when `max ≤ 0`, else `value / max` clamped to 0 … 1 |

### 8.8 Caps and performance

- Caps (all enforced by the server): `routes` 300, `airline_delay` 5, `groups` 400, page size 100, offset 5000, query 40 characters.
- `passport_core` builds its base set once (mark the CTEs `materialized` or use the internal function once) and
  computes every aggregate from it. `years` needs one extra pass over the user's legs without the date filter.
- Indexes that already serve these queries: `user_flights_unique (user_id, flight_id)`,
  `logbook_legs_route_idx (user_id, flight_date, …)`, `flights_unique_leg (carrier_iata, …)` for the airline-name
  lookup of calendar legs. No new index is required; do not add one without an `explain` that shows the need.
- Target: under 150 ms for a user with 2 000 legs on the test database.
- Apps call `my_passport` once per selected chip and keep the answer in memory (2.3). They call
  `my_past_flights` with limit 5 for the preview and limit 50 for the Flight log. Chip, sort and query changes
  cancel the request in flight. No polling.
- The response for a heavy user stays under about 40 kB (300 routes ≈ 30 kB).

---

## 9. Strings

Rules:

- **English only.** No other language is added anywhere: no `values-hi` folder, no `hi` (or any other)
  localisation in a string catalog, no translation check script.
- **One key per platform, one English text.**
  - Android: the key in the first column. New strings go in `res/values/strings_airtime.xml`; "reuse" means the
    key already exists in another `strings_*.xml` and is used as it is (no duplicate).
  - iOS: `FlyTrack/Localizable.xcstrings`, where **the English text is the key** (the catalog's existing
    convention, source language `en`). Where the table shows `%1$d` / `%1$s`, the iOS key uses `%lld` / `%@`
    (written as string interpolation in `String(localized:)`). A plural is one catalog entry whose key is the
    "other" form, with `one` and `other` plural variations in `en`. Two rows with the same English text are one
    iOS key. "Reuse" rows that the iOS catalog does not have yet (for example "To", "Airline", "Saved",
    "Preparing your card…") are added to it.
- Wording (`UI_FRIENDLY_PASS.md` section 2): "plane", not "aircraft"; "Plane registration", not "tail";
  "Try again"; Pro stays "Pro".
- Flight numbers, IATA codes, registrations, years and clock times are shown as they are, in ASCII digits.
- Rows marked **(step N)** belong to a step after the MVP line and are added only when that step is built.

### 9.1 New strings

Shell and profile:

| Android key | English (iOS key) |
|---|---|
| reuse `flights_title` | My flights |
| reuse `friends_title` | Friends |
| reuse `passport_title` (renamed, 9.2) | Air Time |
| `shell_search` | Search |
| `shell_search_a11y` | Search or add a flight |
| `shell_profile_a11y` | Profile and settings |
| `shell_profile_add_name` | Add your name |
| `profile_edit_title` (menu row and screen title) | Edit profile |
| `shell_menu_manage_friends` | Manage friends |
| reuse `action_settings` | Settings |
| reuse `radar_action_near_me` | Planes near me |
| `shell_share_flight_a11y` (step 12) | Share my next flight |
| reuse `friends_invite_chooser` (step 12) | Invite a friend |
| `shell_share_airtime_a11y` (step 8) | Share my Air Time |
| `flights_empty_title` (value changes) | Where to next? |
| `flights_empty_message` (value changes) | Tap Search and add your flight number. FlightNudge will watch the gate, delays and baggage belt for you. |
| `profile_name_label` | Your name |
| `profile_name_helper` | Friends you add see this name. |
| `profile_name_too_long` | Use 40 characters or fewer |
| `profile_save` | Save |
| `profile_saved` | Saved |
| `profile_save_failed` | Couldn't save your name. Try again. |

On iOS the My flights empty state uses its existing keys for the headline and body: replace those two keys
with the two English texts above. The old key "No flights yet" stays in the catalog (the Air Time empty
state uses it).

Friends tab:

| Android key | English (iOS key) |
|---|---|
| `friendstab_filter_everyone` (step 12) | Everyone |
| `friendstab_add` | Add friend |
| `friendstab_empty_title` | See where your friends are flying |
| `friendstab_empty_body` | Add a friend on FlightNudge to see their flights here. |
| `friendstab_none_for` (step 12) | No flights from %1$s right now |
| `friendstab_enter_code` (Android: new; iOS: the key already exists) | Enter a friend's code |

Air Time tab:

| Android key | English (iOS key) |
|---|---|
| reuse `passport_tab_overview_all` | All time |
| reuse `passport_tab_overview_last12` | Last 12 months |
| `airtime_chip_locked_a11y` | %1$d, older flights need Pro |
| `airtime_time_label` | Time in the air |
| `airtime_time_dh` | %1$dd %2$dh |
| `airtime_time_hm` | %1$dh %2$dm |
| `airtime_time_m` | %1$dm |
| reuse `passport_tile_flights` | Flights |
| `airtime_long_haul` (plural) | %1$d long-haul \| %1$d long-haul |
| `airtime_field_distance` | Distance |
| `airtime_distance_km` | %1$s km |
| `airtime_earth_laps` | %1$s× around the world |
| reuse `passport_tile_airports` | Airports |
| reuse `passport_tile_airlines` | Airlines |
| reuse `passport_tile_countries` | Countries |
| reuse `social_passport_tile_block_hours` | Gate-to-gate hours |
| `airtime_open_routemap` | Route map and all stats |
| reuse `passport_total_delay` | Time lost to delays |
| `airtime_unit_h` | %1$d h |
| `airtime_unit_min` | %1$d min |
| `airtime_duration_h_min` | %1$d h %2$d min |
| `airtime_delay_avg` | Late flights arrived %1$s late on average |
| `airtime_delay_none` | Every flight arrived on time |
| `airtime_delay_unknown` | No arrival times yet. Delays show up after flights you track have landed. |
| `airtime_plane_caption` | Most-flown plane |
| `airtime_flights_count` (plural) | %1$d flight \| %1$d flights |
| `airtime_pro_title` | See your full Air Time |
| `airtime_pro_body` | The free plan covers your last 12 months. FlightNudge Pro adds every older flight to your map and numbers. |
| reuse `passport_pro_action` | See plans |
| `airtime_log_title` | Flight log |
| `airtime_log_see_all` | See all |
| iOS only, step 9 (no Android key) | Open globe (the inline globe's expand button) |
| `airtime_summary_line` | %1$s · %2$s · %3$s |
| `airtime_stats_title` | Your stats |
| iOS only, step 9 (no Android key) | Drag to look around. Your numbers are below the map. |
| reuse `passport_empty_title` | No flights yet |
| reuse `passport_empty_message` | Flights you track show up here once they take off. |
| reuse `passport_empty_year_message` | Nothing flown in %1$d yet. Flights you track show up here once they take off. (iOS: the existing key, which uses `%@` for the year) |
| reuse `action_add_flight` | Add flight |
| reuse `passport_error_title` (renamed, 9.2) | Couldn't load your Air Time |
| reuse `action_retry` | Try again |
| `airtime_share_text` (step 8) | My Air Time on FlightNudge: %1$s flights, %2$s km. |
| `airtime_card_in_the_air` (step 8) | in the air |
| reuse `passport_card_footer` | Tracked with FlightNudge |
| reuse `passport_share_preparing` (step 8) | Preparing your card… |
| reuse `passport_share_failed` (step 8) | Couldn't share the card. Try again. |

Flight log:

| Android key | English (iOS key) |
|---|---|
| `flightlog_search_hint` | Search flights, cities, airlines |
| `flightlog_sort_date` | Date |
| `flightlog_sort_from` | From |
| `flightlog_sort_to` | To |
| `flightlog_sort_airline` | Airline |
| `flightlog_sort_plane` | Plane |
| `flightlog_sort_reg` | Plane registration |
| `flightlog_sort_newest_a11y` | Date, newest first |
| `flightlog_sort_oldest_a11y` | Date, oldest first |
| `flightlog_group_unknown` | Not known |
| `flightlog_group_place` | %1$s · %2$s |
| `flightlog_row_cities` | %1$s to %2$s |
| `flightlog_row_a11y` | %1$s, %2$s to %3$s, %4$s |
| `flightlog_from_calendar_a11y` | added from your calendar |
| `flightlog_density_compact_a11y` (step 11) | Show compact rows |
| `flightlog_density_comfortable_a11y` (step 11) | Show larger rows |
| `flightlog_no_results_title` | No flights match |
| `flightlog_no_results_body` | Try a flight number, a city or an airline. |
| `flightlog_hidden` (plural) | %1$d older flight is in Pro \| %1$d older flights are in Pro |
| `flightlog_more_failed` | Couldn't load more flights. |
| reuse `calendarimport_passport_remove` (renamed, 9.2; step 12 in the Flight log) | Remove from Air Time |

Route map and globe:

| Android key | English (iOS key) |
|---|---|
| `routemap_title` | Route map |
| `routemap_countries_a11y` | Countries: %1$s |
| `routemap_more` | +%1$d |
| `routemap_since` | Flying with FlightNudge since %1$s |
| `routemap_map_a11y` | Map of your routes: %1$d routes between %2$d airports |
| `routemap_capped` | Showing your %1$d most-flown routes |
| `routemap_empty` | Routes show up here after your first flight. |
| `routemap_share_a11y` (step 10) | Share route map |
| `routemap_year_section` | Year in the air |
| iOS only, step 9 | Globe with your routes: %1$d routes between %2$d airports |
| iOS only, step 9 | The numbers are in the sheet below |
| iOS only, step 9 | Flat map |
| iOS only, step 9 | Globe |
| iOS only, step 9 | %@ · %@ · %@ |
| reuse `action_close` | Close |

Delay report:

| Android key | English (iOS key) |
|---|---|
| `delayreport_title` | Delay report |
| `delayreport_pct` | %1$d%% |
| `delayreport_pct_caption` | of your flights arrived late |
| `delayreport_pct_detail` | %1$d of %2$d flights arrived 15 minutes or more after the planned time |
| `delayreport_unknown` (plural) | %1$d flight has no arrival time and is left out. \| %1$d flights have no arrival time and are left out. |
| `delayreport_share_of_air` | That is %1$d%% of your time in the air |
| `delayreport_share_small` | That is less than 1% of your time in the air |
| reuse `passport_worst_delay` | Longest delay |
| `delayreport_worst_detail` | %1$s · %2$s → %3$s · %4$s |
| `delayreport_airlines_title` | Airlines by time lost |
| `delayreport_airline_detail` | %1$d of %2$d flights late |
| `delayreport_airline_a11y` | %1$s, %2$s lost, %3$d of %4$d flights late |
| `delayreport_empty_title` | No delays to report |
| `delayreport_empty_body` | Delays show up after flights you track have landed. |
| `delayreport_share_a11y` (step 10) | Share delay report |
| `delayreport_card_caption` (step 10) | of my flights arrived late |
| `delayreport_card_lost` (step 10) | %1$s lost to delays |
| `delayreport_card_worst` (step 10) | Longest delay: %1$s · %2$s |
| `delayreport_share_text` (step 10) | My delay report on FlightNudge: %1$d%% of my flights arrived late, %2$s lost. |

Spoken durations (VoiceOver / TalkBack) are not strings: use the platform formatter in wide style (iOS
`Duration.formatted(.units(allowed: [.days, .hours, .minutes], width: .wide))`, Android
`android.icu.text.MeasureFormat` with `FormatWidth.WIDE`).

### 9.2 Rename table: "Passport" → "Air Time"

Every existing user-facing string that contains the word, on both platforms. Key names do not change on
Android. On iOS the key is the English text, so the key changes: rename the catalog entry and every call site.
XML comments and code identifiers are not user-facing and may stay.

Android (`res/values/…`):

| File | Key | English old → new |
|---|---|---|
| `strings_alertextras.xml` | `settings_open_passport` | Passport and Year in Review → **delete** (the Settings row is removed, 1.6) |
| `strings_alertextras.xml` | `settings_open_passport_message` | (no "Passport" in it) → **delete** with the row |
| `strings_billing.xml` | `billing_benefit_more_body` | "… plane change alerts, your full Passport and email import." → "… plane change alerts, your full Air Time history and email import." |
| `strings_calendarimport.xml` | `calendarimport_section_past` | Past · for your Passport → Past · for your Air Time |
| `strings_calendarimport.xml` | `calendarimport_row_in_passport` | In your Passport → In your Air Time |
| `strings_calendarimport.xml` | `calendarimport_progress_passport` | Adding past flights to your Passport… → Adding past flights to your Air Time… |
| `strings_calendarimport.xml` | `calendarimport_status_added` | Added to Passport → Added to Air Time |
| `strings_calendarimport.xml` | `calendarimport_done_passport_caption` | Your Passport → Your Air Time |
| `strings_calendarimport.xml` | `calendarimport_done_open_passport` | See my Passport → See my Air Time |
| `strings_calendarimport.xml` | `calendarimport_passport_remove` | Remove from Passport → Remove from Air Time |
| `strings_calendarimport.xml` | `calendarimport_passport_remove_confirm` | Remove this flight from your Passport? → Remove this flight from your Air Time? |
| `strings_calendarimport.xml` | `calendarimport_passport_removed` | Removed from your Passport → Removed from your Air Time |
| `strings_calendarimport.xml` | `calendarimport_add_failed` | Couldn't add to your Passport. Check your connection and try again. → Couldn't add to your Air Time. Check your connection and try again. |
| `strings_calendarimport.xml` | `calendarimport_add_past` (plural) | Add %1$d past flight(s) to Passport → Add %1$d past flight(s) to Air Time |
| `strings_calendarimport.xml` | `calendarimport_done_added` (plural) | %1$d flight(s) added to your Passport → %1$d flight(s) added to your Air Time |
| `strings_passport.xml` | `passport_title` | Passport → Air Time |
| `strings_passport.xml` | `passport_heading_all` | Your passport → Your Air Time |
| `strings_passport.xml` | `passport_error_title` | Couldn't load your passport → Couldn't load your Air Time |
| `strings_passport.xml` | `passport_pro_title`, `passport_pro_body` | (no "Passport" in them) → **delete**, replaced by `airtime_pro_title` / `airtime_pro_body` |
| `strings_search.xml` | `search_past_title` | Add a past flight (for Passport) → Add a past flight (for Air Time) |
| `strings_search.xml` | `search_past_message` | "… They go straight into your Passport, without alerts." → "… They go straight into your Air Time, without alerts." |
| `strings_search.xml` | `search_past_add` | Add to Passport → Add to Air Time |
| `strings_search.xml` | `search_past_add_description` | Add %1$s from %2$s to %3$s to your Passport → Add %1$s from %2$s to %3$s to your Air Time |
| `strings_settings.xml` | `settings_sum_privacy` | Friends, family and Passport sharing → Friends, family and Air Time sharing |
| `strings_social.xml` | `social_share_passport_title` | Share my Passport with friends → Share my Air Time with friends |
| `strings_social.xml` | `social_compare_action` | Compare Passports → Compare Air Time |
| `strings_social.xml` | `social_compare_not_shared_title` | %1$s isn't sharing their Passport → %1$s isn't sharing their Air Time |
| `strings_social.xml` | `social_compare_not_shared_message` | %1$s can turn on "Share my Passport with friends" in Settings. Then you can compare. → %1$s can turn on "Share my Air Time with friends" in Settings. Then you can compare. |

No other Android resource (app, `wear`, manifest labels) contains the word in user-facing text.

iOS (`FlyTrack/Localizable.xcstrings`; the other four string catalogs do not contain the word):

| Old key (English) | New key (English) |
|---|---|
| Passport | Air Time |
| Passport view | **delete** (the picker is replaced by the year chips) |
| Your passport | Your Air Time |
| Your Passport | Your Air Time (one key now; both call sites use it) |
| My passport | My Air Time |
| Loading your passport… | Loading your Air Time… |
| Couldn't load your passport | Couldn't load your Air Time |
| Share my passport | Share my Air Time |
| Share your passport | Share your Air Time |
| My FlightNudge passport: %@ flights, %@ km. | My Air Time on FlightNudge: %@ flights, %@ km. |
| Past · for your Passport | Past · for your Air Time |
| In your Passport | In your Air Time |
| Added to Passport | Added to Air Time |
| Adding past flights to your Passport… | Adding past flights to your Air Time… |
| Add %lld past flights to Passport (plural) | Add %lld past flights to Air Time (one: "Add %lld past flight to Air Time") |
| %lld flights added to your Passport (plural) | %lld flights added to your Air Time (one: "%lld flight added to your Air Time") |
| See my Passport | See my Air Time |
| Remove from Passport | Remove from Air Time |
| Remove this flight from your Passport? | Remove this flight from your Air Time? |
| Removed from your Passport | Removed from your Air Time |
| Couldn't add to your Passport. Check your connection and try again. | Couldn't add to your Air Time. Check your connection and try again. |
| Add a past flight (for Passport) | Add a past flight (for Air Time) |
| Add to Passport | Add to Air Time |
| Friends, family and Passport sharing | Friends, family and Air Time sharing |
| Friends can compare Passports with me | Friends can compare Air Time with me |
| Compare Passports | Compare Air Time |
| Can't compare Passports | Can't compare Air Time |
| %@ doesn't share their Passport. | %@ doesn't share their Air Time. |
| When to leave, connection help, airport trends, terminal maps, planes near me, plane change alerts, your full Passport and email import. | When to leave, connection help, airport trends, terminal maps, planes near me, plane change alerts, your full Air Time history and email import. |

Swift call sites to update with the new keys: `PassportScreen.swift` (lines near 23, 26, 50, 64, 76, 174, 254,
268, 288, 441, 449, 533), `P3Screens.swift` (102, 174, 265), `CalendarImportScreens.swift` (194, 329, 381, 507,
526, 527, 602, 633, 691, 931, 962, 969, 973), `SettingsPages.swift` (142, 462: the row is removed),
`Screens.swift` (46: the toolbar button is removed; 493, 676), `FriendsScreen.swift` (224),
`PaywallScreen.swift` (69).

The line numbers above are hints from the time of writing; search for the old key text. The website already
says Air Time (only internal CSS class names keep the old word) and is not touched.

### 9.3 Guard test (both platforms, step 1)

- Android: a JVM unit test `AirTimeWordingTest` reads every `src/main/res/values*/strings*.xml` of the `app`
  module and of `../wear`, and fails when the text of any `<string>` or plural `<item>` matches
  `(?i)passport`. Comments and key names are ignored. It also fails when a folder `res/values-hi` exists in
  either module.
- iOS: `AirTimeTests.testNoPassportWording` loads the five `Localizable.xcstrings` files (`FlyTrack`,
  `FlightActivity`, `FlyTrackWidget`, `FlyTrackWatch`, `FlyTrackWatchComplication`) by path relative to
  `#filePath` (as `P3SearchSocialTests.swift` does) and fails when any key or any value matches `(?i)passport`,
  or when any entry has a localisation other than `en`. A second test, `testNoPassportInSwiftStrings`, reads
  every `.swift` file under `ios/FlyTrack` and fails when a string literal contains "passport"
  (case-insensitive) **and** a space or an upper-case letter (so `"my_passport"` and `"friend_passport"` pass,
  `"Share my passport"` and `"Passport"` fail).

---

## 10. Accessibility, text size, motion and states

### 10.1 Rules for every new surface

- **Targets**: at least 44 × 44 pt (iOS) / 48 × 48 dp (Android) for chips, card share buttons, the profile
  button, sort chips, the density toggle and row buttons.
- **Contrast**: text uses `ink` or `muted` on the surface tokens (AA). `faint` and `accentLine` are for glyphs
  and lines only. Monogram tiles keep white text at 4.5:1 or better (3.7). Status hues use their text variants.
- **Colour is never the only cue**: late / on time is always written in words; locked years have a lock glyph
  and a spoken label; the selected chip and tab expose the selected state.
- **Grouping**: each card field, each list row and each report card is one accessibility element with a full
  sentence (the labels are given per screen in sections 2 to 7). Decorative marks (monogram tiles, the plane
  glyph, perforations, flags, bars) are hidden from assistive tech; their meaning is in the labels.
- **Headings**: screen titles, "Flight log", group headers and card captions are marked as headings (iOS
  `.accessibilityAddTraits(.isHeader)`, Android `semantics { heading() }`).
- **Announcements**: after a chip change finishes loading, post one polite announcement with the scope and the
  flight count ("2025, 18 flights"). Nothing is announced while numbers roll.
- **Language**: English only (section 9); numbers, codes and years stay ASCII.
- **Right-to-left** is not supported by the apps today and is not added here.

### 10.2 Dynamic Type / font scale

- All text uses the type tokens (iOS text styles, Android `sp`). Big numerals use the existing scaled numeral
  fonts with a minimum scale factor (0.6) and never truncate a number: if it still does not fit, the unit moves
  to its own line.
- At accessibility sizes (iOS `isAccessibilitySize`, Android font scale ≥ 1.3): the summary field grid, the
  stats block and the globe sheet grid become one column; flight-log rows use the comfortable layout only and
  put the date on its own line; sort chips keep scrolling horizontally; the countries row wraps; report bars
  keep their height and their labels wrap above them.
- The bottom bar labels stay on one line (iOS: system behaviour, including the large-content viewer; Android:
  labels are capped at font scale 1.3 with `maxLines = 1`, and the content description carries the full name).
- Share images are drawn at fixed sizes and do not follow the text-size setting.

### 10.3 Reduce Motion (iOS) / animator duration scale 0 (Android)

| Motion | Normal | Reduced |
|---|---|---|
| Numbers on chip change (tab, route map, delay report, globe sheet) | rolling digits, 0.25 s | instant swap |
| Delay report opening count-up and growing bars | 0.4 s, once | final values at once |
| Map arcs and dots on chip change | cross-fade 0.25 s | instant swap |
| Globe opening camera move and re-centre (iOS) | 1.2 s / 0.6 s, once | camera set directly |
| Globe spinning by itself | never | never |
| Bottom bar show / hide (Android) | slide + fade 0.25 s | instant |
| Card first appearance | existing `riseIn` / fade | none |
| Skeleton shimmer | existing rule (30 fps, stops after 8 s) | static placeholder |
| Press feedback | scale 0.98 | none |

Haptics (through `FlyHaptics`): chip change and density toggle = selection tick; profile saved = success /
confirm. Nothing on scroll, number rolls, map gestures or sheet drags.

### 10.4 States per screen

| Screen | Loading | Empty | Error | Limited (free plan) |
|---|---|---|---|---|
| My flights | unchanged | 1.8 | unchanged | unchanged |
| Friends tab | list skeleton | 1.5 empty state | standard error block + "Try again" | n/a |
| Air Time tab | 2.10 skeletons | 2.10 (overview / year) | 2.10 (with / without cache) | Pro prompt 2.7, lock glyph on chips |
| Flight log | eight skeleton rows; footer spinner while paging | Air Time empty state, or "No flights match" for a query | first page: error block; next page: footer row with "Try again" | footer row "N older flights are in Pro" (3.6) |
| Route map | map frame with a skeleton, then sections | plain world + "Routes show up here after your first flight." | as Air Time tab | Pro prompt under the chips |
| Delay report | skeleton cards | "No delays to report" (5.3) | as Air Time tab | Pro prompt under the chips |
| Globe (iOS, step 9) | globe without routes, skeleton line in the sheet | plain globe, empty text in the sheet | sheet shows the error text + "Try again" | sheet shows one line with the text of `airtime_pro_title` |
| Edit profile | field filled from the cached profile at once | n/a | inline notice, text kept (7.1) | n/a |

Crew mode: every Pro prompt above is hidden (text-only variants stay where noted), as on the rest of the app.

---

## 11. Tests

### 11.1 Backend: `supabase/tests/sql/99z1_air_time.sql`

Run: `service postgresql start; su postgres -c "DB=flytrack_airtime bash scripts/test-sql.sh"` (the script
reads the database name from `DB`; use this name so runs on other branches do not collide), then
`cd supabase/functions && deno test -A`. Both must pass, and every existing SQL test must still pass unchanged
(`92_passport.sql`, `99s3_social.sql`, `99v1_calendar_logbook.sql`, `99x1_pro_tiers.sql`, `99y1_english_only.sql`).

Test users: a Pro user P with tracked and calendar legs across three years, a free user F with legs inside and
outside the last 12 months, a friend of P, and a user with nothing. Use the seed airports and dates relative to
today (`Asia/Kolkata`), as `99v1_calendar_logbook.sql` does.

| # | Case | Expected |
|---|---|---|
| S1 | Existing fields for P | identical to the values before the migration (flights, distance, airports, `delay`, `sources`, `longest`, `by_month`) |
| S2 | `long_haul` | a 4 159 km leg counts; a 3 999 km leg with 300 airborne minutes does not; a short-distance leg with 360 actual airborne minutes counts; a calendar leg of 4 000 km counts |
| S3 | `earth_laps` | 40 075 km → `1.0`; 60 112 km → `1.5`; no legs → `0` |
| S4 | `aircraft_top` | equals `aircraft[0]`; ties broken by model A→Z; null when no model is known |
| S5 | `delayed` threshold | arrival 14 min late → not delayed; 15 min → delayed; early arrival counts in `known` only; a leg without `act_arr` uses `flight_leg_history.arr_delay_min`; with neither it is not in `known`; calendar legs never in `known` |
| S6 | `delayed.pct`, `total_min`, `avg_delay_min` | 3 delayed (15, 45, 72) of 5 known → `pct 60`, `total_min 132`, `avg_delay_min 44`; `known = 0` → `pct null`, `avg_delay_min null`, `total_min 0`, `worst null` |
| S7 | `delayed.worst` | the 72-minute leg with its `flight_id`, route and date; tie → the earlier date |
| S8 | `airline_delay` | sorted by `total_min` desc then carrier; at most 5; `flights` counts known-delay legs of that carrier; a carrier with no delayed leg is absent |
| S9 | `routes` | DEL→BOM twice and BOM→DEL once give one entry `{dep: "BOM", arr: "DEL", n: 3}` with BOM's coordinates as `dep_*`; a leg with an unknown airport is absent; order `n` desc; `routes_total` = number of pairs; with 301 pairs the array has 300 entries and `routes_total = 301` |
| S10 | `years`, `locked_years` (Pro) | all years with legs, newest first, the same list whatever `p_year` is; `locked_years = []` |
| S11 | Free user | `my_passport(null)`: `scope "last12"`, `pro_limited true`, numbers only from the last 12 months, `years` still lists the old years, `locked_years` = every year except the current one; `my_passport(<old year>)`: `pro_limited true`, zero flights, `routes []` |
| S12 | `member_since` | the date of `profiles.created_at` |
| S13 | `friend_passport` | has none of: `long_haul`, `earth_laps`, `aircraft_top`, `delayed`, `avg_delay_min`, `airline_delay`, `routes`, `routes_total`, `years`, `locked_years`, `member_since`; its other fields are unchanged |
| S14 | `my_past_flights` basics | `total` = `my_passport` `flights` for `all` and for each year (Pro and free); tracked and calendar legs both present; a calendar leg that is the same flight as a tracked one appears once (as tracked) |
| S15 | Row fields | ids prefixed `t:` / `l:`; calendar row has `flight_id null`, `aircraft_*` null, `arr_delay_min null`; tracked row has model from `flights`, else from `aircraft` by registration; calendar row with a carrier gets the airline name from a `flights` row of that carrier |
| S16 | Sort keys | each of the seven keys returns the documented order; `date_desc` over legs in three different years returns the newest year first and `groups` in that same order; unknown airline / model / registration rows come last with `group ""`; `date_asc` is the reverse of `date_desc` |
| S17 | `groups` | counts sum to `total`; same order as the rows; identical on page 1 and page 2 |
| S18 | Paging | `p_limit 2, p_offset 0/2/4` returns disjoint rows in order; `has_more` false on the last page; limit 0 → 1, limit 1000 → 100, negative offset → 0 |
| S19 | Search | "6e1248", "6E 1248", "sin", "bengal", "indigo", "a321", "vt-iua" each find the row; "%" and "_" find nothing (no wildcard); a 60-character query is cut to 40; blank query = no filter |
| S20 | Free limit | `scope "last12"`, `pro_limited true`, `visible_from` = today − 12 months, `hidden` = number of older legs; for an old year: `rows []`, `total 0`, `hidden` = that year's legs |
| S21 | Errors and rights | `invalid_scope`, `invalid_year`, `invalid_sort` (`22023`); anon cannot execute; `not_authenticated` without a session; a user never sees another user's legs |
| S23 | Owner's manual lifetime Pro (`plan = 'pro'`, `pro_until is null`) | treated as Pro: `scope "all"`, `locked_years []`, `hidden 0` |

### 11.2 Apps: pure logic, identical cases on both platforms

iOS: `FlyTrackCoreTests/AirTimeTests.swift` (XCTest; it cannot be run locally, CI runs `swift test`, so
review the code carefully). Android: `app/src/test/kotlin/app/flytrack/feature/airtime/AirTimeTest.kt`,
`FlightLogTest.kt`, `AirlineMonogramTest.kt`, `feature/profile/InitialsTest.kt`, run with
`./gradlew :app:testDebugUnitTest :app:assembleDebug :wear:testDebugUnitTest` (the CI command).

Parsers (fixtures from 8.6):

| # | Input | Expected |
|---|---|---|
| P1 | `air_time.json` | `longHaul 11`, `earthLaps 4.9`, `aircraftTop ("A321neo", 16)`, `delayed (count 29, known 49, pct 59, totalMin 725)`, worst `AI 174 SFO→DEL 2024-02-23, 72`, `avgDelayMin 25`, three `airlineDelay` rows in order `6E, AI, EK`, two routes, `routesTotal 24`, `years [2026, 2025, 2024, 2023]`, `lockedYears []`, `memberSince 2025-03-14`; every old field parses as before |
| P2 | the same JSON with all new fields removed | defaults from 8.2: `longHaul 0`, `earthLaps` from the local helper (4.9), `aircraftTop` = first aircraft, `delayed (0, 0, nil, 0, nil)`, `avgDelayMin nil`, empty `airlineDelay` and `routes`, `years [2026]`, `lockedYears []`, `memberSince nil` |
| P3 | a route with `"arr_lat": null`, and one with a string coordinate | both dropped; the valid ones are kept |
| P4 | `past_flights.json` | `total 53`, `hasMore true`, four groups, two rows; row 1 tracked with `flightId`, model, registration, `arrDelayMin 22`; row 2 calendar with `carrier nil`, `logbookId` set |
| P5 | `past_flights.json` with `"pro_limited": true, "hidden": 12, "visible_from": "2025-12-01", "scope": "last12"` | parsed as such |
| P6 | an unknown `scope` or `sort`, missing `groups` | `scope` falls back to `last12`, `sort` to `date_desc`, `groups` to empty |

Formatters:

| # | Call | Expected (English) |
|---|---|---|
| F1 | `airTimeText(16740)` | "11d 15h" |
| F2 | `airTimeText(1284)` | "21h 24m" |
| F3 | `airTimeText(45)`, `(0)`, `(59)` | "45m", "0m", "59m" |
| F4 | `airTimeText(60)`, `(1440)`, `(1439)` | "1h 0m", "1d 0h", "23h 59m" |
| F5 | `lostTimeText(52)`, `(59)` | "52 min", "59 min" |
| F6 | `lostTimeText(60)`, `(89)`, `(90)`, `(725)` | "1 h", "1 h", "2 h", "12 h" |
| F7 | `durationText(72)`, `(120)`, `(29)`, `(0)` | "1 h 12 min", "2 h", "29 min", "0 min" |
| F8 | `lostSharePercent(725, 16740)`, `(10, 16740)`, `(100, 0)`, `(500, 400)` | 4, 0 (text "less than 1%"), 0, 100 |
| F9 | `earthLapsText(4.9)`, `(0.04)` | "4.9"; the sub-line is hidden below 0.1 |
| F10 | `barFraction(310, 310)`, `(185, 310)`, `(5, 0)` | 1.0, 0.5968 (±0.0001), 0.0 |
| F11 | `flagEmoji("IN")`, `("us")`, `("U1")`, `("IND")`, `("")` | "🇮🇳" (U+1F1EE U+1F1F3), "🇺🇸" (input is upper-cased first), nil, nil, nil |
| F12 (step 10) | `projectEquirect(0, 0, 360, 180)`, `(90, -180, 360, 180)`, `(-90, 180, 360, 180)`, `(28.5665, 77.1031, 1080, 540)` | (180, 90), (0, 0), (360, 180), (771.309, 184.301) ±0.001 |

Chips, sort and sections:

| # | Input | Expected |
|---|---|---|
| C1 | `airTimeChips([2026, 2025, 2024, 2023], [], isPro: true)` | `[all, 2026, 2025, 2024, 2023]`, none locked |
| C2 | `airTimeChips([2026, 2025, 2024], [2025, 2024], isPro: false)` | `[last12, 2026, 2025 locked, 2024 locked]` |
| C3 | `airTimeChips([], [], isPro: false)` and `([2026, 2026], [], true)` | `[last12]`; `[all, 2026]` |
| C4 | `nextSort(date_desc, date)`, `(date_asc, date)`, `(from, date)`, `(date_desc, airline)`, `(airline, airline)` | `date_asc`, `date_desc`, `date_desc`, `airline`, `airline` |
| C5 | `flightLogSections` with row groups `2026, 2026, 2025` and `groups {2026: 8, 2025: 18}` | two sections, keys `2026` (2 rows, count 8) and `2025` (1 row, count 18) |
| C6 | `flightLogSections` with a row group missing from `groups`, and with an empty-string group | the count is the number of rows seen; the empty key becomes the "Not known" section |
| C7 | selected year 2023, then `years` becomes `[2026, 2025]` | selection falls back to the overview chip |
| C8 | `routeArcs` for BLR (13.1979, 77.7063) – DEL (28.5665, 77.1031) | one line of 49 points, first = BLR, last = DEL |
| C9 | `routeArcs` for NRT (35.7647, 140.3864) – LAX (33.9425, −118.4081) | two lines whose point counts sum to 49; no segment spans more than 180° of longitude |

Monogram (section 3.7):

| # | Code | Expected colour |
|---|---|---|
| M1 | `6E`, `AI`, `EK`, `B6` | `#1F2F86`, `#B01E2C`, `#B01226`, `#003876` (curated) |
| M2 | `6e` | `#1F2F86` (upper-cased first) |
| M3 | `ZZ` | FNV-1a `924325685`, index 5 → `#375A5A` |
| M4 | `9W` | `1795108441`, index 1 → `#3F5E8C` |
| M5 | `G8` | `382763450`, index 2 → `#2E6474` |
| M6 | `XY` | `2014576730`, index 2 → `#2E6474` |
| M7 | `A1` | `2614480967`, index 11 → `#4A5563` |
| M8 | `""`, `"6"`, `"ABC"`, `"é1"`, nil | nil (generic tile) |
| M9 | every colour in the curated table and the fallback palette | contrast with `#FFFFFF` ≥ 4.5 (WCAG relative luminance), computed in the test |

Profile (section 7):

| # | Input | `cleanDisplayName` | `initials` |
|---|---|---|---|
| I1 | "Panshul Bharadwaj" | same | "PB" |
| I2 | "  asha  " | "asha" | "A" |
| I3 | "Mary Jane Watson" | same | "MW" |
| I4 | "" and "   " | "" (stored as null) | nil |
| I5 | "e\u{301}mile zola" (e + combining acute accent) | same | "E\u{301}Z" (the accent stays with its letter: one user-perceived character per word) |
| I6 | "A\u{202E}B  C" | "AB C" | "AC" |
| I7 | "émile zola" | same | "ÉZ" |
| I8 | a 41-character name | invalid (too long); a 40-character name is valid | first grapheme(s) as usual |

Wording and wiring:

| # | Test |
|---|---|
| W1 | the guard test of 9.3 |
| W2 | Android: every key of section 9.1 for the built steps exists in `res/values` with the English text given (spot-checked by the wording test for at least `passport_title` = "Air Time"); plurals have `one` and `other` |
| W3 | iOS: every plural key of section 9.1 for the built steps exists in `Localizable.xcstrings` with `one` and `other` variations in `en` (test reads the catalog) |
| W4 | Android view-model tests: `AirTimeViewModel` (chip change uses the cache then refreshes; error with and without cache; removal of a calendar leg invalidates the cache), `FlightLogViewModel` (query debounce resets paging; sort change resets paging; next page appends; `hidden` row shown only when limited), `EditProfileViewModel` (Save disabled when unchanged; failure keeps the text) with the existing fakes |
| W5 | iOS: the same behaviours in the core store / model types, driven by fake repositories |
| W6 | Android `RouteMapStyleTest` (layer order, palette per theme, no remote URL in the style JSON) |
| W7 | Android `ScreenPreviewTest`: add previews for the Air Time tab, Flight log (both densities), Route map (static content), Delay report and Edit profile, light and dark |
| W8 | Existing tests updated, not deleted: flights list tests that asserted the "Friends' flights" section now assert it on the Friends tab model |

### 11.3 Manual checks (each app builder, on a device or simulator where available)

1. Three tabs and the round Search button are visible; Search opens Add flight from each tab; pushed screens
   hide the bar.
2. The profile menu shows the name, Edit profile, Manage friends, Settings, Planes near me; each opens the
   right screen. Every entry of table 1.6 is reachable.
3. Air Time: chips match the server's years; numbers roll on change; All time / each year agree with
   `my_passport` for a Pro and a free account; a locked year shows the Pro prompt.
4. Flight log: each sort, search, both densities, paging past 50 rows, removing a calendar leg.
5. Route map: arcs and dots per year, flags, the since line; the share image opens in the share sheet.
6. Delay report: the three cards; share image.
7. Globe (iOS, only if step 9 was built): sheet detents, close, toggle.
8. Edit profile: the initials change on every tab after Save.
9. VoiceOver / TalkBack pass on the six new screens; largest text size; Reduce Motion / animator scale 0;
   dark and light.
10. No "Passport" anywhere in the UI, share images or share text.

---

## 12. Acceptance checklist and decisions

### 12.1 Checklist (each builder ticks their part)

- [ ] Backend: every item of section 13 done; migration 42 applies after 41 on a fresh database; all SQL and
      Deno tests pass; no existing field changed; `friend_passport` unchanged; migrations 01 to 41 untouched.
- [ ] Apps: step 1 (rename + guard test) done first; no user-facing "Passport".
- [ ] Apps: English only: no `values-hi`, no non-`en` catalog entries.
- [ ] Apps: shell as in section 1; nothing from table 1.6 lost.
- [ ] Apps: MVP steps 1 to 8 done: Air Time tab, Flight log (search + sort), Delay report, Route map (flat)
      with flags, Edit profile, the summary card share image.
- [ ] Apps: every test case of 11.2 that belongs to a built step is present with its id in a comment.
- [ ] Apps: every string of section 9 for the built steps exists under its key with the English text given.
- [ ] Apps: Reduce Motion / animator scale 0 turns off rolling numbers and growing bars.
- [ ] Apps: no new dependency; no gold or champagne; no passport imagery; nothing copied from the recording.
- [ ] Apps: no control for a step that was not built.
- [ ] Android: `./gradlew :app:testDebugUnitTest :app:assembleDebug :wear:testDebugUnitTest` passes.
- [ ] iOS: code re-read against the checklist at the end of 0.1 (CI compiles it).
- [ ] Each builder's summary lists: steps finished, steps not started, and anything they read conservatively.

### 12.2 Decisions on the earlier open issues

| # | Issue | Decision |
|---|---|---|
| O1 | Website and store text | The website already says Air Time (done on `main`). Store text is not part of this pass |
| O2 | Distances are in km only | Kept. No miles setting in this pass |
| O3 | Globe on Android | **Owner: no.** Android shows the flat Route map (section 4) and has no separate world view. iOS gets the MapKit globe after the MVP line (section 6) |
| O4 | "Now", the current year and the 12-month cut use `Asia/Kolkata` on the server | Kept, because the live functions (migration 38) use it and the numbers must agree with them. A user far west of India can see the year change a few hours early. Moving to the user's own time zone is a later, separate change |
| O5 | Two delay definitions: "Departed on time" (departure, existing highlight) and the Delay report (arrival, 15 minutes) | Both kept, each labelled in words. The existing `delay` object is a live wire format and is not changed |
| O6 | Monogram colours | Shipped as specified in 3.7: plain colours, two letters, no logos. The table lives in one file per platform and can be swapped without other changes |
| O7 | Friends' flights | **Owner: they move to the Friends tab** (1.5) and leave the My flights list |
| O8 | What the My flights share button shares | The hero flight (1.4). It is built after the MVP line (step 12); until then My flights and Friends have no share button |
| O9 | Migration 41 | It is `…041_english_only.sql` and is already on this branch and live. Migration 42 runs after it. There is no `profiles.country` |
| O10 | iOS land outline for the route map share image | Bundled as `FlyTrack/Resources/land-110m.json`, only when step 10 is built |
| O11 | The iOS search-role tab that never becomes selected | Built with the selection-binding form of 1.2. The fallback described there is used only if the first form fails on a device |
| O12 | Promotion banner | **Out of scope** (1.9, 8.5) |
| O13 | iOS cannot be compiled locally | CI compiles and tests it on every pull request; the iOS builder follows the conservative-Swift rules of 0.1 |
| O14 | `aircraft_top` and the `aircraft` list count only the model stored on the flight; Flight log rows also fall back to the model looked up by registration | Kept (the `aircraft` list is a live wire format). The "Most-flown plane" card can therefore count slightly fewer flights than the Flight log's Plane groups |
| O15 | A free user's year chip carries the lock for every year except the current one, even when most of that year is inside the last 12 months | Kept: it matches the server's `pro_limited`, and the Pro prompt explains it |

---

## 13. Backend to-do (migration 42 and its tests)

The draft `supabase/migrations/20261202000042_air_time.sql` was checked against section 8 on a local database.
It applies cleanly after 41 and every existing SQL test still passes. Its `passport_core` additions,
`air_time_legs`, the search, the groups, paging, the free 12-month rule and the grants match section 8. The
work left, in order:

| # | Change | Why |
|---|---|---|
| B1 | **Fix the `date_desc` order in `my_past_flights`.** Today the `row_number()` ordering sorts the group key (`grp`, the year) ascending before `flight_date desc`, so `date_desc` returns the oldest year first (checked: 2023, 2024, 2025, 2026 with dates descending only inside each year). Required: `date_desc` = `flight_date desc, id`; `date_asc` = the exact reverse; groups for both in row order (newest year first for `date_desc`). The other five sorts are correct and stay: key ascending (nulls and empty last), then group, then `flight_date desc`, then id | Section 8.3; the Flight log's default sort |
| B2 | **Remove the promotion banner:** delete `promo_banner()`, `is_json_text()`, the `app_config_promo_banner_check` constraint, their grants and the banner lines of the header comment | Out of scope (1.9); it also leaves the migration as `create or replace` plus grants only, so it can be re-run safely |
| B3 | **Airline name lookup in `my_past_flights` (`names` CTE).** Today it sorts every `public.flights` row of a carrier by date to find the newest name; on the live table that can read a very large number of rows per carrier. Change it to: the newest non-null `airline_name` among **the caller's own legs** of that carrier; only when there is none, one non-null `airline_name` of any `public.flights` row with that carrier, taken in the order of the existing index `flights_unique_leg (carrier_iata, flight_number, flight_date, dep_iata)` with `limit 1` (no sort over the whole carrier). Section 8.3 describes this rule | Performance target of 8.8 |
| B4 | **Header comment:** it says migration 41 is "another branch" and mentions `profiles.country`. Migration 41 is `english_only` and is live; there is no country column. Correct the comment | Accuracy |
| B5 | **Write `supabase/tests/sql/99z1_air_time.sql`** with cases S1 to S21 and S23 of 11.1 (S22 is dropped with the banner). Use its own users (ids that no other test uses), dates relative to today in `Asia/Kolkata` as `99v1_calendar_logbook.sql` does, and leave no helper functions behind that clash with other tests. S16 must check `date_desc` across several years (B1) | No test exists yet |
| B6 | **Check the speed** once with about 2 000 legs for one user (`explain analyze` of `my_passport(null)` and of `my_past_flights` with and without a query) and note the timings in the summary. Add no index unless the plan shows the need | 8.8 |
| B7 | Run `service postgresql start; su postgres -c "DB=flytrack_airtime bash scripts/test-sql.sh"` and `cd supabase/functions && deno test -A`. Both must pass with every existing test file unchanged | 11.1 |

Things that were checked and need **no** change: `my_past_flights` uses `is_pro(auth.uid())` and `my_passport`
uses `current_user_is_pro()`; they are the same test. `flight_leg_history` has one row per flight, so the join
cannot duplicate legs. `profiles.display_name` is already updatable by its owner (column grant, own-row
policy, at most 80 characters), so Edit profile needs no SQL. `scripts/test-sql.sh` already lists migration 42
after 41.

If the backend builder changes any name, type or meaning that section 8 states, the builder must say so at
the top of their summary, because the app builders work from section 8 at the same time.
