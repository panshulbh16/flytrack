# FlightNudge UI pass: "lively + premium" spec (binding)

> **English only since 2026-12-01: Hindi/Hinglish removed; ignore Hindi columns below.** FlightNudge is a worldwide flight tracker and ships in English for now. Alerts are always English (`profiles.alert_language` is kept for old builds and is always `en`, migration `20261202000041_english_only.sql`). `values-hi`, the iOS `hi` localizations, the alert-language setting and `scripts/check-android-translations.py` no longer exist.

Status: binding for the two parallel builders (iOS, Android). Branch `feat/ui-lively`.
Inputs: owner screenshots 14-17, the four audit lenses (visual, UX, motion, premium) and the owner follow-up.

Owner voice, in priority order:

1. **"champagne nahi"**: no gold, champagne, brass or beige-gold anywhere (tokens, gradients, icons, illustrations). Also no celebration effects: no confetti, no bouncy springs, no looping decorative illustration.
2. Make it feel **premium and calm, like a luxury travel app**. The inspiration is the *qualities* of Flighty's UI (big confident numerals, one hero card per flight, phase-aware emphasis, beautiful route line, generous spacing). It must be an **original** design: do not copy Flighty's layouts, colours, icons, wording or assets.
3. Move **away from deep green**. The new palette is "Midnight & Pearl" (section 2).
4. **Settings** split into subcategories.
5. **Baggage belt** shown big as soon as the flight lands.
6. **Collapsible timeline tree** and the **check-in day bug**.

Everything must stay fast and accessible (Dynamic Type, VoiceOver/TalkBack, AA contrast). Reduce Motion (iOS) and an animator duration scale of 0 (Android) must give the instant or cross-fade fallback. Every new string needs English and Hindi. No new third-party dependencies.

---

## 0. Ownership, order of work, what not to touch

### 0.1 Builders

| Builder | Owns | Must not edit |
|---|---|---|
| iOS | `ios/**` (FlyTrack, FlyTrackCore + tests, FlightActivity, FlyTrackWidget, Assets.xcassets, Localizable.xcstrings files) | `android/**`, `supabase/**`, `docs/**` |
| Android | `android/**` (app; `wear` only for colour tokens, see 2.6) | `ios/**`, `supabase/**`, `docs/**` |

Both builders implement the **same pure logic** (sections 3-7) with the **same test cases** (section 9). If a builder finds a contradiction in this spec, they follow the spec text that is the more conservative choice and list it under open issues. They do not invent new behaviour.

### 0.2 Order of work (each step should compile and pass tests before the next)

1. Pure logic and tests: `MilestoneTime` (day label), `timelineTree`, `arrivalMoment`, section dedup and hero pick, `detailSectionOrder`, `AlertGroup.journey`, settings summaries.
2. Palette and type tokens (section 2). This is a global swap, done in one commit-sized step.
3. Timeline tree UI.
4. Home: hero and compact list.
5. Arrival / belt hero (home, detail, Live Activity).
6. Settings IA.
7. Detail reorder and "Your trip" card.
8. Motion polish (section 8), empty state, calendar no-results.

If time runs short, cut from the bottom of this list. Steps 1-6 are must-haves.

### 0.3 Do NOT change

- Backend (`supabase/**`), wire formats, parsers (`parseFlightTimeline`, `IntelParsers.kt`), RPC names, push payloads, notification channels.
- The Live Activity end rule (`ContentState.isDone`) and the server's `liveActivityDone`. They must stay in sync, and the server is out of scope (see open issue O1).
- Feature behaviour: every existing setting, toggle, link and action must still be reachable (section 7 maps every one). Crew mode keeps hiding Pro offers and check-in/boarding content.
- Fonts: superseded by `docs/UI_FRIENDLY_PASS.md` section 1: system font only, no bundled or downloadable fonts, no italic.
- Watch app logic, Share extension, Gmail and calendar import logic.
- Do not rename public core types beyond what this spec lists. When an enum case is added (`FlightStatusTone.landed`), update every `switch` / `when`.

---

## 1. Design direction in one paragraph

Warm ivory paper in light mode and deep midnight in dark mode. Midnight navy ink. A pearl-silver accent used for marks, rules, progress and icons only, never for small text. Status is told by calm, muted hues (sage, amber, rose, dusk blue) at low-alpha tints with full-strength text. One rich **hero card** per screen carries a big tabular numeral (countdown, gate, or belt) and an arcing route line. Everything else is a compact, hairline-separated row. Motion is short, eased and purposeful: rolling digits, one live pulse, an expanding tree, and a single belt reveal. Nothing loops for decoration and nothing bounces.

---

## 2. Visual system (tokens)

### 2.1 Colour: "Midnight & Pearl"

Contrast was computed with WCAG 2.x relative luminance. "Text OK" means at least 4.5:1 on every surface listed.

| Role | iOS `FlyColor.` | Android role | Light | Dark | Notes |
|---|---|---|---|---|---|
| Background | `paper` | `background`, `surface` | `#F7F4EE` | `#0E1117` | warm ivory / midnight |
| Surface (cards) | `paperRaised` | `surfaceContainerLow`, `surfaceContainerLowest`=`#FFFFFF`/`#0E1117` | `#FFFFFF` | `#171B23` | |
| Surface 2 (insets, sunken rows, skeleton) | **new** `paperSunken` | `surfaceContainer` | `#FBF9F5` | `#1F2430` | |
| Surface high (pressed rows, chips) | **new** `highlight` | `surfaceContainerHigh`, `surfaceVariant`, `secondaryContainer` | `#D9DCE1` | `#3A404C` | pearl highlight; selected rows, progress track |
| Hairline (decorative) | `outlineVariant` | `outlineVariant` | `#E4E6EA` | `#2A303C` | |
| Visible border (≥3:1) | `outline` | `outline` | `#7F8794` (3.3-3.6:1) | `#666E7C` (3.0-3.7:1) | "Estimated" chip, timeline hollow dots, switch tracks |
| Primary text | `ink` | `onBackground`, `onSurface`, `primary` (light), `onPrimaryContainer` | `#1C2433` (14.2:1) | `#F2EEE6` (16.3:1) | midnight / ivory |
| Secondary text | `muted` | `onSurfaceVariant`, `secondary` | `#5B6472` (5.5:1) | `#A7ADB8` (8.4:1) | Text OK |
| Tertiary (non-text only) | **new** `faint` | (derived) | `#8A909A` | `#6E7583` | icons, disabled glyphs. **Not text** (2.9:1) |
| Accent line (silver) | `accentLine` | `tertiary` | `#8E96A3` | `#B4BAC4` | brand marks, route arc, rules, progress fill. **Not small text in light** (2.7:1) |
| Accent pressed | (inline) | | `#737B88` | `#C9CED6` | |
| Small accent text (captions) | `accent` | `LocalAccentText` | `#5B6472` | `#B4BAC4` | Uppercase captions were terracotta. They are now slate with 1.2 pt tracking |
| Primary button fill | `primary` | `primary` | `#1C2433` | `#E6E8EC` | |
| On primary | `paper` (already the convention) | `onPrimary` | `#F7F4EE` | `#1C2433` | 14.2:1 / 12.7:1 |
| Links / interactive text | `primary` | `primary` | `#1C2433` | `#E6E8EC` | underline-free; use weight 600 |
| Error | `cancelled` text token | `error`, `errorContainer` | see status rose | | |
| Scrim | | `scrim` | `#0E1117` @ 40% | `#000000` @ 60% | |
| Inverse surface | | `inverseSurface` / `inverseOnSurface` | `#1C2433` / `#F2EEE6` | `#F2EEE6` / `#1C2433` | snackbars |

**Status hues.** Fills and dots use the base hue. Text uses the per-theme text variant. A pill is the hue at 14% (light) or 16% (dark) over the surface; the solid values are precomputed below.

| Tone | Base hue (dot, rule, icon) | Light text | Light pill fill | Dark text | Dark pill fill | Text on pill L / D |
|---|---|---|---|---|---|---|
| on time / scheduled (`onTime`) | `#5E8C76` | `#46725E` | `#E8EFEC` | `#7FB39A` | `#222D30` | 4.7 / 5.9 |
| delayed | `#C08A3E` | `#855B22` | `#F6EFE4` | `#D9A65E` | `#322D27` | 5.2 / 6.2 |
| cancelled / diverted | `#B4545A` | `#A0464C` | `#F4E7E8` | `#D9848A` | `#30242C` | 5.0 / 5.4 |
| active: check-in open, boarding, in air (`active`) | `#4A6FA5` | `#40639A` | `#E6EBF2` | `#8AA8D6` | `#1F2838` | 5.1 / 6.1 |
| **landed / arrived (new `landed`)** | `#1C2433` / `#E6E8EC` | `#1C2433` | `#D9DCE1` | `#E6E8EC` | `#3A404C` | 11.3 / 8.5 |
| estimated (outline style) | `outline` | `muted` | clear + 1 pt `outline` | `muted` | clear | |

Core change, both platforms: add a `landed` case to `FlightStatusTone` (`LANDED` on Android). In `cardTone()` / the Kotlin mapper, return `landed` when `phase == .landed` and the flight was neither cancelled nor diverted, **after** the existing in-air logic. Update the tone tests: a landed flight's tone is now `landed`, not `onTime`/`delayed`. Status *words* keep telling lateness ("Landed 12 min late"), so colour is never the only cue.

**Map palette** (iOS `FlyColor.map*`, Android `FlightMapStyle` / `MapPalette`, and update `FlightMapStyleTest` expectations):
ocean `#E9EBEF` / `#141821`; land `#C9CED6` / `#2A303C`; graticule `#DDE0E5` / `#1F2430`; route `#1C2433` / `#E6E8EC` (solid flown, dashed remaining); airport dot fill `#FFFFFF` / `#0E1117` with a `#8E96A3` / `#B4BAC4` ring; plane `#1C2433` / `#F2EEE6`.

**Remove every old brand colour.** After the swap, this grep must return nothing in `ios/` or `android/` (the builder runs it on their own tree):

```
grep -rniE "244735|182E25|1F3A2F|C86842|DF754E|A34E2E|E88A62|A0B99F|F6F5EF|FBFAF5|D9DFC8|FBF3EA|5A6C5A|8B422A" ios android \
  --include=*.swift --include=*.kt --include=*.xml --include=*.json
```

Places that hold colours outside the theme files (from the audit; each builder covers its own):

- iOS: `Theme.swift`; `Assets.xcassets/AccentColor.colorset` (→ `#1C2433` light / `#E6E8EC` dark); `LaunchBackground.colorset` (→ `#F7F4EE` / `#0E1117`); `PassportScreen.swift` share-card palette; `FlyTrackWidget.swift` `statusColor`; `FlightActivity/FlightLiveActivity.swift` (add `.activityBackgroundTint(Color(#0E1117).opacity(0.92))` and `.activitySystemActionForegroundColor(Color(#F2EEE6))`, with ivory/pearl text in both appearances); Motion.swift default `pulsingHalo(color:)` (→ the active hue `#4A6FA5`).
- Android: `ui/theme/Color.kt` (both schemes, `Light/DarkStatusColors`, `Light/DarkAccentText`); `res/values/colors.xml` (`paper` → `#F7F4EE`, `night` → `#0E1117`; rename `forest` → `midnight` = `#1C2433` and update `AndroidManifest.xml` notification colour and `mipmap-anydpi-v26/ic_launcher.xml` background); `feature/widget/NextFlightWidget.kt` `WidgetColors`; `feature/live/LiveFlightNotifier.kt` SAGE/TERRACOTTA (→ active `#4A6FA5`, landed `#1C2433`); `feature/map/FlightMapStyle.kt` + test; `feature/passport/YearInReviewCard.kt`; `android/wear/.../WearColors.kt` and `WatchFlight.kt` (colour constants only).

Map the brand illustrations and the launcher foreground to midnight/pearl as well. If the launcher foreground vector hard-codes the terracotta, change only its `fillColor` values.

### 2.2 Type scale

**Superseded by `docs/UI_FRIENDLY_PASS.md` section 1 (owner: "Don't keep confusing fonts").** Both apps use only the platform system font: SF Pro through `Font.TextStyle` with Dynamic Type on iOS, and the default system sans (Roboto) through `MaterialTheme.typography` in `sp` on Android. Instrument Serif and DM Sans are removed, with no bundled font files, no `UIAppFonts` and no downloadable Google Fonts. There is no italic. Hierarchy comes from size and weight only. Section captions are sentence case with no letter-spacing. Times and counters always use tabular digits (iOS `.monospacedDigit()`, Android `fontFeatureSettings = "tnum"`).

| Token | iOS | Android (`Type.kt`) | Use |
|---|---|---|---|
| display | `.largeTitle.weight(.bold)` (system nav bar large title) | `displaySmall` 34/40 Bold | screen titles ("My flights", "Settings") |
| title1 | `.title.weight(.bold)` | `headlineMedium` 28/34 Bold | hero route "Bengaluru → Bareilly" |
| title2 | `.title2.weight(.semibold)` | `headlineSmall` 22/28 SemiBold | detail header route, empty-state headline |
| title3 | `.title3.weight(.semibold)` | `titleLarge` 20/26 SemiBold | card titles |
| statusWord | `.title3.weight(.semibold)` | `statusWord` 22/28 SemiBold | "Delayed", "On time" (was italic serif) |
| headline | `.headline` | `titleMedium` 17/24 SemiBold | row titles, group headers |
| body | `.body` | `bodyLarge` 16/24 | |
| callout | `.callout` | `bodyMedium` 15/22 | summaries |
| footnote | `.footnote` | `bodySmall` 13/18 | secondary lines |
| caption | `.footnote.weight(.semibold)`, sentence case, slate | `labelMedium` 13/18 SemiBold | section captions |
| numeralHero | `.numeralFont(64, weight: .bold)` (`@ScaledMetric` relative to `.largeTitle`) + `.minimumScaleFactor(0.6)` | 64sp Bold, `tnum` | countdown, gate |
| numeralBelt | `.numeralFont(88, weight: .bold)` + `minimumScaleFactor(0.5)` | 88sp Bold, `tnum` | "Belt 7" |
| numeralL | `.numeralFont(30)` | 30sp SemiBold | hero dep/arr times |
| numeralM | `.numeralFont(20)` | 20sp SemiBold | list row time |

iOS nav bar: `FlyTrackApp.styleNavigationBars` sets only the `ink` foreground colour, so the system bold large title and semibold inline title are used, with Dynamic Type.
Android: the `FlyTrackTopBar` large variant uses `displaySmall` (system sans, bold) for the "My flights" and "Settings" top-level titles.

### 2.3 Shape, spacing, elevation, materials

- Radii: hero card 20; card 14; list row group 14 (rows inside are square, separated by hairlines); chip 8; pill and button capsule; settings icon tile 8 (28 pt iOS / 36 dp Android tile with a 18 pt/20 dp glyph).
- Spacing on a 4-pt grid: screen gutter 16 (20 on widths of 400 pt and up); card padding 16, hero 20; gap between cards and sections 16; gap between groups with captions 24.
- Elevation, light: hero `shadow(color: #1C2433 @ 8%, radius: 18, y: 8)`; cards `#1C2433 @ 4%, radius 8, y 2` plus a 1 pt `outlineVariant` hairline. Dark: **no shadows**; surfaces step up (`paper` → `paperRaised` → `paperSunken`) plus a 1 pt `outlineVariant` hairline. On Android use `Modifier.shadow(elevation = 8.dp / 2.dp, ambientColor/spotColor = midnight @ 8%)` in light only.
- **One card style.** Delete `intelCard()` (iOS `IntelScreens.swift`) and use `flyCard()` everywhere. `flyCard` now uses radius 14, hairline and the light shadow. Add `heroCard(tint:)` with radius 20, padding 20 and the hero shadow. Android: one `FlyCard` composable in `ui/components/Primitives.kt` (and `FlyHeroCard`). `BlockFrame` / `Section` in intel and detail use it.
- Captions: one style. Merge `IntelCaption` into `FlyCaption` (sentence case, slate, footnote semibold, no letter-spacing; see `UI_FRIENDLY_PASS.md` 1.1).
- Materials: keep the system's iOS 26 Liquid Glass for nav bars, toolbars and sheets. Do **not** put glass or blur on cards (cost and legibility). Sheets use the `paperRaised` background.
- Hero phase tint (static, decorative): the hero card fill is `paperRaised` blended with the tone's base hue at **5%** for `active` and `delayed`, and is `highlight` at 50% for `landed`. Upcoming stays plain. Add a 3 pt leading rule in the tone's base hue for `active`, `delayed` and `cancelled`. The status word stays as the non-colour cue.

### 2.4 Icons

- iOS: SF Symbols only. Android: the existing `res/drawable/ic_*`. Add new vector drawables only if needed (e.g. `ic_chevron_down` can be `ic_expand_more` rotated).
- Timeline groups: before = `checkmark.seal` / `ic_ticket`; departure = `door.left.hand.open` / `ic_gate`; air = `airplane` / `ic_takeoff`; arrival = `suitcase.rolling` / `ic_baggage`; cancelled = `xmark.octagon` / `ic_warning`.

---

## 3. Shared rule: times on another day (bug fix)

### 3.1 Rule

Each milestone time is read in the zone of the airport where it happens (arrival-side keys use `arrTz`, everything else uses `depTz`, as today). **When that local date differs from the flight's departure date (`flight.flightDate`, the timetable date at the departure airport), the time shows its date.** A note inside a row (e.g. check-in closes) also shows its date when the note's local date differs from **its row's** local date. Otherwise "Closes 09:20" under "Thu, 10 Dec · 10:20" would read as 10 Dec.

Display format (UI-side, locale-aware): `"{EEE, d MMM} · {HH:mm}"`. In English that is `Thu, 10 Dec · 10:20`. In Hindi the weekday and month come from the locale (`गुरु, 10 दिस॰ · 10:20`); clock times stay ASCII `HH:mm` as today.
A relative phrase ("in 9 days", "tomorrow") is used **only in group summaries and the hero**, never in rows.
Remove Android's `+N` / `−N` day-offset badges (`intel_timeline_day_offset`, `intel_timeline_day_offset_before`, in both locales).

### 3.2 Shared type

iOS, `FlyTrackCore/TimeFormat.swift`:

```swift
public struct MilestoneTime: Hashable, Sendable {
    public var instant: Date
    public var time: String      // "10:20", ASCII, zone of the airport
    public var date: LocalDate   // local date at that airport
    public var dayOffset: Int    // date - reference date, in calendar days
    public var showsDate: Bool { dayOffset != 0 }
}
public func milestoneTime(_ instant: Date, tz: String?, reference: LocalDate) -> MilestoneTime
```

Android, new `core/time/MilestoneTime.kt`, with the same shape (`instant: Instant`, `time`, `date: kotlinx.datetime.LocalDate`, `dayOffset`, `showsDate`) and `fun milestoneTime(instant: Instant, tz: String?, reference: LocalDate): MilestoneTime`.

Wire-in:

- iOS `TimelineRow.time` becomes `MilestoneTime?` (keep `expected`). `TimelineNote.checkinCloses(time: String)` becomes `.checkinCloses(MilestoneTime)`, with `reference` = the row's date (or the departure date if the row has no time). `timelineRows` passes `reference: flight.flightDate`.
- Android `TimelineRowUiModel`: replace `time: String?` + `dayOffset: Int` with `time: MilestoneTime?`. `TimelineFact.CheckinCloses(time: String)` becomes `CheckinCloses(time: MilestoneTime)` with the same reference rule. `toTimelineUi` keeps its signature.
- UI formatting helper per platform: `MilestoneTime.label(locale)` returns `time` or `"{weekdayDayMonth(date, locale)} · {time}"`. Spoken form for VoiceOver/TalkBack: full date `"Thursday 10 December, 10:20"` (pattern `EEEE d MMMM`, locale-aware) when `showsDate`, else just the time.

### 3.3 Test cases (identical on both platforms; section 9 has the fixtures)

| # | Input | Expected |
|---|---|---|
| D1 | check-in opens `2026-12-10T04:50Z`, tz `Asia/Kolkata`, reference `2026-12-12` | time `10:20`, date `2026-12-10`, dayOffset `-2`, showsDate, en label `Thu, 10 Dec · 10:20` |
| D2 | pushback `2026-12-12T04:50Z`, Kolkata, ref `2026-12-12` | `10:20`, offset 0, no date, label `10:20` |
| D3 | overnight arrival `2026-12-13T01:30Z`, tz `Europe/London`, ref `2026-12-12` | `01:30`, offset `+1`, label `Sun, 13 Dec · 01:30` |
| D4 | date line: arrival `2026-12-12T09:00Z`, tz `Pacific/Honolulu`, ref `2026-12-12` | `23:00`, date `2026-12-11`, offset `-1`, label `Fri, 11 Dec · 23:00` |
| D5 | tz `nil`, instant `2026-12-12T04:50Z`, ref `2026-12-12` | falls back to Asia/Kolkata, `10:20`, offset 0 |
| D6 | check-in closes `2026-12-12T03:50Z` under a row dated `2026-12-10` | note label `Sat, 12 Dec · 09:20` (shows date because it differs from the row) |
| D7 | relative: target date `2026-12-10`, now `2026-12-01T06:00Z`, Kolkata | `relativeDay` = in 9 days |

---

## 4. Collapsible timeline tree

### 4.1 Groups (pure, shared)

iOS `Timeline.swift` (append) / Android new `feature/intel/TimelineTree.kt`:

```swift
public enum TimelineGroupKind: String, Sendable { case beforeYouFly, atDeparture, inTheAir, atArrival, cancelled }
public enum TimelineGroupState: Sendable { case done, now, next, later }
public struct TimelineGroup: Hashable, Sendable, Identifiable {
    public var kind: TimelineGroupKind; public var id: String { kind.rawValue }
    public var state: TimelineGroupState
    public var rows: [TimelineRow]          // children in server order
    public var summary: TimelineSummary
    public var doneCount: Int; public var total: Int
}
public struct TimelineTree: Hashable, Sendable {
    public var groups: [TimelineGroup]
    public var autoExpanded: TimelineGroupKind?
}
public func timelineTree(_ rows: [TimelineRow], flight: Flight, now: Date) -> TimelineTree
```

Kotlin: `enum class TimelineGroupKind { BEFORE_YOU_FLY, AT_DEPARTURE, IN_THE_AIR, AT_ARRIVAL, CANCELLED }`, `enum class TimelineGroupState { DONE, NOW, NEXT, LATER }`, `data class TimelineGroupUiModel(...)`, `data class TimelineTreeUiModel(groups, autoExpanded)`, `fun timelineTree(timeline: TimelineUiModel, flight: Flight, now: Instant): TimelineTreeUiModel`.

Key to group mapping:

| Key | Group |
|---|---|
| `scheduled` | **not shown**: dropped from the tree (the timetable is already in the header and legs) |
| `checkin_open` | beforeYouFly |
| `gate_assigned`, `boarding`, `gate_closed` | atDeparture |
| `pushback`, `takeoff`, `diverted`, `landing` | inTheAir |
| `at_gate`, `belt` | atArrival |
| `cancelled` | its own `cancelled` group, appended last; groups that have no done child after the cancellation are removed |

Groups with no children are omitted. (Example: the local fallback can omit `checkin_open`, and then there is no beforeYouFly group.)

Group state:

1. If any child is `current` (ignoring the dropped `scheduled` row), the group is `now`.
2. Else, if every child is `done`, or any later group has a done/current child, the group is `done`.
3. Else, the first remaining group with a non-done child is `next`.
4. All others are `later`.

The `cancelled` group is always `now`.

### 4.2 Summaries (one line, shown on the header, even when collapsed)

The core returns a typed `TimelineSummary` enum; the app words it.

| Group | Condition (first match wins) | Summary case | en | hi |
|---|---|---|---|---|
| beforeYouFly | check-in row `current` | `.checkinOpen(closes: MilestoneTime?)` | `Check-in open · closes {t}` / `Check-in open` | `चेक-इन खुला है · {t} पर बंद होगा` / `चेक-इन खुला है` |
| | check-in row `done` | `.checkinOpened` | `Check-in opened` | `चेक-इन खुल चुका है` |
| | check-in `next` with time | `.checkinOpens(MilestoneTime, RelativeDay)` | `Check-in opens {dt} · {rel}` (rel omitted when today) | `चेक-इन {dt} को खुलेगा · {rel}` |
| | no time | `.checkinUnknown` | `Check-in time not announced yet` | `चेक-इन का समय अभी घोषित नहीं हुआ` |
| atDeparture | gate_closed done/current | `.gateClosed(gate: String?)` | `Gate {g} closed` / `Gate closed` | `गेट {g} बंद` / `गेट बंद` |
| | boarding current | `.boarding(gate: String?)` | `Boarding now · Gate {g}` / `Boarding now` | `बोर्डिंग जारी · गेट {g}` / `बोर्डिंग जारी` |
| | `flight.depGate` known | `.gate(gate, terminal: String?)` | `Gate {g} · Terminal {t}` / `Gate {g}` | `गेट {g} · टर्मिनल {t}` / `गेट {g}` |
| | else | `.gateUnknown(terminal: String?)` | `Gate not announced yet · Terminal {t}` / `Gate not announced yet` | `गेट की घोषणा अभी नहीं हुई · टर्मिनल {t}` / `गेट की घोषणा अभी नहीं हुई` |
| inTheAir | diverted row present | `.diverted(to: String?)` | `Diverted to {X}` / `Diverted` | `{X} की ओर मोड़ी गई` / `रास्ता बदला गया` |
| | landing done | `.flown(takeoff: MilestoneTime?, landing: MilestoneTime?)` | `{t1} → {t2}` | same |
| | takeoff (or pushback) done, landing next | `.inAir(landsIn: RelativeTime?, landing: MilestoneTime?)` | `Lands in {rel} · {t}` | `{rel} में लैंडिंग · {t}` |
| | else | `.planned(departs: MilestoneTime?, lands: MilestoneTime?, arrivalDelayMin: Int?)` departs = takeoff ?? pushback | `Departs {t1} · lands {t2}` + ` · {n} min late` / ` · {n} min early` | `प्रस्थान {t1} · लैंडिंग {t2}` + ` · {n} मिनट देर` / ` · {n} मिनट पहले` |
| atArrival | at_gate done or belt known | `.arrived(atGate: MilestoneTime?, belt: String?)` | `At gate {t} · Belt {b}` / `At gate {t} · Belt not announced yet` / `Belt {b}` | `गेट पर {t} · बेल्ट {b}` / `… · बेल्ट की घोषणा अभी नहीं हुई` / `बेल्ट {b}` |
| | landing done | `.beltPending` | `Belt not announced yet` | `बेल्ट की घोषणा अभी नहीं हुई` |
| | else | `.beltAfterLanding` | `Belt shown after landing` | `लैंडिंग के बाद बेल्ट दिखेगा` |
| cancelled | always | `.cancelled` | `This flight is cancelled` | `यह उड़ान रद्द हो गई है` |

`arrivalDelayMin` comes from the landing row's `delay` note (Pro), else from `flight.arrivalDelayMinutes`. A delay under `delayThresholdMinutes` (15) is shown in `muted`; 15 or more in the delayed text colour. The same rule applies to the per-row delay note (fixes "10 min late" shouting while the card says "No changes").
`belt` comes from the belt row note, else `flight.baggageBelt`. **Summary date rule (UI):** inside summaries and the hero, a `MilestoneTime` shows its date only when its date is not today's local date at that airport; on today it shows the clock time only. `{rel}` reuses the existing relative-day/relative-time wording ("in 9 days", "tomorrow", "in 1 hr"). Do not add duplicates if equivalents exist (`flights_countdown_*`, iOS `Countdown` text).

### 4.3 Default expansion (pure: `autoExpanded`)

Exactly one group auto-expands, decided in this order:

1. A `cancelled` group exists → `cancelled`.
2. `flight.status == .diverted` → `inTheAir`.
3. `phase == .landed` or `arrivalMoment(...) != .none` (section 6) → `atArrival`.
4. `phase == .inAir` → `inTheAir`.
5. `phase == .boarding` → `atDeparture`.
6. `phase in {upcoming, checkIn}`: if best departure is known and `departure - now < 24 h` → `atDeparture`; else → `beforeYouFly`.
7. If the chosen kind is not among the groups → the `now` group → else the `next` group → else the first group.

### 4.4 Interaction (per platform, view state)

- State: `overrides: [TimelineGroupKind: Bool]`, kept per flight id while the detail screen lives (iOS `@State` keyed by flight id; Android `rememberSaveable(flightId)` storing a map of the kind name to Boolean). A group is expanded when `overrides[kind] ?? (kind == tree.autoExpanded)`. When the phase changes, the new auto group opens unless the user overrode it. The live view advances by itself, and manual choices stick.
- Card caption row: `TIMELINE` (left) and a text button on the right, `Expand all` / `Collapse all`. It sets an override for every group. The label shows "Collapse all" when all groups are expanded.
- Header row (whole row is the tap target, min 44 pt / 48 dp): state glyph (done = check in sage; now = PulsingDot in the active hue, static dot if not live (see below); next = 10 pt ring in `ink`; later = 10 pt ring in `outline`), group icon (2.4), title (headline), summary on the next line (callout, `muted`; wraps, **never truncates**), trailing `n/m` (footnote, faint; hidden for cancelled) and a chevron that rotates 0° → 90°.
  - Titles: `Before you fly` / `उड़ान से पहले`; `At {depCity}` / `{depCity} में`; `In the air` / `उड़ान में`; `At {arrCity}` / `{arrCity} में`; cancelled reuses the existing "Cancelled" string.
  - The pulse appears only when the `now` group is atDeparture (boarding), inTheAir, or atArrival within the arrival window. A `now` beforeYouFly (check-in open) gets a static filled dot in the active hue. One pulse per screen at most (section 8).
- Children (indented 28 pt under the header, sharing a vertical spine):
  - Dot: done = filled sage 8 pt; current = filled active hue 10 pt; next = 8 pt ring in `outline` (3:1).
  - Title (body), time on the right in `numeralM`-ish 15 pt tabular. Done/current times use `ink`; next times use `muted` with **no "Expected" prefix**.
  - Date line: if `time.showsDate`, show the date label (3.1) on the right in full, e.g. `Thu, 10 Dec · 10:20`. If Dynamic Type is accessibility-size, it moves under the title.
  - Notes (gate, delay, taxi, belt, closes, diverted) as indented footnote lines, as today.
- Spine: done segments are solid sage 2 pt; the segment into the current row is the active hue; future segments are a 1 pt `outlineVariant` hairline. Between groups, the spine continues behind the header glyphs.
- Tappable children (chevron-right icon, `.isLink` / `Role.Button`) only where a destination already exists: gate rows → terminal map (P4 `TerminalMap`, iOS P4 terminal map) when a gate is known; belt row → arrival terminal map with the belt; landing/takeoff → flight map sheet. Check-in row → airline check-in link (`CheckinLinks`) when the check-in card already has one. Other rows are not tappable. If wiring a destination is not a one-liner, leave the row non-tappable rather than inventing navigation.
- Remove the old "Scheduled" row. Key everything by `TimelineGroupKind` / `TimelineKey`, not by index (fixes iOS `ForEach(..., id: \.offset)`).
- Keep the local-data footnote ("From the latest flight data on this phone.") and the Pro hint. **Add the Pro hint on iOS** (parity with Android): "Pro adds the gate and the delay at each step." / existing Android Hindi text. Hide it in crew mode.

### 4.5 Motion

- Expand/collapse: iOS `withAnimation(reduceMotion ? nil : FlyMotion.standard)`. Chevron `.rotationEffect`. Children use `.transition(.opacity.combined(with: .move(edge: .top)))` inside a `.clipped()` VStack. Android uses `AnimatedVisibility(expandVertically(tween(250, FlyEasing.standard)) + fadeIn(tween(200)))`, `shrinkVertically + fadeOut`, and `animateFloatAsState` for the chevron. With Reduce Motion / animations off: instant, no rotation animation.
- When the current child changes during a refresh, dot fill and colour cross-fade (`animateColorAsState` / `.animation(FlyMotion.standard, value:)`). The row that became current gets the existing one-shot `highlightOnChange` glow. No travelling-dot `matchedGeometryEffect` (cut for scope and robustness).
- Haptic: `.sensoryFeedback(.selection, trigger:)` on toggle (iOS); `HapticFeedbackType.SegmentTick` or `TextHandleMove` via `LocalHapticFeedback` (Android). Haptics stay on under Reduce Motion.
- Skeleton: while the intel answer loads, render the tree from `localTimeline` (iOS) / the local fallback (Android). If no rows exist at all, show a 3-row placeholder with a fixed minimum height of 132 pt so the Aircraft card does not jump; cross-fade in.

### 4.6 Accessibility

- Header = one element, a button, with `.accessibilityAddTraits(.isButton)` and `.accessibilityValue("Expanded"/"Collapsed")`. Android: `Modifier.semantics(mergeDescendants = true) { role = Role.Button; stateDescription = … }` and `onClick(label = "Expand"/"Collapse")`.
- Label: `"{title}. {summary}. {done} of {total} done."` e.g. `"At Bengaluru. Gate not announced yet. 0 of 3 done."` / `"बेंगलुरु में. गेट की घोषणा अभी नहीं हुई. 3 में से 0 पूरे."` (city names stay as data).
- Children appear in the accessibility tree only when expanded. Child label: `"{title}, {spoken time}, {state}"`, where `{state}` is "done" / "now" / "expected" (`पूरा` / `अभी` / `अनुमानित`). Example: `"Check-in opens, Thursday 10 December, 10:20, expected"`.
- Group headers are buttons only (no `.isHeader` trait); the card caption "Timeline" carries `.isHeader` / `heading()`.
- Dynamic Type: summaries wrap; header glyph and chevron align to the first text baseline.

---

## 5. Home: one hero, compact list, no duplication

### 5.1 Logic (shared)

iOS `Presentation.swift` `flightSections` / Android `FlightListSections.kt` `buildFlightSections`:

1. Compute `next` (5.2). Then `upcoming = upcomingCards.filter { $0.flightId != next?.card.flightId }`.
2. `FlightSections.isEmpty` becomes `next == nil && upcoming.isEmpty && past.isEmpty`. **Also fix the two other `isEmpty` definitions** that would otherwise show the empty state with one flight: iOS `FeatureModels.swift` `FlightsState.isEmpty` and Android `FlightsViewModel.kt` `FlightsUiState.isEmpty`. Also fix iOS `Screens.swift` line ~219 (`isLoading && next == nil && …` is already right) and any other `upcoming.isEmpty` checks.
3. The list caption reads **`Later`** (`flights_section_later`, `बाद में`) when a hero exists, and `Upcoming` otherwise. The caption is hidden when its list is empty.
4. **Past flights is always the footer** of My flights (closed by default; a tap opens it in place). While the list is shorter than the screen, its header sits at the bottom just above the tab bar, also when there are no Today or Upcoming flights; on a long list it is the last thing in the scroll. iOS: `Screens.swift` puts it after a `Spacer` in a `VStack` with `minHeight` = the visible scroll height. Android: `FlightsRoute.kt` `FooterAtBottom` arrangement on the `LazyColumn`.

### 5.2 Hero pick (shared)

```
NextFlight { card, countdown: Countdown?, arrival: ArrivalMoment }   // countdown becomes optional
```

Priority:

1. A non-past flight whose `arrivalMoment != .none` (the most recent landing first).
2. A flight in the air.
3. The soonest flight with a countdown.

Cancelled flights never become the hero. Android `NextFlightUiModel(card, countdown: Countdown?, arrival: ArrivalMomentUiModel)`.

### 5.3 Hero layout (iOS `NextFlightCard`, Android `NextFlightCard.kt`)

`heroCard(tint:)`, full width, radius 20, padding 20:

```
6E 331 · IndiGo                                  (Scheduled)      ← caption (slate, tracked) + StatusPill
Bengaluru → Bareilly                                              ← title1 (system, bold)
TAKES OFF IN                                                      ← caption
11  days                                                          ← numeralHero rolling + unit in title2 muted
BLR ◯ ‥‥‥‥‥‥‥ ✈ ‥‥‥‥‥‥‥ ◯ BEK                                     ← RouteArc, 48 pt tall
10:20           3h 00m            13:20                           ← numeralL, duration footnote muted
Sat, 12 Dec                       Estimated                       ← footnote; FlightTimesRow captions
[Terminal 1]  [Gate —]                     Updated 1 hr ago       ← InfoChipRow + updated footnote
```

Numeral states:

| Card state | Caption | Numeral | Unit / line |
|---|---|---|---|
| `departsOn(.inDays(n))` | `TAKES OFF IN` | `n` | `days` / `दिन` (plural rules; 1 → `day`) |
| `departsOn(.tomorrow)` | `TAKES OFF` | `Tomorrow` in title1 (no numeral) | departure time |
| `departs(rel)` within 24 h | `TAKES OFF IN` | `3h 12m` (existing `DurationParts.format` strings) | |
| phase boarding, gate known | `BOARDING` | `Gate 14` | `Gate closes ~{t}` only if known; else nothing |
| phase inAir | `LANDS IN` | `1h 12m` | RouteArc shows progress; plane on the arc |
| arrival moment | section 6 layout replaces this block | | |

- Rolling digits: reuse `rollingDigits` / `.contentTransition(.numericText())` on iOS and `AnimatedContent` per character on Android (8.1). The minute tick does not trigger haptics.
- **RouteArc** (new, iOS `FlightUI.swift`, Android `feature/flights/ui/RouteArc.kt`): a quadratic curve between two 8 pt airport rings (ring `accentLine`, fill `paperRaised`). The control point sits 28% of the width above the chord. Flown part: solid 2 pt `ink`. Remaining: dashed 1.5 pt `accentLine` [3, 4]. Plane glyph (`airplane` / `ic_plane`, 16 pt, `ink`) at `progress` along the curve, rotated to the tangent; before departure it sits at the origin at progress 0. IATA codes under the rings in caption style. Use `Canvas`/`Path`; no animation except the plane moving with `FlyMotion.spring` when progress changes (instant under Reduce Motion). `accessibilityHidden(true)`, because the times row and the countdown already say it. Replace `RouteProgressLine` in the hero only. List rows do not draw arcs.
- Live halo: in air, a `PulsingDot` in the active hue sits next to the status pill (one pulse per screen).
- Accessibility: the hero is one combined element. Label: `"Next flight, 6E 331, Bengaluru to Bareilly. Takes off in 11 days, Saturday 12 December at 10:20. Scheduled."` Built from existing strings plus a new `"Next flight"` / `"अगली उड़ान"` prefix. Custom action: "Open flight".
- Tap opens detail with the existing zoom transition. There is now one source id per flight (`card:<id>` for both hero and row). Remove the `next:<id>` variant.

### 5.4 Compact list rows (Later / Past)

Add a compact variant (iOS `FlightRowView`, Android `FlightRow`). Keep the full `FlightCardView` where other screens use it (friends, search).

```
[✈]  BLR → BEK                     10:20
     6E 331 · Sat, 12 Dec        (Scheduled)
```

- 72 pt minimum height. Rows are grouped in one `flyCard` per section with hairline separators (inset 56).
- `PlaneBadge` is phase-aware: ring `highlight` upcoming; ring and fill in the active hue tint during check-in, boarding and in air (plane rotated −20° for in air); `landed` tone afterwards. Past rows: no ring, `muted` ink, right side shows `Landed 13:12` or the status word.
- The status word appears once (pill). Drop the "No changes announced" subline in compact rows.
- One combined accessibility element: `"6E 331, Bengaluru to Bareilly, Saturday 12 December, 10:20, Scheduled"`.
- Android: `LazyColumn` items keep stable keys `flight:<id>` and use `Modifier.animateItem()` (skipped when animations are off).

### 5.5 Header

- iOS: the large title "My flights" uses the system bold large title (2.2). Toolbar order: Friends, Passport, then the existing "…" menu. Move **Settings into the "…" menu** together with "Planes near me". Keep every accessibilityLabel.
- Android: the top bar title uses `displaySmall` (system sans, bold). Keep the existing actions.

### 5.6 Empty state (14.png) and calendar no-results (15.png)

- The "This build has no server address / SUPABASE_URL" banner shows only in `#if DEBUG` / `BuildConfig.DEBUG`. Release builds show nothing there. The same applies to "Push is not configured. Add GoogleService-Info.plist…" in Settings and Android `settings_push_not_configured`.
- Empty layout:
  1. Static illustration: a RouteArc with a plane at 55% progress, decorative and hidden from accessibility, 120 pt.
  2. Existing headline in title2.
  3. Existing body text.
  4. **One** full-width primary button (midnight) "Find my flights" (existing).
  5. A row of two equal-width bordered secondary buttons: "Import a ticket", "Scan boarding pass" (existing strings).
  6. Hide the floating "Add flight" button while the empty state shows (the toolbar plus stays).
- Calendar no-results: centre the block with an icon (`calendar.badge.exclamationmark` / `ic_calendar`) and a title2 headline `No flights in your calendar` / `आपके कैलेंडर में कोई उड़ान नहीं मिली`. Keep the existing explanation (with the events count) as the body, then:
  - primary button `Add a flight by number` / `फ़्लाइट नंबर से जोड़ें` → Add flight;
  - a secondary bordered button with the existing "Import a ticket";
  - "Scan again" as a bordered button (44 pt / 48 dp) instead of a bare link.
- Grep both string catalogues for `HeyGate`. The only hit today is a comment-like string in Android `TerminalMapStyle.kt` (`"HeyGate terminal map (offline)"`). Rename it to `FlightNudge terminal map (offline)`, and only if it is not asserted in a test; otherwise leave it and note it.

---

## 6. Landed / baggage-belt moment

### 6.1 Backend check (done during spec, no change needed)

The backend emits `BELT_ASSIGNED` / `BELT_CHANGE` (critical) and stores `flights.baggage_belt`. The belt reaches the app's `Flight.baggageBelt` on both platforms and the Live Activity `ContentState.belt`. Today the apps show it only as a small `InfoChip` / footnote. This section fixes the presentation only.

### 6.2 Pure logic (shared)

iOS new `FlyTrackCore/Arrival.swift`; Android new `feature/flights/presentation/ArrivalMoment.kt`:

```swift
public struct ArrivalInputs: Hashable, Sendable {
    public var landedAt: Date?      // arrRunwayAt ?? actArr ?? (status landed/arrived ? estArr ?? schedArr : nil)
    public var onBlockAt: Date?     // iOS: arrOnblockAt; Android: null (field not in the model)
    public var atGate: Bool         // onBlockAt != nil || status == .arrived
    public var belt: String?
    public var beltIsNew: Bool      // FlightChangeTracker newFields contains .baggageBelt
    public var arrTerminal: String?
    public var excluded: Bool       // status cancelled or diverted
}
public enum ArrivalMoment: Hashable, Sendable {
    case none
    case taxiing(landedAt: Date)
    case awaitingBelt(landedAt: Date, bagsExpectedAt: Date?)   // onBlock + 10 min, nil if onBlock unknown
    case belt(String, terminal: String?, isNew: Bool, landedAt: Date)
}
public let arrivalBagsDelay: TimeInterval = 10 * 60
public let arrivalWindowAfterOnBlock: TimeInterval = 45 * 60
public let arrivalWindowAfterLanding: TimeInterval = 60 * 60
public func arrivalMoment(_ input: ArrivalInputs, now: Date) -> ArrivalMoment
public extension Flight { func arrivalInputs(newFields: Set<FlightField>) -> ArrivalInputs }
```

Rules:

1. Return `none` if `excluded` or `landedAt == nil` or `now < landedAt`.
2. Window end = `onBlockAt + 45 min` if `onBlockAt` is known, else `landedAt + 60 min`. Return `none` if `now >= end`.
3. If `belt` is known → `.belt`.
4. Else if `atGate` → `.awaitingBelt(bagsExpectedAt: onBlockAt.map { $0 + 10 min })`.
5. Else → `.taxiing`.

Add `arrival: ArrivalMoment` to `FlightCard` (Android `FlightCardUiModel.arrival`), computed in `Flight.card(now:newFields:)` / `toCardUiModel`.

### 6.3 Arrival hero (home hero and top of detail)

Shown on the home hero when `next.arrival != .none`, and as the **first section of the detail screen** (7.x order) while the moment lasts.

```
LANDED IN BAREILLY · 13:12                                         ← caption (landed text colour)
6E 331 from Bengaluru                                              ← footnote muted
BAGGAGE BELT                                                       ← caption
7                                                                  ← numeralBelt (88), ink
Terminal 1 · Arrival gate 4                                        ← callout
[ Find your belt on the map  › ]                                   ← bordered button → TerminalMap(arr, belt)
```

States:

| Moment | Numeral area | Line under |
|---|---|---|
| `.belt(b)` | `b` at numeralBelt; a `NEW` chip when `isNew` | `Terminal {t}` (+ ` · Arrival gate {g}` if known) |
| `.awaitingBelt(exp)` | `—` in `faint`, numeralBelt, plus `Belt not announced yet` (headline) | `Bags expected ~{HH:mm}` if `exp`, else `Bags usually arrive about 10 min after the plane reaches the gate` |
| `.taxiing` | same as awaiting | `Taxiing to the gate` |

- Card tint: `landed` tone (2.3). Status pill "Landed" / "Arrived".
- **Reveal** when the moment changes from awaiting/taxiing to `.belt` while the view is visible: the numeral scales 0.92 → 1 and fades in with `FlyMotion.spring` (no bounce). Then the existing `highlightOnChange` glow plays once and a success haptic fires: iOS `.sensoryFeedback(.success, trigger: belt)` using the existing `AnnouncementHaptics` throttle; Android `HapticFeedbackType.Confirm` (API 30+, else `LongPress`). With Reduce Motion: cross-fade only, haptic kept. VoiceOver/TalkBack: post an announcement `"Your bags: belt 7"` / `"आपका सामान: बेल्ट 7"` (iOS `AccessibilityNotification.Announcement`, Android `view.announceForAccessibility` or a `LiveRegionMode.Polite` semantics node). Fire it once per flight/belt value; the existing `announcedValues` mechanism may be reused.
- Accessibility: one combined element: `"Baggage belt 7, Terminal 1"` / `"बैगेज बेल्ट 7, टर्मिनल 1"`; when pending: `"Baggage belt not announced yet"`.
- Detail screen: during the moment, the old Arrival `LegCard` stays further down (the `legs` section) but the belt row there is not duplicated in big type.

### 6.4 Lock Screen / widgets

- iOS Live Activity (`FlightActivity/FlightLiveActivity.swift`): when `state.isLanded`, the lock-screen view switches to an arrival variant. Left side: `"{ARR} · Landed {HH:mm}"`. Right side: `"Belt"` caption over `.system(size: 40, weight: .semibold).monospacedDigit()` belt value with `.contentTransition(.numericText())`; when the belt is nil, `"Belt not announced yet"` in secondary. The expanded Dynamic Island bottom region uses the same belt block. Compact stays as is. Strings go into `FlightActivity/Localizable.xcstrings` (en + hi). Do not change `isDone`.
- iOS widget (`FlyTrackWidget.swift`): when landed with a belt, the systemSmall/Medium primary line becomes `Belt 7` in a 34 pt tabular numeral. Colour tokens are swapped.
- Android: `LiveFlightNotifier` keeps the belt as the promoted chip (already `LiveText.kt`); only colours change. `NextFlightWidget`: when landed with a belt, show `gateBeltText` as the primary line at a larger size. Only if it is a small change; otherwise leave it and note it.

---

## 7. Detail screen: order, "Your trip", settings IA

### 7.1 Section order (shared pure function)

iOS new `FlyTrackCore/DetailLayout.swift`; Android new `feature/flights/presentation/DetailSections.kt`:

```swift
public enum DetailSection: String, Sendable { case arrival, status, checkin, timeline, map, legs, airportLinks,
    airportHealth, prepare, insights, yourTrip, alerts }
public func detailSectionOrder(phase: FlightPhase, arrivalActive: Bool, isCancelled: Bool) -> [DetailSection]
```

| Situation | Order |
|---|---|
| `isCancelled` | status, timeline, legs, yourTrip, alerts |
| `arrivalActive` | arrival, status, timeline, airportLinks, legs, map, yourTrip, insights, alerts |
| inAir (incl. diverted not landed) | status, map, timeline, legs, airportLinks, insights, yourTrip, alerts |
| boarding | status, timeline, airportLinks, legs, airportHealth, map, insights, yourTrip, alerts |
| landed (window over) | status, timeline, legs, map, yourTrip, insights, alerts |
| upcoming / checkIn | status, checkin, timeline, legs, prepare, airportHealth, map, airportLinks, insights, yourTrip, alerts |

Mapping to existing views:

- `prepare` = when-to-leave + forecast (iOS: those parts of `FlightExtrasView`; Android: `WhenToLeaveCard`, `ForecastBlock`).
- `insights` = delay prediction, gate prediction, taxi, aircraft, connections, pro insight, crew block time.
- `timeline` = the tree (iOS: split `FlightIntelView` so the timeline renders on its own and the rest renders as `insights`).
- Sections with nothing to show render nothing.
- "Stop tracking" / archive and the tracking banner stay where they are (bottom / top).

Android currently has its own order (`FlightDetailScreen.kt` ~L257-340); align it to this function.

### 7.2 "Your trip" card

One `flyCard` titled `Your trip` / `आपकी यात्रा`, with hairline-separated rows (each a full-width 44/48 target):

1. Booking (existing `BookingCard` content, PNR/seat; tap = edit), if any.
2. `Add to calendar` (existing action and string).
3. `Friends can see this flight` toggle, with its existing explanation as the footnote.
4. `Share flight` (existing share action; iOS `shareCard` moves here; Android `ShareFlightBlock`).

The toggle no longer floats on the bare background. No new behaviour: all existing actions are kept. If the calendar save state is not already known, do not add persistence.

### 7.3 Settings: subcategories (both platforms)

Top level (iOS `SettingsScreen` → `List(.insetGrouped)` on `paper`; Android `SettingsRoute` → one column of rows):

1. **Profile header card**: avatar circle (first letter of the email, or `person.fill` / `ic_person`), account line (existing account text, e.g. Google email / "Guest on this phone"), and a `PRO` capsule (pearl `highlight` fill, ink text) when Pro. Tapping it opens Account & plan.
2. Six rows. Each row has an icon tile (28 pt iOS / 36 dp, radius 8, `highlight` fill, `ink` glyph), a title (headline), a one-line summary (footnote muted, may wrap) and a chevron. Minimum 56 pt / 64 dp. Android uses `mergeDescendants` + `Role.Button`.
3. Footer: `FlightNudge {version}` (existing string), centred, footnote faint.

| # | Row (en / hi) | Icon iOS / Android | Summary (en / hi) | Subscreen contents (in this order) |
|---|---|---|---|---|
| 1 | Account & plan / खाता और प्लान | `person.crop.circle` / `ic_person` | `{account} · Pro` or `{account} · Free plan` / `मुफ़्त प्लान` | Account (link Google, sign in to that Google account, messages, sign out, not-configured note); FlightNudge Pro (`ProSettingsSection`); Gifts: Redeem a gift code, My gifts, Gift Pro to someone |
| 2 | Alerts & notifications / अलर्ट और नोटिफ़िकेशन | `bell.badge` / `ic_bell` | `Notifications are off` (in rose text) / `नोटिफ़िकेशन बंद हैं`, else `{n} of {m} on · Quiet {from}–{to}` / `{m} में से {n} चालू · शांत समय {from}–{to}` | Notification health (iOS: status text, Open notification settings, Send a test alert; Android: permission, critical channel, updates channel, battery rows, **plus a new "Send a test alert" row if the send-test function already exists in the Android code; otherwise note it**); the alert-type toggles **grouped by journey** (7.4) with the existing intro message; Quiet hours (`AlertPrefsSection`); Language for alerts |
| 3 | Imports & calendar / इम्पोर्ट और कैलेंडर | `tray.and.arrow.down` / `ic_calendar` | `Connected: {list}` / `जुड़े हुए: {list}`, else `Calendar, Gmail, TripIt and email` / `कैलेंडर, Gmail, TripIt और ईमेल` | Calendar import (auto-check, access, last checked, Scan again); Calendar feed (Subscribe in Apple / Google Calendar, Copy link, Reset link + confirm); Gmail (auto-check, reconnect, disconnect); Import by email; TripIt (connect, status, sync, disconnect); Ticket reading (cloud consent) |
| 4 | Friends & privacy / दोस्त और प्राइवेसी | `person.2` / `ic_social_family` | `Friends, family and Passport sharing` / `दोस्त, परिवार और पासपोर्ट शेयरिंग` | Friends; Family sharing; Friends can compare Passports with me; Passport (Android has `PassportSettingsEntry`; **add a Passport row on iOS** that opens the existing Passport screen) |
| 5 | Travel tools / यात्रा टूल | `airplane.circle` / `ic_radar` | `Crew mode on` / `क्रू मोड चालू`, else `Crew mode and planes near me` / `क्रू मोड और आसपास के विमान` | Crew mode (with its explanation); Planes near me |
| 6 | Appearance & language / रूप और भाषा | `circle.lefthalf.filled` / `ic_settings` | `{System/Light/Dark} · {app language name}` | Appearance picker (existing segmented control; add three 44 pt swatch previews only if trivial); **App language** / `ऐप की भाषा` row → iOS `UIApplication.openSettingsURLString`; Android `Settings.ACTION_APP_LOCALE_SETTINGS` on API 33+ (hide the row below 33). Footnote `Opens your phone's settings` / `फ़ोन की सेटिंग खुलेगी`. Plus a link row `Language for alerts` that navigates to Alerts & notifications |

Android needs `res/xml/locales_config.xml` (en, hi) and `android:localeConfig` in the manifest for the per-app language page. Add them; this is not a dependency.

Nothing is lost: every row listed in the audit inventory appears in exactly one subscreen above. The builder checks off the old `SettingsScreen` / `SettingsRoute` bodies against this table.

Mechanics:

- iOS: `NavigationLink(value: SettingsPage.x)` with `enum SettingsPage: Hashable { case account, alerts, imports, privacy, travel, appearance }` and `.navigationDestination(for:)` inside the existing settings `NavigationStack`. Each subscreen is a `Form` that reuses the existing section views **unchanged**: `ProSettingsSection`, `AlertPrefsSection`, `Wave2SettingsSection`, `CalendarSettingsSection`, `CalendarImportSettingsSection`, `P3SettingsSection`, `P4SettingsSection`, `GmailSettingsSection`. The only allowed change is splitting `P3SettingsSection` (crew vs sharing) and `P4SettingsSection` (gifts vs radar/TripIt) into two smaller views each, so their rows can land in the right subscreen.
- Android: add `@Serializable data class SettingsPage(val page: String)` to `ui/nav/Routes.kt` and a destination in `FlyTrackNavHost.kt`. Pages reuse `ProSettingsSection`, `Wave2SettingsRows`, `SocialSettingsSection`, `CalendarSettingsSection`, `CalendarImportSettingsSection`, `TripItSettingsSection`, `PlanesNearMeRow`, `GiftSettingsRows`, `PassportSettingsEntry`, `AlertPrefsSection`, and the private Account/Gmail/Notification/AlertSwitch composables moved into the new page file `feature/settings/SettingsPages.kt`. `SocialSettingsSection` mixes crew mode and sharing. If splitting it is not a small change, place the whole section under Friends & privacy and add a plain "Crew mode" row to Travel tools only if it can call the same view model. Otherwise note it. Remove the duplicate `clickable` import in `SettingsRoute.kt`.
- Summaries: pure functions. iOS `FlyTrackCore/SettingsSummary.swift`; Android `feature/settings/SettingsSummaries.kt`:
  - `alertsSummary(enabled: Int, total: Int, quietFrom: String?, quietUntil: String?, notificationsOff: Bool) -> AlertsSummary` (`.off` | `.on(enabled, total, quiet: (String, String)?)`).
  - `importsSummary(calendarAutoCheck: Bool, gmailConnected: Bool, tripItConnected: Bool, emailForwarding: Bool) -> [ImportSource]` (in that order; empty → default line).
  - `accountSummary(isPro: Bool) -> PlanBadge` (trivial; may be inlined).
  - If a value is not available from an already-loaded store/view model on the top-level screen, pass `false`/nil and fall back to the default line. **Do not** add network calls to the top level.

### 7.4 Alert toggles grouped by journey (shared)

Add `journey` to `AlertGroup` (iOS `Presentation.swift`, Android `AlertGroup.kt`):

| Journey (en / hi) | Groups |
|---|---|
| Before you fly / उड़ान से पहले | checkin, gate, boarding, delays |
| In the air / उड़ान में | takeoffAndLanding |
| After landing / लैंडिंग के बाद | baggage |
| Disruptions / रुकावटें | disruption, weather |
| Pro | inboundAircraft, aircraftSwap, connections |

Test: every `AlertGroup` case belongs to exactly one journey, and the journeys are listed in this order. In Settings and on the per-flight alerts card, show small captions per journey. Locked Pro rows keep the switch disabled plus a `PRO` capsule. Tapping the row opens the paywall when the paywall route already exists from there (iOS `shell.paywall` / Android `navigator.openPaywall`); otherwise keep it as is. The baggage row gets the hint `Always makes a sound` / `हमेशा आवाज़ के साथ`, only if this is true per `AlertType.critical` (it is: BELT_* are critical).

---

## 8. Liveliness upgrades (the chosen eight)

Picked by impact and effort. Everything else from the audits is out of scope (8.9).

1. **Phase-aware hero** (5.3): rolling countdown numeral, RouteArc, phase tint, single live pulse.
2. **Belt reveal moment** (6.3): the one "big moment" in the app. It is calm, not celebratory.
3. **Timeline tree** (4): expand/collapse motion, auto-advance by phase, colour cross-fade and a one-shot glow when a milestone completes.
4. **Refresh feedback**: after pull-to-refresh or a live update, roll "Updated …" to "Updated just now". Apply the existing one-shot `highlightOnChange` to **every** changed field the change tracker reports (gate, terminal, belt), and to the status pill when its word changes. The status-word swap uses a cross-fade plus a 4 pt vertical slide in 0.25 s (`.contentTransition(.opacity)` + `.transition(.move(edge: .bottom).combined(with: .opacity))`; Android `AnimatedContent` with `slideInVertically { it / 6 } + fadeIn`). No spinners or shimmer on cards during background refresh.
5. **Android motion parity** (new `android/app/src/main/kotlin/app/flytrack/ui/motion/Motion.kt`, compose-animation only):
   - `object FlyMotion { val Standard = CubicBezierEasing(.22f, 1f, .36f, 1f); val Emphasized = CubicBezierEasing(.32f, .72f, 0f, 1f); fun <T> standard() = tween<T>(250, easing = Standard); fun <T> emphasized() = tween<T>(400, easing = Emphasized); fun <T> spring() = spring<T>(dampingRatio = 1f, stiffness = Spring.StiffnessMediumLow); fun <T> press() = tween<T>(150, easing = Standard) }`
   - `@Composable fun rememberReducedMotion(): Boolean`: move `animationsOff()` out of `CalendarImportFinish.kt` into this file and read it once per composition, refreshed on resume.
   - `Modifier.pressScale(interaction: MutableInteractionSource)`: scale to 0.98 while pressed (no-op when reduced).
   - `@Composable fun PulsingDot(color, active: Boolean)`: `rememberInfiniteTransition` ring, 1.6 s; static dot when reduced or `!active`; paused when the lifecycle is below STARTED (`LocalLifecycleOwner`).
   - `Modifier.highlightOnChange(key: Any?)`: one-shot `Animatable` alpha glow in the `highlight` colour, 0 → 1 → 0 over 1.2 s; on first composition it does nothing.
   - `@Composable fun RollingText(text: String, style)`: `AnimatedContent` per character; only changed digits slide (`slideInVertically + fadeIn`), using `standard()`.
   - Use them on: hero countdown, status pill, gate/belt chips, flight list rows (`animateItem`), and the timeline.
6. **Press feedback everywhere it is missing**: `PressableCardStyle` (iOS, 0.98) on the compact rows, Settings rows and the empty-state/calendar buttons; `pressScale` on Android.
7. **Hero promotion**: when the hero flight leaves (lands past the window, or is archived), the next row moves into the hero slot. iOS: wrap the list content in `.animation(reduceMotion ? nil : FlyMotion.emphasized, value: heroId)` with stable ids. Android: `animateItem()` with stable `flight:<id>` keys across hero and list items. Under Reduce Motion: cross-fade.
8. **Cheaper shimmer + one pulse**: iOS `ShimmerModifier` drives its clock with `TimelineView(.animation(minimumInterval: 1.0 / 30))` and stops after 8 s (static redacted afterwards). Only one `PulsingDot` / `pulsingHalo` is active per screen: the hero on home, the timeline `now` header on detail. Halos in list rows become static dots. On iOS, pause the pulse when `scenePhase != .active`.

Haptics map (both platforms; route all haptics through one small helper, iOS `enum FlyHaptics`, Android `object FlyHaptics`):

| Event | iOS | Android |
|---|---|---|
| Timeline group toggle | `.selection` | `SegmentTick` (fallback `TextHandleMove`) |
| Belt revealed | `.success` | `Confirm` (fallback `LongPress`) |
| Live gate/belt change (existing) | `.impact(.light)`, 1 s throttle | `ContextClick` |
| Track a flight (existing) | `.success` | `Confirm` |
| Nothing on | scroll, minute ticks, countdown changes, first appear | same |

### 8.9 Explicitly out of scope (dropped)

Confetti and any celebration; champagne/gold anything; looping illustrations; sky gradient band; aircraft silhouettes; TabView / bottom navigation restructure; friends badges; the stale/offline overhaul; Gmail tips; the Android shared-element card → detail transition; `matchedGeometryEffect` travelling dots; the "Little numbers" strip; the `nextAction` engine; changes to the Live Activity end rule; backend changes.

---

## 9. Tests (identical cases on both platforms)

iOS: new `ios/FlyTrackCore/Tests/FlyTrackCoreTests/UILivelyTests.swift`. Android: new `android/app/src/test/kotlin/app/flytrack/core/time/MilestoneTimeTest.kt`, `feature/intel/TimelineTreeTest.kt`, `feature/flights/presentation/ArrivalMomentTest.kt`, `feature/flights/presentation/DetailSectionsTest.kt`, `feature/settings/SettingsSummariesTest.kt`, plus extend `FlightListSectionsTest.kt`. Use the existing fixture helpers (`TestData.flight(...)` on Android; build `Flight` the way `P1Tests.swift` does on iOS).

Base fixture **F0** (6E 331): `id "f1"`, `carrierIata "6E"`, `flightNumber "331"`, `flightDate 2026-12-12`, `BLR → BEK`, both airports `Asia/Kolkata`, `depCity Bengaluru`, `arrCity Bareilly`, `schedDep 2026-12-12T04:50Z` (10:20), `schedArr 2026-12-12T07:40Z` (13:10), `estArr 2026-12-12T07:50Z` (13:20), `depTerminal "1"`, status `scheduled`.

Server-like items (build with `TimelineItem` / `TimelineStep`, then `timelineRows(items, flight:)` / `toTimelineUi(depTz, arrTz, flightDate)`), "next" unless stated:
`scheduled@04:50Z current`, `checkin_open@2026-12-10T04:50Z (detail closes_at 2026-12-12T03:50Z)`, `gate_assigned`, `boarding`, `gate_closed`, `pushback@04:50Z`, `takeoff`, `landing@07:50Z (detail delay_min 10)`, `at_gate`, `belt`.

| ID | Case | Expected |
|---|---|---|
| D1-D7 | section 3.3 | as listed |
| T1 | F0, now `2026-12-01T06:00Z` | groups `[beforeYouFly next, atDeparture later, inTheAir later, atArrival later]`; no `scheduled` row anywhere; beforeYouFly summary `.checkinOpens(time 10:20, date 2026-12-10, showsDate, .inDays(9))`; atDeparture `.gateUnknown(terminal "1")`; inTheAir `.planned(departs 10:20, lands 13:20, delay 10)`; atArrival `.beltAfterLanding`; auto = beforeYouFly; counts beforeYouFly 0/1, atDeparture 0/3, inTheAir 0/3, atArrival 0/2 |
| T2 | F0 status `checkIn`, now `2026-12-12T01:50Z`; scheduled done, checkin_open **current** | beforeYouFly `now`, `.checkinOpen(closes: time 09:20, date 2026-12-12, showsDate true (differs from the row's 10 Dec))`; the UI shows just `closes 09:20` because that date is today (4.2 rule); auto = atDeparture (departure in 3 h) |
| T3 | F0 status `boarding`, `depGate "14"`, now `04:20Z`; checkin_open done, gate_assigned done, boarding current | beforeYouFly `done` `.checkinOpened`; atDeparture `now` `.boarding(gate "14")`; auto = atDeparture |
| T4 | F0 status `enRoute`, now `06:00Z`; through takeoff done (`takeoff@05:00Z`), landing next `07:50Z` | inTheAir `now` `.inAir(landsIn 1 hour, landing 13:20)`; beforeYouFly + atDeparture `done`; auto = inTheAir |
| T5 | F0 status `landed`, now `08:00Z`; landing done `07:52Z`, at_gate current `07:58Z`, no belt | atArrival `now` `.arrived(atGate 13:28, belt nil)`; inTheAir `done` `.flown(…, 13:22)`; auto = atArrival |
| T6 | T5 + belt current with detail belt "4" (or `flight.baggageBelt "4"`) | atArrival `.arrived(atGate 13:28, belt "4")` |
| T7 | status `cancelled`; items scheduled done, checkin_open done, cancelled current | groups `[beforeYouFly done, cancelled now]`; auto = cancelled |
| T8 | status `diverted`; through takeoff done, diverted current (detail to_arr "LKO"), landing next | inTheAir `now` `.diverted(to "LKO")`; auto = inTheAir |
| T9 | F0, now 11 days out, items **without** checkin_open | no beforeYouFly group; auto = atDeparture (rule 7 fallback: first group) |
| A1 | ArrivalInputs landedAt `07:52Z`, onBlock nil, atGate false, belt nil, now `08:00Z` | `.taxiing` |
| A2 | landedAt `07:52Z`, onBlock `07:58Z`, atGate, belt nil, now `08:05Z` | `.awaitingBelt(bagsExpectedAt 08:08Z)` |
| A3 | A2 + belt "7", beltIsNew, terminal "1" | `.belt("7", terminal "1", isNew true)` |
| A4 | A3, now `08:43Z` (onBlock + 45 min) | `.none` |
| A5 | landedAt `07:52Z`, no onBlock, belt "7", now `08:51Z` / `08:52Z` | `.belt` / `.none` (60 min fallback) |
| A6 | excluded (diverted) with landedAt | `.none` |
| A7 | landedAt nil (status landed, estArr `07:50Z` → landedAt via the extension) | the extension sets landedAt = `07:50Z` |
| S1 | one tracked flight (F0), now 11 days out | `next.card.flightId == "f1"`, `upcoming` empty, `isEmpty == false` |
| S2 | two upcoming flights | hero = soonest; `upcoming` has only the other |
| S3 | one in air, one just landed with belt (arrival moment) | hero = the landed one (arrival priority); the in-air one is in `upcoming` |
| S4 | only a cancelled flight | `next == nil`, the flight is in `upcoming`, `isEmpty == false` |
| L1 | `detailSectionOrder(.upcoming, arrivalActive: false, isCancelled: false)` | exactly the 7.1 row |
| L2 | `.landed, arrivalActive: true` | starts `[arrival, status, timeline]` |
| L3 | `isCancelled: true` | `[status, timeline, legs, yourTrip, alerts]` |
| G1 | every `AlertGroup` case | exactly one journey; journeys ordered before, inAir, afterLanding, disruptions, pro |
| G2 | `alertsSummary(enabled: 8, total: 11, quiet 23:00/07:00, off: false)` | `.on(8, 11, ("23:00","07:00"))`; with `off: true` → `.off` |
| G3 | `importsSummary(true, false, true, false)` | `[calendar, tripIt]` |
| C1 | tone of a landed, on-time flight | `landed` (update any existing test that expected `onTime`) |

Commands:

- Android: `cd android && ./gradlew -I /tmp/claude-0/-home-user/a05ceee5-e4ef-5f64-9183-cd14abd4f310/scratchpad/mirror.init.gradle --continue -q :app:testDebugUnitTest :app:assembleDebug`. (The translation check script was removed with Hindi on 2026-12-01.)
- iOS: no toolchain here. Put the logic in FlyTrackCore, write the XCTests, and self-review for Swift 6 strict concurrency (all new core types `Sendable`, no `@MainActor` in core) and iOS 26 API availability (`.sensoryFeedback`, `.contentTransition(.numericText())`, and `TimelineView(.animation(minimumInterval:))` are fine on iOS 17+). Validate every `.xcstrings` with `python3 -c "import json;json.load(open(p))"`.

---

## 10. Strings

Every new string ships in en + hi. Rules:

- **Android**: add to the matching `values/strings_*.xml` and `values-hi/strings_*.xml`, with the same placeholders. Prefixes: timeline `intel_timeline_*` (strings_intel), home/hero/arrival `flights_*` (strings_flights), settings `settings_*` (strings_settings), and `calendarimport_*` for the no-results screen. Delete `intel_timeline_day_offset` and `intel_timeline_day_offset_before` from both locales. Run the translation check.
- **iOS**: the key is the English source string (`String(localized:)`). Add each key to `ios/FlyTrack/Localizable.xcstrings` (Live Activity strings go to `ios/FlightActivity/Localizable.xcstrings`, widget strings to `ios/FlyTrackWidget/Localizable.xcstrings`) with an `en` entry (when the key uses positional args) and an `hi` `stringUnit` `{ "state": "translated", "value": … }`. Use `%@` / `%lld` in keys and `%1$@` / `%2$@` positional forms in the hi value when there is more than one argument. Keep the file's existing format: 2-space indentation, `" : "` separators, keys inserted at their case-insensitive alphabetical position, and the file ends with `}` **without** a trailing newline. Do not reformat existing entries.
- Hindi: Devanagari for words; flight numbers, IATA codes, gate/belt values and clock times stay ASCII; weekday/month names come from the locale formatter.

Master list (Android key → iOS key (en) → hi). Strings already present on a platform are reused, not duplicated.

| Android key | English (iOS key) | Hindi |
|---|---|---|
| intel_timeline_group_before | Before you fly | उड़ान से पहले |
| intel_timeline_group_at | At %1$s (iOS `At %@`) | %1$s में |
| intel_timeline_group_air | In the air | उड़ान में |
| intel_timeline_sum_checkin_opens | Check-in opens %1$s | चेक-इन %1$s को खुलेगा |
| intel_timeline_sum_checkin_opens_rel | Check-in opens %1$s · %2$s | चेक-इन %1$s को खुलेगा · %2$s |
| intel_timeline_sum_checkin_open | Check-in open | चेक-इन खुला है |
| intel_timeline_sum_checkin_open_closes | Check-in open · closes %1$s | चेक-इन खुला है · %1$s पर बंद होगा |
| intel_timeline_sum_checkin_opened | Check-in opened | चेक-इन खुल चुका है |
| intel_timeline_sum_checkin_unknown | Check-in time not announced yet | चेक-इन का समय अभी घोषित नहीं हुआ |
| intel_timeline_sum_gate | Gate %1$s | गेट %1$s |
| intel_timeline_sum_gate_terminal | Gate %1$s · Terminal %2$s | गेट %1$s · टर्मिनल %2$s |
| intel_timeline_sum_gate_unknown | Gate not announced yet | गेट की घोषणा अभी नहीं हुई |
| intel_timeline_sum_gate_unknown_terminal | Gate not announced yet · Terminal %1$s | गेट की घोषणा अभी नहीं हुई · टर्मिनल %1$s |
| intel_timeline_sum_boarding | Boarding now | बोर्डिंग जारी |
| intel_timeline_sum_boarding_gate | Boarding now · Gate %1$s | बोर्डिंग जारी · गेट %1$s |
| intel_timeline_sum_gate_closed | Gate closed | गेट बंद |
| intel_timeline_sum_gate_closed_gate | Gate %1$s closed | गेट %1$s बंद |
| intel_timeline_sum_planned | Departs %1$s · lands %2$s | प्रस्थान %1$s · लैंडिंग %2$s |
| intel_timeline_sum_min_late | %1$d min late | %1$d मिनट देर |
| intel_timeline_sum_min_early | %1$d min early | %1$d मिनट पहले |
| intel_timeline_sum_lands_in | Lands in %1$s · %2$s | %1$s में लैंडिंग · %2$s |
| intel_timeline_sum_diverted_to | Diverted to %1$s | %1$s की ओर मोड़ी गई |
| intel_timeline_sum_at_gate | At gate %1$s | गेट पर %1$s |
| intel_timeline_sum_belt | Belt %1$s | बेल्ट %1$s |
| intel_timeline_sum_belt_pending | Belt not announced yet | बेल्ट की घोषणा अभी नहीं हुई |
| intel_timeline_sum_belt_after_landing | Belt shown after landing | लैंडिंग के बाद बेल्ट दिखेगा |
| intel_timeline_sum_cancelled | This flight is cancelled | यह उड़ान रद्द हो गई है |
| intel_timeline_expand_all | Expand all | सब खोलें |
| intel_timeline_collapse_all | Collapse all | सब बंद करें |
| intel_timeline_expanded | Expanded | खुला है |
| intel_timeline_collapsed | Collapsed | बंद है |
| intel_timeline_steps_done | %1$d of %2$d done | %2$d में से %1$d पूरे |
| intel_timeline_a11y_expected | expected | अनुमानित |
| intel_timeline_a11y_now | now | अभी |
| intel_timeline_a11y_done | done | पूरा |
| intel_timeline_pro_hint (iOS new) | Pro adds the gate and the delay at each step. | (reuse Android hi text) |
| flights_section_later | Later | बाद में |
| flights_hero_a11y_prefix | Next flight | अगली उड़ान |
| flights_hero_takes_off_in | Takes off in | टेक-ऑफ़ में बाकी |
| flights_hero_takes_off | Takes off | टेक-ऑफ़ |
| flights_hero_lands_in | Lands in | लैंडिंग में बाकी |
| flights_hero_boarding | Boarding | बोर्डिंग |
| flights_hero_days (plurals one/other) | %d day / %d days (iOS: `%lld days` with plural variations) | %d दिन |
| flights_hero_tomorrow | Tomorrow | कल |
| flights_arrival_landed_in | Landed in %1$s · %2$s | %1$s में उतरी · %2$s |
| flights_arrival_from | %1$s from %2$s | %2$s से %1$s |
| flights_arrival_belt_caption | Baggage belt | बैगेज बेल्ट |
| flights_arrival_belt_pending | Belt not announced yet | बेल्ट की घोषणा अभी नहीं हुई |
| flights_arrival_bags_expected | Bags expected ~%1$s | सामान लगभग %1$s तक आएगा |
| flights_arrival_bags_usually | Bags usually arrive about 10 min after the plane reaches the gate | विमान के गेट पर पहुँचने के लगभग 10 मिनट बाद सामान आता है |
| flights_arrival_taxiing | Taxiing to the gate | विमान गेट की ओर जा रहा है |
| flights_arrival_terminal_gate | Terminal %1$s · Arrival gate %2$s | टर्मिनल %1$s · आगमन गेट %2$s |
| flights_arrival_find_belt | Find your belt on the map | मैप पर अपना बेल्ट देखें |
| flights_arrival_a11y | Baggage belt %1$s, Terminal %2$s | बैगेज बेल्ट %1$s, टर्मिनल %2$s |
| flights_arrival_a11y_pending | Baggage belt not announced yet | बैगेज बेल्ट की घोषणा अभी नहीं हुई |
| flights_arrival_announce | Your bags: belt %1$s | आपका सामान: बेल्ट %1$s |
| flights_your_trip | Your trip | आपकी यात्रा |
| flights_empty_add_by_number (calendarimport_none_add_number) | Add a flight by number | फ़्लाइट नंबर से जोड़ें |
| calendarimport_none_title | No flights in your calendar | आपके कैलेंडर में कोई उड़ान नहीं मिली |
| settings_group_account | Account & plan | खाता और प्लान |
| settings_group_alerts | Alerts & notifications | अलर्ट और नोटिफ़िकेशन |
| settings_group_imports | Imports & calendar | इम्पोर्ट और कैलेंडर |
| settings_group_privacy | Friends & privacy | दोस्त और प्राइवेसी |
| settings_group_travel | Travel tools | यात्रा टूल |
| settings_group_appearance | Appearance & language | रूप और भाषा |
| settings_sum_free_plan | Free plan | मुफ़्त प्लान |
| settings_sum_alerts_on | %1$d of %2$d on | %2$d में से %1$d चालू |
| settings_sum_quiet | Quiet %1$s–%2$s | शांत समय %1$s–%2$s |
| settings_sum_notifications_off | Notifications are off | नोटिफ़िकेशन बंद हैं |
| settings_sum_connected | Connected: %1$s | जुड़े हुए: %1$s |
| settings_sum_imports_default | Calendar, Gmail, TripIt and email | कैलेंडर, Gmail, TripIt और ईमेल |
| settings_source_calendar / _gmail / _tripit / _email | Calendar / Gmail / TripIt / Email | कैलेंडर / Gmail / TripIt / ईमेल |
| settings_sum_privacy | Friends, family and Passport sharing | दोस्त, परिवार और पासपोर्ट शेयरिंग |
| settings_sum_crew_on | Crew mode on | क्रू मोड चालू |
| settings_sum_travel_default | Crew mode and planes near me | क्रू मोड और आसपास के विमान |
| settings_app_language | App language | ऐप की भाषा |
| settings_app_language_hint | Opens your phone's settings | फ़ोन की सेटिंग खुलेगी |
| settings_journey_before | Before you fly | उड़ान से पहले |
| settings_journey_air | In the air | उड़ान में |
| settings_journey_after | After landing | लैंडिंग के बाद |
| settings_journey_disruptions | Disruptions | रुकावटें |
| settings_journey_pro | Pro | Pro |
| settings_alert_always_sound | Always makes a sound | हमेशा आवाज़ के साथ |

On iOS, keys that are identical in English (e.g. "Before you fly" used by the timeline and by settings, "Belt not announced yet") are one xcstrings entry.

---

## 11. Acceptance checklist (each builder ticks their platform)

- [ ] 6E 331 on home appears **once** (hero); the "Later"/"Upcoming" caption is hidden when empty; one flight never shows the empty state.
- [ ] Detail timeline is a 4-group tree. 11 days out, only "Before you fly" is open and reads `Check-in opens Thu, 10 Dec · 10:20 · in 9 days`. The check-in child row shows `Thu, 10 Dec · 10:20`, and its note shows `Closes Sat, 12 Dec · 09:20`. There is no "Scheduled" row and no "Expected" word visually.
- [ ] Expand/collapse animates (instant with Reduce Motion / animator scale 0). VoiceOver/TalkBack read the header as a button with expanded/collapsed state and the summary.
- [ ] No deep green or terracotta remains (grep in 2.1 is clean); dark mode is midnight; no gold or champagne anywhere.
- [ ] Status pills use the new tints; landed uses the pearl/midnight tone; small text meets AA.
- [ ] A landed flight shows the huge belt number on home and at the top of detail; the pending states read correctly; the reveal plays once with a haptic.
- [ ] Live Activity lock screen shows the big belt after landing (iOS).
- [ ] Settings top level has a profile header, six rows with icons and summaries, and a version footer; every old option is reachable in exactly one subscreen.
- [ ] Detail order follows `detailSectionOrder`; "Your trip" groups booking, calendar, friends and share.
- [ ] The developer banners are DEBUG-only.
- [ ] All tests in section 9 pass (Android) / are written and self-reviewed (iOS). Translations check passes; xcstrings files parse.

## 12. Open issues known at spec time

- **O1**: The server (`supabase/functions/_shared/notify.ts` `liveActivityDone`) and iOS `ContentState.isDone` end the Live Activity as soon as a belt is known, with a linger. A later belt change therefore cannot update the lock screen. Fixing this needs a coordinated backend + iOS change, which is out of scope for this pass.
- **O2**: The Android `Flight` model has no on-block or runway timestamps, so Android's `arrivalMoment` uses the 60-minute-after-landing fallback and cannot show "Bags expected ~HH:mm". Adding those fields means a parser/model change, which is out of scope.
- **O3**: `TimelineKey.diverted` is arrival-side on Android (`atArrival`) but departure-side on iOS (`isArrivalSide`). This pass leaves both as they are (the diverted row has no time today). Align them in a later pass.
