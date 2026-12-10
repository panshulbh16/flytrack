# FlightNudge UI pass: "user friendly" (binding)

> **English only since 2026-12-01: Hindi/Hinglish removed; ignore Hindi columns below.** FlightNudge is a worldwide flight tracker and ships in English for now. Alerts are always English (`profiles.alert_language` is kept for old builds and is always `en`, migration `20261202000041_english_only.sql`). `values-hi`, the iOS `hi` localizations, the alert-language setting and `scripts/check-android-translations.py` no longer exist.

Status: binding for the two parallel builders (iOS, Android). Branch `feat/ui-lively`, on top of the Midnight & Pearl pass (`docs/UI_LIVELY_SPEC.md`).
Where the two documents disagree, **this one wins**. Typography in `UI_LIVELY_SPEC.md` 2.2 has been rewritten to match section 1 below.

Owner ask (binding, verbatim): **"Don't keep confusing fonts. Make the whole app user friendly."**

What this means in practice:

1. **One font: the phone's own.** iOS uses SF Pro through `Font.TextStyle` with Dynamic Type. Android uses the default system sans (Roboto) through `MaterialTheme.typography`, sized in `sp`. Instrument Serif and DM Sans leave both apps. There is no italic anywhere. Hierarchy comes only from size and weight (regular, medium, semibold, bold). Times and numbers use tabular digits.
2. **Plain words.** No aviation jargon. One name for each thing, the same on both platforms and in both languages.
3. **Nobody gets stuck.** Every empty, loading, offline and error state says what happened and gives one clear next step. Destructive actions ask first. Tap targets are at least 44 pt / 48 dp.
4. **A short first-run tour** (3 cards, skippable, shown once) that ends on the existing "Find my flights" action.

Not in scope: backend (`supabase/**`), wire formats, pricing rules, feature gates (Pro / crew mode), the palette (Midnight & Pearl stays exactly as it is), the Live Activity end rule, and new third-party dependencies. Removing a dependency is allowed (1.6).

---

## 0. Ownership and order of work

| Builder | Owns | Must not edit |
|---|---|---|
| iOS | `ios/**` (FlyTrack, FlyTrackCore + tests, FlightActivity, FlyTrackWidget, FlyTrackWatch, FlyTrackWatchComplication, ShareExtension, project.yml, Info.plists, all `Localizable.xcstrings`, `ios/ARCHITECTURE.md`) | `android/**`, `supabase/**`, `docs/**`, `web/**` |
| Android | `android/**` (app, **wear**, `gradle/libs.versions.toml`, `app/build.gradle.kts`, `android/ARCHITECTURE.md`) | `ios/**`, `supabase/**`, `docs/**`, `web/**` |

The exact files per platform are listed at the end of each section and collected in section 10.

Order of work (each step should compile and pass tests before the next):

1. Pure logic and tests: `FirstRunTour` decision (7.4), the copy and font guard tests (9).
2. Typography swap (section 1). This is a global, mechanical step.
3. Strings: glossary and jargon replacements (sections 2 and 3), English and Hindi together.
4. Destructive-action confirmations (5) and tap targets (4).
5. Empty, loading, offline and error states (6).
6. First-run tour UI (7).
7. Settings explanations (8.1) and accessibility labels (8.2).

If time runs short, cut from the bottom. Steps 1-4 are must-haves.

---

## 1. Typography: the system font only

### 1.1 New type tokens (replaces `UI_LIVELY_SPEC.md` 2.2)

All text scales with Dynamic Type (iOS) or uses `sp` (Android). There is no italic. Section captions use **sentence case**, with no uppercase and no letter-spacing: uppercase is harder to read, and Devanagari has no case anyway.

| Token | iOS (`FlyFont`) | Android (`Type.kt`) | Use |
|---|---|---|---|
| display | `.largeTitle.weight(.bold)` (system nav bar large title) | `displaySmall` 34/40 Bold | screen titles "My flights", "Settings" |
| title1 | `.title.weight(.bold)` | `headlineMedium` 28/34 Bold | hero route "Bengaluru → Bareilly" |
| title2 | `.title2.weight(.semibold)` | `headlineSmall` 22/28 SemiBold | detail header route, empty/error headline, sheet titles |
| title3 | `.title3.weight(.semibold)` | `titleLarge` 20/26 SemiBold | card titles (Passport, Paywall, Gmail, P4 notices) |
| statusWord | `.title3.weight(.semibold)` | `statusWord` 22/28 SemiBold | "Delayed", "On time" on a card (was italic serif) |
| statusWordSmall | `.headline` | `statusWordSmall` 17/22 SemiBold | status word in list rows and widgets |
| headline | `.headline` (17 semibold) | `titleMedium` 17/24 SemiBold | row titles, group headers |
| body | `.body` | `bodyLarge` 16/24 Normal | |
| callout | `.callout` | `bodyMedium` 15/22 Normal | summaries |
| subheadline | `.subheadline` | `titleSmall` 14/20 Medium | secondary labels |
| footnote | `.footnote` | `bodySmall` 13/18 Normal | secondary lines |
| caption | `.footnote.weight(.semibold)`, sentence case, slate | `labelMedium` 13/18 SemiBold, letterSpacing 0 | section captions |
| button | `.body.weight(.semibold)` | `labelLarge` 15/20 SemiBold | buttons |
| numeralHero | 64 pt **bold**, tabular, scaled relative to `.largeTitle`, `minimumScaleFactor(0.6)` | 64sp Bold, `tnum` | countdown, gate |
| numeralBelt | 88 pt **bold**, tabular, scaled relative to `.largeTitle`, `minimumScaleFactor(0.5)` | 88sp Bold, `tnum` | "Belt 7" |
| numeralL | 30 pt semibold, tabular, scaled | 30sp SemiBold, `tnum` | hero dep/arr times |
| numeralM | 20 pt semibold, tabular, scaled | 20sp SemiBold, `tnum` | list row time |
| numeral (Android extra) | n/a | 38sp Normal → **SemiBold**, `tnum` | detail times |
| numeralSmall (Android extra) | n/a | 22sp Medium, `tnum` | struck-through old times |

The big belt numeral stays the loudest thing on screen: bold, 88, tabular, with `accessibilityLabel` "Baggage belt 7" (unchanged).

### 1.2 iOS implementation

`ios/FlyTrack/Theme.swift`, `enum FlyFont` (lines 138-154). Replace the four functions:

```swift
enum FlyFont {
    /// The system font at a text style: scales with Dynamic Type. The only way to set type in the app.
    static func text(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        .system(style, weight: weight)
    }
    static let statusWord = Font.title3.weight(.semibold)
    static let statusWordSmall = Font.headline
    static let caption = Font.footnote.weight(.semibold)

    /// Migration shim: keeps the 321 existing `sans(_:weight:relativeTo:)` call sites compiling. The size is
    /// ignored; the text style decides it, so Dynamic Type works. New code calls `text(_:weight:)`.
    static func sans(_ size: CGFloat, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle) -> Font {
        .system(style, weight: weight)
    }
}

/// Big tabular numerals that still follow Dynamic Type (a fixed `.system(size:)` would not).
struct FlyNumeral: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    init(_ base: CGFloat, weight: Font.Weight) {
        _size = ScaledMetric(wrappedValue: base, relativeTo: .largeTitle)
        self.weight = weight
    }
    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight).monospacedDigit())
    }
}
extension View {
    func numeralFont(_ base: CGFloat, weight: Font.Weight = .semibold) -> some View { modifier(FlyNumeral(base, weight: weight)) }
}
```

- **Delete** `FlyFont.serif`, `FlyFont.serifItalic` and `FlyFont.numeral`, so any call site that is left fails to compile. Replace each call site using the mapping below. The 28 `FlyFont.numeral(n)` call sites become `.numeralFont(n)` (bold for 64 and 88). Keep their `.minimumScaleFactor`.
- Mapping for every `serif(...)` / `serifItalic(...)` call site: size ≥ 32 → `.largeTitle.weight(.bold)`; 26-31 → `.title.weight(.bold)`; 22-25 → `.title2.weight(.semibold)`; 18-21 → `.title3.weight(.semibold)`; ≤ 17 → `.headline`. When the text is a status word, use `FlyFont.statusWord` or `statusWordSmall`.
- `FlyCaption` / `IntelCaption` / `FlyTrackWidget` captions drop `.uppercased()` and `tracking(1.2)`. Also remove inline `.uppercased()` on captions, e.g. `P3Screens.swift:517` `String(localized: "Block time").uppercased()`.
- Text-interpolation emphasis (an italic word inside a sentence) becomes **one plain string**, so Hindi word order is free (3.6):
  - `Screens.swift:422-423` `"Which flight are we \(tracking)?"` → `"Which flight do you want to track?"`.
  - `Screens.swift:635-640` `"Is this \(your flight)?"` → `"Is this your flight?"`.
- Nav bar (`FlyTrackApp.swift:32-50`, `styleNavigationBars`): remove the Instrument Serif and DM Sans fonts. Keep only `.foregroundColor: ink` for `largeTitleTextAttributes` and `titleTextAttributes`, so the system's bold SF Pro large title and semibold inline title are used, with Dynamic Type. Update the doc comment.
- **Watch / complication**: replace `design: .rounded` with the default design, so all surfaces use one face. `FlyTrackWatch/FlyTrackWatchApp.swift:123,128` → `.font(.title3.weight(.semibold).monospacedDigit())`, `.font(.title2.weight(.semibold).monospacedDigit())`. `FlyTrackWatchComplication/FlyTrackWatchComplication.swift:71` → `.font(.caption.weight(.semibold).monospacedDigit())`.
- **Live Activity** (`FlightActivity/FlightLiveActivity.swift`) already uses only system text styles. No change, except `.monospaced()` on airport codes (lines 151, 200): keep it (codes, not prose).
- **Share extension**: no custom fonts. No change.

### 1.3 iOS inventory: every custom-font use (to remove)

Bundled files and registration (all go):

| What | Where | Action |
|---|---|---|
| Font files | `ios/FlyTrack/Fonts/InstrumentSerif-Regular.ttf`, `InstrumentSerif-Italic.ttf`, `DMSans.ttf`, `DMSans-Italic.ttf`, `OFL-InstrumentSerif.txt`, `OFL-DMSans.txt` | delete the whole `ios/FlyTrack/Fonts/` folder (licences go with the fonts) |
| App `UIAppFonts` | `ios/FlyTrack/Info.plist:81-87`; `ios/project.yml:119-123` (FlyTrack `info.properties`) | delete the key and array in both (project.yml regenerates the plist, so they must agree) |
| Widget `UIAppFonts` | `ios/FlyTrackWidget/Info.plist:33-39`; `ios/project.yml:246-250` | delete in both |
| Widget sources | `ios/project.yml:222-225` (`- path: FlyTrack/Fonts`, `buildPhase: resources`, excludes `*.txt`) | delete the entry; fix the comment at `project.yml:211` ("Theme.swift and the fonts are shared" → "Theme.swift is shared") |
| Docs | `ios/ARCHITECTURE.md:106` "shares `Theme.swift` and the fonts" | → "shares `Theme.swift`" |

Code (file:line → current → action, using the mapping in 1.2):

| File:line | Current |
|---|---|
| `Theme.swift:139-153` | `FlyFont.serif/serifItalic/sans/numeral` on `.custom("Instrument Serif"/"DM Sans")` → rewrite (1.2) |
| `FlyTrackApp.swift:32-50` | nav bar Instrument Serif + DM Sans → system (1.2) |
| `PassportScreen.swift:106` | `serif(34)` → largeTitle bold |
| `PassportScreen.swift:126,156` | `serifItalic(20)` → title3 semibold |
| `PassportScreen.swift:285` | `serifItalic(22)` → title2 semibold |
| `PassportScreen.swift:377,382,425,458,464,479,491,497` | `.custom("DM Sans", fixedSize: 7…24)` on the Year in Review share card → `.system(size: same, weight: same)` (a rendered image, so fixed sizes are fine) |
| `PassportScreen.swift:390` | `.custom("Instrument Serif", fixedSize: 64/46)` → `.system(size: same, weight: .bold).monospacedDigit()` |
| `PassportScreen.swift:395` | `.custom("Instrument Serif", fixedSize: 30).italic()` → `.system(size: 30, weight: .semibold)` |
| `P3Screens.swift:102,104,372,399,406` | `serif(24)` → title2 semibold |
| `HeroViews.swift:47` | `serif(30)` route → title (title1) bold |
| `HeroViews.swift:56` | `isWord ? serif(30) : numeral(64)` → `isWord ? .title.bold : .numeralFont(64, weight: .bold)` |
| `HeroViews.swift:64` | `serif(24)` unit ("days") → title2 semibold, muted |
| `CalendarImportScreens.swift:78` | `serif(28)` → title bold |
| `CalendarImportScreens.swift:143,583` | `serif(34)` → largeTitle bold |
| `CalendarImportScreens.swift:222` | `serif(24)` → title2 semibold |
| `CalendarImportScreens.swift:269` | `serif(30)` → title bold |
| `CalendarImportScreens.swift:791` | `serif(22)` promo title → title2 semibold |
| `CalendarImportScreens.swift:883` | `serifItalic(22)` → title2 semibold |
| `IntelScreens.swift:191` | `serifItalic(28)` → title bold |
| `IntelScreens.swift:239,511` | `serifItalic(22)` → title2 semibold |
| `Wave2Screens.swift:174` | `serifItalic(30)` → title bold |
| `Wave2Screens.swift:229` | `serifItalic(26)` → title bold |
| `Wave2Screens.swift:249` | `serifItalic(20)` → title3 semibold |
| `Wave2Screens.swift:392` | `serif(30)` → title bold |
| `SettingsPages.swift:86` | `serif(26)` avatar initial → title bold |
| `P4Screens.swift:105` | `serifItalic(24)` (P4Notice title) → title2 semibold |
| `P4Screens.swift:646` | `serifItalic(22)` → title2 semibold |
| `AirportHealthCard.swift:51` | `serifItalic(19)` → title3 semibold |
| `FlightMapView.swift:130` | `serifItalic(14)` → headline |
| `FlightUI.swift:171` | `tone == .estimated ? serifItalic(16) : sans(13, .medium)` → always `.footnote.weight(.medium)`; "Expected" is said by the word, not the style |
| `FlightUI.swift:519` | `serifItalic(wordSize)` status word → `FlyFont.statusWord` (or `statusWordSmall` for the small size) |
| `FlightUI.swift:704` | `serifItalic(24)` → title2 semibold |
| `Screens.swift:270,958` | `serif(24)` → title2 semibold |
| `Screens.swift:422-423` | serif + italic emphasis "Which flight are we *tracking*?" → one plain string, largeTitle bold (1.2) |
| `Screens.swift:439` | `serifItalic(18)` prefill notice → headline |
| `Screens.swift:635-640` | serif + italic "Is this *your flight*?" → one plain string, title bold |
| `Screens.swift:1035` | `serifItalic(18)` → headline |
| `Screens.swift:1047,1231,1236,1446` | `serifItalic(20)` → title3 semibold |
| `Motion.swift:359,375,400,404` | `#Preview` sample text in serif/serifItalic → system (previews must compile once the functions are gone) |
| `GmailScreens.swift:74,79` | `serifItalic(20)` → title3 semibold |
| `FriendsScreen.swift:242` | `serifItalic(18)` → headline |
| `FriendsScreen.swift:278` | `serifItalic(28)` → title bold |
| `PaywallScreen.swift:19` | `serif(34)` → largeTitle bold |
| `PaywallScreen.swift:22,148,218` | `serifItalic(20/22)` → title3 / title2 semibold |
| `FlyTrackWidget/FlyTrackWidget.swift:119,151,273` | `serifItalic(20)` → `FlyFont.statusWord` (119, 151), title3 semibold (273) |
| `FlyTrackWatch/FlyTrackWatchApp.swift:123,128`; `FlyTrackWatchComplication.swift:71` | `design: .rounded` → default design (1.2) |

`FlyFont.sans` stays as a shim (321 call sites, 21 files). It needs no per-site change, because the shim now returns the system font at the call site's `relativeTo:` style.

### 1.4 Android implementation

`android/app/src/main/kotlin/app/flytrack/ui/theme/Type.kt` (whole file):

- Delete `fontProvider`, `instrumentSerif`, `dmSans`, `InstrumentSerifFamily`, `DmSansFamily` and the `googlefonts` imports.
- One helper: `private fun sys(size: Int, lineHeight: Int, weight: FontWeight = FontWeight.Normal) = TextStyle(fontFamily = FontFamily.Default, fontWeight = weight, fontSize = size.sp, lineHeight = lineHeight.sp, fontFeatureSettings = "tnum")`. Never set `letterSpacing` (0 everywhere) and never set `fontStyle`.
- `FlyTrackTypography`: displayLarge 57/64 Bold, displayMedium 45/52 Bold, displaySmall 34/40 Bold, headlineLarge 32/40 Bold, headlineMedium 28/34 Bold, headlineSmall 22/28 SemiBold, titleLarge 20/26 SemiBold, titleMedium 17/24 SemiBold, titleSmall 14/20 Medium, bodyLarge 16/24, bodyMedium 15/22, bodySmall 13/18, labelLarge 15/20 SemiBold, labelMedium 13/18 SemiBold, labelSmall 12/16 Medium (no tracking).
- `FlyTrackExtraType` per 1.1: `statusWord` 22/28 SemiBold, `statusWordSmall` 17/22 SemiBold, `caption` = labelMedium, `numeralHero` 64/68 Bold, `numeralBelt` 88/92 Bold, `numeralL` 30/36 SemiBold, `numeralM` 20/26 SemiBold, `numeral` 38/44 SemiBold, `numeralSmall` 22/28 Medium. Update the KDoc (no "serif", no "italic", no "DM Sans").
- `SectionCaption` (`ui/components/Primitives.kt`): stop upper-casing. Grep `uppercase()` on caption text in callers and remove it.
- Because the Material `display*` / `headline*` slots change family, the 21 `typography.display*/headline*` call sites (19 files) need **no edit**.

### 1.5 Android inventory: every custom-font and italic use (to remove)

Android never bundled font files (`res/font/` does not exist). The fonts are **downloadable Google Fonts**.

| File:line | Current | Action |
|---|---|---|
| `ui/theme/Type.kt:12-42,47-52,64-69,88-90,107-108` | GoogleFont provider, Instrument Serif (incl. italic) + DM Sans families, serif display/headline styles, italic `statusWord*` | rewrite (1.4) |
| `res/values/font_certs.xml` | Google Fonts provider certificates (`R.array.com_google_android_gms_fonts_certs`), used only by Type.kt | delete |
| `app/build.gradle.kts:102` | `implementation(libs.compose.ui.text.google.fonts)` | delete (dependency removal is allowed) |
| `gradle/libs.versions.toml:60` | `compose-ui-text-google-fonts` | delete |
| `ui/components/Primitives.kt:199` | KDoc "in italic serif" (StatusWord) | update the comment; the style comes from the token |
| `ui/components/Primitives.kt:328` | KDoc "serif display title" (FlyTrackTopBar `large`) | update the comment |
| `feature/addflight/AddFlightForm.kt:64-77` | `emphasised()` adds an italic + accent span on the key word | delete `emphasised`; the headline becomes one plain string (3.6) |
| `feature/billing/ui/PaywallScreen.kt:145` | `headlineSmall.copy(fontStyle = Italic)` | drop `.copy(...)` |
| `feature/passport/PassportRoute.kt:220` | `bodyMedium.copy(fontStyle = Italic)` | drop the italic and use `bodyMedium` |
| `feature/passport/YearInReviewCard.kt:38-39,104-105,126,131` | `DmSansFamily` / `InstrumentSerifFamily`, italic 30 | `FontFamily.Default`; 64 → Bold tabular; 30 → SemiBold, not italic |
| `feature/widget/NextFlightWidget.kt:199,247` | Glance `fontStyle = Italic, fontFamily = FontFamily.Serif` | remove both; add `fontWeight = FontWeight.Medium` |
| `feature/flights/presentation/FlightCardUiModel.kt:18`, `feature/flights/ui/FlightCard.kt:126` | KDoc "italic serif" | update the comment |
| `res/values/strings_flights.xml:53`, `res/values-hi/strings_flights.xml:49` | XML comment "shown in italic serif" | update the comment |
| `wear/src/main/res/layout/activity_next_flight.xml:26` | `android:fontFamily="serif"` | delete; add `android:textStyle="bold"` |
| `android/ARCHITECTURE.md:78-79,499` | font certs; "DM Sans … downloadable Google Fonts" | rewrite: "System font (Roboto), tabular numerals; no downloadable fonts" |

Keep: `FontFamily.Monospace` for gift codes (`GiftRoutes.kt:92,214`, `GiftShopPane.kt:216`). It is a system face and keeps codes like `ABCD-EFGH` unambiguous. Also keep `MapLabelBitmaps.kt:33` `Typeface.SANS_SERIF`, which is the system font.

### 1.6 Out of the apps but noted

`web/**` and `docs/design-brief.md` / `docs/HANDOFF.md` still describe Instrument Serif + DM Sans. Those are the web share page and history docs. They are out of scope for the app builders. Updating them is a separate decision for the owner (open issue U1).

---

## 2. Glossary: one word per thing (EN / HI)

Builders use these words in **every** new or changed string. Section 3 lists the strings that break the glossary today.

| Concept | English (use) | Hindi (use) | Do not use |
|---|---|---|---|
| start following a flight | **Track** (button), "Track flight" (a11y: "Track %1$s from %2$s to %3$s") | **ट्रैक करें** | "Follow", "Track this flight", "Add" (for tracking) |
| state after tracking | **Tracking** | **ट्रैक हो रही है** | "You're tracking this", "Already tracked", "Now tracking", "following" |
| stop following | **Stop tracking** | **ट्रैक करना बंद करें** | "Untrack", "Remove" (for a tracked flight) |
| archive (Android only, see 3.5) | **Hide from my list** | **मेरी सूची से छिपाएँ** | "Archive", "आर्काइव" |
| plane | **plane** (prose) | **विमान** | "aircraft" in prose, "प्लेन" |
| flight | flight | **फ़्लाइट** (one trip); **उड़ान** only for "in the air" / Passport flown counts | mixing both for the same thing |
| registration | **Plane registration** (e.g. VT-ANB) | **विमान का रजिस्ट्रेशन** | "Tail number", "Registration", "टेल नंबर" |
| plane model code | **Model code** (e.g. A20N) | **मॉडल कोड** | "ICAO type" |
| the plane's previous flight (Pro) | **Where's my plane** | **मेरा विमान कहाँ है** | "Inbound aircraft", "inbound-plane", "Incoming plane" |
| pushback / off-block | **Leaves the gate** / **Left the gate** | **गेट से निकलेगी** / **गेट से निकली** | "Pushback", "Off-block" |
| on-block | **Reached the gate** | **गेट पर पहुँची** | "On-block", "At the gate" (as a step name; keep "At gate 12" for the gate number) |
| taxi out / in | **Gate to take-off** / **Landing to gate** | **गेट से टेक-ऑफ़ तक** / **लैंडिंग से गेट तक** | "Taxi out", "Taxi in", "टैक्सी-आउट" |
| block time (crew mode only) | **Gate to gate** (crew surfaces may add "(block)") | **गेट से गेट तक** | bare "Block time" outside crew mode |
| take-off | **Take-off** | **टेक-ऑफ़** | "Takeoff" |
| scheduled / estimated / actual (times) | **Planned** / **Expected** / **Actual** | **तय** / **अनुमानित** / **असल** | "Scheduled" for a time, "Estimated" |
| status word for a not-yet-live flight | **Scheduled** (status pill only) | **तय समय पर** | |
| booking reference | **PNR** (first use in a form: "PNR (booking code)") | **PNR** | "booking reference" |
| part of a multi-stop flight number | **part** ("Part 1 of 2") | **हिस्सा** | "leg", "hop", "पड़ाव" |
| data refresh from a service | **Update** ("Update now", "Last updated 10:20") | **अपडेट** | "Sync", "सिंक" |
| calendar subscription | **Calendar link** | **कैलेंडर लिंक** | "feed", "फ़ीड" |
| account | account | **खाता** | "अकाउंट" |
| free plan | **Free plan** | **मुफ़्त प्लान** | "फ़्री" |
| guest | **Guest on this phone** | **इस फ़ोन पर मेहमान** | "Anonymous account" |
| appearance | Appearance | **रूप** | "दिखावट" |
| online ticket reading | **Read tickets online** | **टिकट ऑनलाइन पढ़ें** | "cloud reading", "क्लाउड" |
| planes near me / radar | **Planes near me**; airport view **Planes at %1$s** | **आसपास के विमान**; **%1$s पर विमान** | "Ground radar" |
| terminal | **Terminal 2** (a11y and prose) | **टर्मिनल 2** | "T2" in a11y labels (allowed visually in compact widgets) |
| retry | **Try again** | **फिर से कोशिश करें** | "फिर कोशिश करें", "दोबारा" |
| settings | Settings | **सेटिंग्स** | "सेटिंग" |

Hindi style: simple spoken Hindi in Devanagari. Common English loanwords stay in Devanagari when people say them that way (फ़्लाइट, गेट, बेल्ट, टेक-ऑफ़, लैंडिंग, चेक-इन, बोर्डिंग, अलर्ट). Flight numbers, IATA codes, gate/belt values and times stay ASCII, as in `UI_LIVELY_SPEC.md` 10.

---

## 3. Strings to change (EN + HI)

Rules for both builders:

- **Android**: change the value in `values/strings_*.xml`, keep the key name and placeholders. (English only since 2026-12-01: there is no `values-hi` and no translation check script.)
- **iOS**: the key **is** the English text. To change English, add a new key (en entry when it has positional args, plus a `hi` `stringUnit` `translated`), switch every `String(localized:)` call site to it, then delete the old key **only if** a grep finds no other user. Keep the format: 2-space indent, `" : "`, case-insensitive alphabetical insertion, no trailing newline (`UI_LIVELY_SPEC.md` 10). Validate with `python3 -c "import json;json.load(open(p))"`. A hi-only change edits the hi value in place.
- The same English text in two iOS catalogs (app, `FlightActivity`, `FlyTrackWidget`, `FlyTrackWatch`, `FlyTrackWatchComplication`) changes in **each** catalog that has it.

### 3.1 Timeline and flight facts (jargon)

| Android key (file) | iOS key / call site | Current EN | Current HI | New EN | New HI |
|---|---|---|---|---|---|
| `intel_timeline_pushback` (strings_intel) | `"Pushback"` (`TimelineTreeView.swift:440`) | Pushback | पुशबैक | Leaves the gate | गेट से निकलेगी |
| `intel_timeline_takeoff` | `"Takeoff"` (`TimelineTreeView.swift:441`) | Take-off / **Takeoff** (iOS) | टेक-ऑफ़ | Take-off | टेक-ऑफ़ |
| `intel_timeline_gate_assigned` | `"Gate assigned"` | Gate assigned | गेट तय हुआ | Gate announced | गेट की घोषणा हुई |
| `intel_timeline_at_gate` | `"At the gate"` | At the gate | गेट पर / गेट पर पहुँच गई (iOS) | Reached the gate | गेट पर पहुँची |
| `intel_timeline_scheduled` | `"Scheduled"` (timeline row) | Scheduled | तय समय / निर्धारित (iOS) | Planned times | तय समय |
| `intel_timeline_diverted` | `"Diverted"` | Diverted | डायवर्ट / डायवर्ट हुई | Diverted | दूसरे एयरपोर्ट पर मोड़ी गई |
| `intel_fact_taxi_out` | `"Taxi out %lld min"` (`TimelineTreeView.swift:456`) | Taxi out %1$s | टैक्सी-आउट %1$s / टैक्सी आउट %lld मिनट | Gate to take-off %1$s (iOS `Gate to take-off %lld min`) | गेट से टेक-ऑफ़ तक %1$s (iOS `गेट से टेक-ऑफ़ तक %lld मिनट`) |
| `intel_fact_taxi_in` | `"Taxi in %lld min"` | Taxi in %1$s | टैक्सी-इन %1$s | Landing to gate %1$s (iOS `Landing to gate %lld min`) | लैंडिंग से गेट तक %1$s (iOS `… %lld मिनट`) |
| `intel_taxi_out` | `"Typical taxi out at %@: %lld min"` | Typical taxi out at %1$s: %2$s | %1$s पर आम टैक्सी-आउट: %2$s | Usually from gate to take-off at %1$s: %2$s | %1$s पर गेट से टेक-ऑफ़ तक आम तौर पर: %2$s |
| `intel_taxi_in` | `"Typical taxi in at %@: %lld min"` | Typical taxi in at %1$s: %2$s | %1$s पर आम टैक्सी-इन: %2$s | Usually from landing to gate at %1$s: %2$s | %1$s पर लैंडिंग से गेट तक आम तौर पर: %2$s |
| `intel_taxi_slow` | (iOS equivalent if present) | up to %1$s on a slow day | भीड़ वाले दिन %1$s तक | up to %1$s on a busy day | भीड़ वाले दिन %1$s तक |
| — | `"Taxi times"` (IntelScreens) | Taxi times | टैक्सी का समय | Time on the ground | ज़मीन पर लगने वाला समय |
| `intel_timeline_block` | `"Block time"` (`P3Screens.swift:517`, crew) | Block time %1$s | ब्लॉक टाइम %1$s | Gate to gate %1$s | गेट से गेट तक %1$s |
| — | `"Off-block %@"` (`P3Screens.swift:528`) | Off-block %@ | ऑफ़-ब्लॉक %@ | Left the gate %@ | गेट से निकली %@ |
| — | `"On-block %@"` (`P3Screens.swift:531`) | On-block %@ | ऑन-ब्लॉक %@ | Reached the gate %@ | गेट पर पहुँची %@ |
| — | `"Shown once off-block and on-block times are known."` | (same) | ऑफ़-ब्लॉक और ऑन-ब्लॉक … | Shown once the plane has left and reached the gate. | विमान के गेट से निकलने और गेट पर पहुँचने के बाद दिखेगा। |
| — | `"Block hours"` (Passport, crew) | Block hours | ब्लॉक घंटे | Gate-to-gate hours | गेट से गेट तक के घंटे |
| `social_crew_message` | `"For pilots and cabin crew: … block times instead of flight times."` | …flights show block times and Passport counts block hours. | …ब्लॉक टाइम… ब्लॉक घंटे… | For pilots and cabin crew: check-in, boarding and when-to-leave alerts are muted, Pro offers are hidden, and times are counted gate to gate (block time). | पायलट और केबिन क्रू के लिए: चेक-इन, बोर्डिंग और कब निकलें वाले अलर्ट बंद रहते हैं, Pro ऑफ़र नहीं दिखते, और समय गेट से गेट तक (ब्लॉक टाइम) गिना जाता है। (iOS: same meaning in its own key) |
| `flights_detail_aircraft_reg` | `"Registration %@"` | Tail number / Registration %@ | टेल नंबर / रजिस्ट्रेशन %@ | Plane registration (iOS `Plane registration %@`) | विमान का रजिस्ट्रेशन (iOS `विमान का रजिस्ट्रेशन %@`) |
| `intel_aircraft_icao` | (iOS equivalent row) | ICAO type | ICAO टाइप | Model code | मॉडल कोड |
| `flights_detail_aircraft_type` | — | Type | टाइप | Plane model | विमान का मॉडल |
| `intel_aircraft_swaps` | — | Aircraft changes | विमान में बदलाव | Plane changes | विमान में बदलाव |
| `flights_time_scheduled` | `"Scheduled"` (time label) | Scheduled | निर्धारित | Planned | तय |
| `flights_time_estimated`, `live_estimated` | `"Estimated"` | Estimated | अनुमानित | Expected | अनुमानित |
| `flights_time_actual` | — | Actual | वास्तविक | Actual | असल |
| `flights_word_diverted` | `"Diverted"` (app, FlightActivity, Widget, Watch, Complication) | Diverted | डायवर्ट / डायवर्ट हुई | Diverted | दूसरे एयरपोर्ट पर मोड़ी गई |
| `flights_arrival_taxiing` | `"Taxiing to the gate"` | Taxiing to the gate | विमान गेट की ओर जा रहा है | Heading to the gate | विमान गेट की ओर जा रहा है |
| `radar_title_ground` | `"Ground radar · %@"` | Ground radar · %1$s | ग्राउंड रडार · %1$s | Planes at %1$s | %1$s पर विमान |
| `radar_pro_message` | (iOS equivalent) | See aircraft taxiing at your airport and the planes flying over you, live. | …टैक्सी करते विमान… | See the planes moving at your airport and flying over you, live. | अपने एयरपोर्ट पर चलते विमान और अपने ऊपर से उड़ते विमान लाइव देखें। |
| — (watch/widget/Live Activity) | `"Gate %@ · T%@"` (Widget, Watch, Complication); `"T%@"` (FlightActivity) | T2 | T2 | visual text unchanged (space); **a11y label** says "Gate %1$@, Terminal %2$@" | "गेट %1$@, टर्मिनल %2$@" |

The a11y words `intel_timeline_a11y_expected` ("expected") and iOS `"expected"` stay. They now match the visible "Expected".

### 3.2 "Where's my plane" (one name for the Pro inbound feature)

| Android key | iOS key | Current EN | Current HI | New EN | New HI |
|---|---|---|---|---|---|
| `billing_benefit_inbound_title`, `settings_alert_inbound` | `"Where's my plane"` | Where's my plane | मेरा प्लेन कहाँ है (A) / मेरा विमान कहाँ है (iOS) | Where's my plane | मेरा विमान कहाँ है |
| `billing_benefit_inbound_body` | same text | See the aircraft's previous leg and when it really reaches your gate. | विमान की पिछली उड़ान देखें… | See your plane's earlier flight and when it really reaches your gate. | अपने विमान की पिछली फ़्लाइट देखें और जानें कि वह असल में आपके गेट पर कब पहुँचेगा। |
| — | `"Inbound aircraft"`, `"Inbound aircraft (Pro)"` | Inbound aircraft | आने वाला विमान | Where's my plane / Where's my plane (Pro) | मेरा विमान कहाँ है / मेरा विमान कहाँ है (Pro) |
| — | `"Pro can see whether the inbound aircraft is running late."` | (same) | … | Pro can see whether your plane's earlier flight is running late. | Pro देख सकता है कि आपके विमान की पिछली फ़्लाइट लेट है या नहीं। |
| — | `"The inbound aircraft has landed."` | (same) | आने वाला विमान लैंड हो गया है। | Your plane has landed here. | आपका विमान यहाँ लैंड हो गया है। |
| — | `"Your inbound plane is on time."` | (same) | आपका आने वाला विमान समय पर है। | Your plane is on time. | आपका विमान समय पर है। |
| `flights_alert_inbound` | (iOS alert title equivalent) | Incoming plane running late | आने वाला प्लेन लेट है | Your plane is running late | आपका विमान लेट चल रहा है |
| `flights_pro_inbound` | (equivalent) | Your plane is coming in as %1$s from %2$s. | आपका प्लेन… | Your plane is flying in as %1$s from %2$s. | आपका विमान %2$s से %1$s बनकर आ रहा है। |
| `flights_pro_inbound_unknown`, `flights_pro_teaser`, `billing_teaser_body` | equivalents | "We're following the aircraft…" | "…फ़ॉलो कर रहे हैं…" | "We're keeping an eye on the plane that will fly this route." (teasers: same change of "is following the aircraft" → "is keeping an eye on the plane") | "हम उस विमान पर नज़र रख रहे हैं जो इस रूट पर उड़ेगा।" |
| `billing_settings_free_unlimited` | `"Track as many flights as you like for free. Pro adds inbound-aircraft predictions, late-aircraft alerts and the Live Activity."` | …inbound-aircraft predictions, late-aircraft alerts… | …फ़्री में… | Free plan: track as many flights as you like. Pro adds Where's my plane, late-plane alerts and the live notification (iOS: "…and the Live Activity on your Lock Screen.") | मुफ़्त प्लान: जितनी चाहें उतनी फ़्लाइट्स ट्रैक करें। Pro में "मेरा विमान कहाँ है", विमान लेट होने के अलर्ट और लाइव नोटिफ़िकेशन (iOS: "लॉक स्क्रीन पर Live Activity") भी मिलते हैं। |
| `gift_subtitle` | (equivalent) | …inbound-plane tracking… | …आने वाले विमान की ट्रैकिंग… | Give someone live alerts, Where's my plane and more. You get a code to send them. | किसी को लाइव अलर्ट, "मेरा विमान कहाँ है" और भी बहुत कुछ दें। आपको एक कोड मिलेगा, जिसे आप उन्हें भेज सकते हैं। |
| — | `"Pro predicts how late this flight will be, from its history, your plane's inbound flight, the weather and the airport."` | …your plane's inbound flight… | … | …from its history, your plane's earlier flight, the weather and the airport. | …आपके विमान की पिछली फ़्लाइट… |

Every remaining Hindi "प्लेन" (12 Android strings) becomes "विमान".

### 3.3 Track / Stop tracking / Hide (consistency)

| Android key | iOS key | Current EN | Current HI | New EN | New HI |
|---|---|---|---|---|---|
| `flights_action_track` | — | Track this flight | यह फ़्लाइट ट्रैक करें | Track | ट्रैक करें |
| `addflight_leg_tracked`, `calendarimport_tracked` | `"Already tracked"`, `"Now tracking"` | You're tracking this / Already tracked / Now tracking | आप इसे ट्रैक कर रहे हैं / पहले से ट्रैक हो रही है / अब ट्रैक हो रही है | Tracking | ट्रैक हो रही है |
| `calendarimport_status_tracked` | `"Now tracking"` | Now tracking | अब ट्रैक हो रही है | Tracking | ट्रैक हो रही है |
| `calendarimport_banner_tracked` | `"Now tracking %@"` | Now tracking %1$s | अब %1$s ट्रैक हो रही है | Tracking %1$s | %1$s ट्रैक हो रही है |
| `search_limit_message` (plural) | — | You're following %1$d flight(s) right now, the most one account can follow at once. Archive or remove… | …फ़ॉलो… आर्काइव करें या हटाएँ… | You're tracking %1$d flight(s), the most one account can track at once. Stop tracking or hide a flight you no longer need, then track this one. | आप %1$d फ़्लाइट(्स) ट्रैक कर रहे हैं, एक खाते में इससे ज़्यादा नहीं हो सकतीं। जिस फ़्लाइट की ज़रूरत नहीं, उसे ट्रैक करना बंद करें या सूची से छिपाएँ, फिर इसे ट्रैक करें। |
| `flights_message_tracking_limit` | `"You've reached the number of flights your plan can track."` | You're following the most flights one account can follow at once. Archive one first. (**HI says "plan", EN says "account"**) | आपके प्लान में… आर्काइव करें। | You're tracking the most flights one account can track. Stop tracking one first. (Android adds "or hide it from your list") | आप एक खाते में ज़्यादा से ज़्यादा फ़्लाइट्स ट्रैक कर रहे हैं। पहले किसी एक को ट्रैक करना बंद करें। |
| `calendarimport_status_tracking_limit` | `"You're tracking the most flights allowed. Archive some first."` | …Archive some first. | …आर्काइव करें। | You're tracking the most flights allowed. Stop tracking one first. | आप ज़्यादा से ज़्यादा फ़्लाइट्स ट्रैक कर रहे हैं। पहले किसी एक को ट्रैक करना बंद करें। |
| — | `"You're tracking a lot of flights. Remove some you no longer need, then try again."` | …Remove some… | …हटाएँ… | You're tracking the most flights allowed. Stop tracking one you no longer need, then try again. | …जिसकी ज़रूरत नहीं, उसे ट्रैक करना बंद करें, फिर से कोशिश करें। |
| `flights_action_archive` | — | Archive | आर्काइव करें | Hide from my list | मेरी सूची से छिपाएँ |
| `flights_message_archived` | — | Flight archived | फ़्लाइट आर्काइव हो गई | Flight hidden from your list | फ़्लाइट आपकी सूची से छिप गई |
| `flights_detail_archived` | `"This flight is archived. It's hidden from your list and its alerts are off."` | (same) | यह फ़्लाइट आर्काइव है… | This flight is hidden from your list, and its alerts are off. | यह फ़्लाइट आपकी सूची से छिपी है, और इसके अलर्ट बंद हैं। |
| `flights_action_restore` | — | Restore flight | फ़्लाइट वापस लाएँ | Show in my list again | सूची में फिर दिखाएँ |
| `airporthealth_source` | (equivalent) | …Delays: flights FlightNudge follows. | …फ़ॉलो करता है। | …Delays: flights FlightNudge tracks. | …एयरबॉर्न जिन फ़्लाइट्स को ट्रैक करता है। |
| `addflight_results_headline_legs` (plural) | `"One flight number can cover several hops. Track the one you're on."` | This flight has %1$d leg(s). Pick %2$s. / …several hops… | …हिस्सा/हिस्से… / …पड़ाव… | This flight number has %1$d part(s). Pick %2$s. / One flight number can have several parts. Track the one you're on. | इस फ़्लाइट नंबर के %1$d हिस्से हैं। %2$s चुनें। / एक फ़्लाइट नंबर के कई हिस्से हो सकते हैं। जिसमें आप हैं, उसे ट्रैक करें। |
| `calendarimport_leg_of` | `"Leg %lld of %lld"` | Leg %1$d of %2$d from one calendar event / Leg %lld of %lld | …पड़ाव… / …फ़्लाइट | Part %1$d of %2$d from one calendar event / Part %lld of %lld | एक कैलेंडर इवेंट के %2$d में से हिस्सा %1$d / %2$lld में से हिस्सा %1$lld |
| `calendarimport_issue_stated_times` | (equivalent) | …times for this leg… | …इस पड़ाव… | …times for this part… | …इस हिस्से… |

"Stop tracking" / `flights_action_untrack` / `flights_message_untracked` are already consistent. Keep them.

### 3.4 Sync, feed, provider, cloud, account (Settings and imports)

| Android key | iOS key | Current EN | Current HI | New EN | New HI |
|---|---|---|---|---|---|
| `tripit_sync_now` | `"Sync now"` | Sync now | अभी सिंक करें | Update now | अभी अपडेट करें |
| `tripit_last_sync` | `"Last synced %@"` | Last synced %1$s | आखिरी सिंक %1$s / आख़िरी सिंक: %@ | Last updated %1$s | आख़िरी अपडेट: %1$s |
| `tripit_never_synced` | `"First sync running…"` | First sync in progress… | पहला सिंक चल रहा है… | Getting your trips for the first time… | पहली बार आपकी ट्रिप्स ला रहे हैं… |
| — | `"Syncing…"` | Syncing… | सिंक हो रहा है… | Updating… | अपडेट हो रहा है… |
| `tripit_revoked_message`, `tripit_msg_revoked` | `"TripIt access was removed. Connect again to keep your trips in sync."` | …keep your trips in sync. / Connect again to sync. | …सिंक… | TripIt access was turned off. Connect again to keep getting your trips. | TripIt की अनुमति बंद कर दी गई। अपनी ट्रिप्स मिलती रहें, इसके लिए फिर से कनेक्ट करें। |
| `tripit_pro_note` | `"TripIt sync is part of Pro. You can still disconnect TripIt."` | TripIt sync is part of FlightNudge Pro. | TripIt सिंक… | Getting trips from TripIt is part of FlightNudge Pro. | TripIt से ट्रिप्स लाना एयरबॉर्न Pro का हिस्सा है। |
| `tripit_msg_cooldown_generic`, `tripit_msg_cooldown` | `"You just synced. Try again in %lld seconds."` | You just synced… | आपने अभी सिंक किया है… | You just updated. Try again in a minute / in %1$d second(s). | आपने अभी अपडेट किया है। एक मिनट / %1$d सेकंड बाद फिर से कोशिश करें। |
| — | `"TripIt sync is coming soon."` | (same) | TripIt सिंक जल्द आ रहा है। | TripIt is coming soon. | TripIt जल्द आ रहा है। |
| `calendar_message_not_configured` | (equivalent) | The calendar feed isn't available yet. | कैलेंडर फ़ीड अभी उपलब्ध नहीं है। | The calendar link isn't available yet. Try again later. | कैलेंडर लिंक अभी उपलब्ध नहीं है। बाद में फिर से कोशिश करें। |
| `addflight_provider_error_title` | (iOS `Screens.swift:674` uses the message only) | Flight data isn't answering | फ़्लाइट डेटा जवाब नहीं दे रहा | We can't get flight details right now | अभी फ़्लाइट की जानकारी नहीं मिल पा रही |
| `addflight_provider_error_message` | `"We couldn't reach our flight-data source just now. Nothing is wrong with your search: try again in a moment."` | (same) | …फ़्लाइट-डेटा स्रोत… | Your search is fine. Our flight information service isn't answering. Try again in a minute. | आपकी खोज सही है। हमारी फ़्लाइट जानकारी सेवा जवाब नहीं दे रही। एक मिनट बाद फिर से कोशिश करें। |
| `settings_cloud_title` | `"Allow cloud reading when the phone cannot read the ticket"`, `"Allow cloud reading"`, `"Ticket reading"` | Read tickets in the cloud / Allow cloud reading… | टिकट क्लाउड में पढ़ें / क्लाउड रीडिंग… | Read tickets online | टिकट ऑनलाइन पढ़ें |
| `settings_cloud_message` | (iOS footnote equivalent) | When the phone can't read a ticket, send only the extracted text — never the file — to read the flight number. Off unless you turn it on. | … | If your phone can't read a ticket, we send only the words from it (never the file) to find the flight number. Off until you turn it on. | अगर फ़ोन टिकट नहीं पढ़ पाता, तो फ़्लाइट नंबर ढूँढने के लिए हम सिर्फ़ उसके शब्द भेजते हैं (फ़ाइल कभी नहीं)। जब तक आप चालू न करें, यह बंद रहता है। |
| — | `"Cloud reading failed."` | (same) | क्लाउड रीडिंग नहीं हो सकी। | Couldn't read the ticket online. Type the flight number instead. | टिकट ऑनलाइन नहीं पढ़ा जा सका। फ़्लाइट नंबर खुद लिखें। |
| — | `"You've used today's cloud readings."` | (same) | … | You've used today's online readings. Type the flight number instead. | आज की ऑनलाइन रीडिंग खत्म हो गईं। फ़्लाइट नंबर खुद लिखें। |
| `settings_section_alerts` | `"Alerts for flights you add next"` | Default alerts / Alerts for flights you add next | डिफ़ॉल्ट अलर्ट / … | Alerts for new flights | नई फ़्लाइट्स के अलर्ट |
| `settings_section_appearance` | `"Appearance"` | Appearance | दिखावट | Appearance | रूप |
| — | `"Anonymous account on this phone"` | (same) | इस फ़ोन पर बिना नाम वाला अकाउंट | Guest on this phone | इस फ़ोन पर मेहमान |
| — | `"Signed out. A new anonymous account is ready."` | (same) | …अकाउंट… | Signed out. You're now a guest on this phone. | साइन आउट हो गया। अब आप इस फ़ोन पर मेहमान हैं। |
| — | `"Notifications are provisional."` | (same) | … | Alerts arrive quietly. Turn on full alerts in Settings so you hear gate changes. | अलर्ट चुपचाप आते हैं। गेट बदलने की आवाज़ सुनने के लिए सेटिंग्स में पूरे अलर्ट चालू करें। |
| — | `"Checking push…"`, `"Push is configured."` | (same) | पुश … | Checking alerts… / Alerts can reach this phone. | अलर्ट जाँच रहे हैं… / इस फ़ोन पर अलर्ट आ सकते हैं। |
| `settings_health_permission` | — | Permission | अनुमति | Notifications allowed | नोटिफ़िकेशन की अनुमति |
| `settings_health_battery` | — | Battery optimisation | बैटरी ऑप्टिमाइज़ेशन | Battery saver for FlightNudge | एयरबॉर्न के लिए बैटरी सेवर |
| `settings_health_battery_restricted` | — | Restricted — alerts may arrive late | रोक लगी है — अलर्ट देर से आ सकते हैं | On — alerts may arrive late. Tap to turn it off. | चालू — अलर्ट देर से आ सकते हैं। बंद करने के लिए टैप करें। |
| `settings_health_battery_ok` | — | Unrestricted | कोई रोक नहीं | Off — alerts arrive on time | बंद — अलर्ट समय पर आते हैं |
| `settings_health_missing` | — | Not created yet | अभी बना नहीं | Not set up yet. Open the app once more. | अभी सेट नहीं हुआ। ऐप एक बार फिर खोलें। |
| (all hi with "अकाउंट", 1 Android + 14 iOS) | | | अकाउंट | | खाता |
| (all hi "फ़्री" as an adjective) | | | फ़्री | | मुफ़्त |

Every string that uses "Live Activity" on iOS keeps it, because that is Apple's name for the feature. Where it first appears in Settings, add "on your Lock Screen" / "लॉक स्क्रीन पर".

### 3.5 Archive on iOS

iOS has no Archive action today: it only shows the "archived" note when Android or the web archived a flight. Adding one would be new behaviour, so this pass only renames the note (3.3). See open issue U3.

### 3.6 Add-flight headline (was italic emphasis)

| Android key | iOS key | Current EN | Current HI | New EN | New HI |
|---|---|---|---|---|---|
| `addflight_headline` + `addflight_headline_key` → replace both with **one new key** `addflight_headline_plain` (delete the two old keys in both locales) | `"Which flight are we %@?"` + `"tracking"` → new key `"Which flight do you want to track?"` (delete both old keys if unused) | Which flight are we *tracking*? | कौन-सी फ़्लाइट ट्रैक करनी है? / हम कौन-सी फ़्लाइट ट्रैक कर रहे हैं? | Which flight do you want to track? | आप कौन-सी फ़्लाइट ट्रैक करना चाहते हैं? |
| — | `"Is this %@?"` + `"your flight"` → new key `"Is this your flight?"` | Is this *your flight*? | क्या यह आपकी फ़्लाइट है? | Is this your flight? | क्या यह आपकी फ़्लाइट है? |

### 3.7 Hindi-only fixes (English unchanged)

| Key (Android / iOS) | Current HI | New HI | Why |
|---|---|---|---|
| iOS `"Track my flight %@ %@ %@→%@ live: %@"` | English text in hi | मेरी फ़्लाइट लाइव ट्रैक करें: %1$@ %2$@ %3$@→%4$@ %5$@ | untranslated (Android `share_text_english` is deliberately English: leave it) |
| `terminalmap_retry` | फिर कोशिश करें | फिर से कोशिश करें | glossary |
| iOS `"Departs %@"` (app catalog, if used with a time) | %@ से रवाना | रवानगी %@ | reads "departs from" (the FlightActivity copy is used with an airport code and stays) |
| `calendarimport_none_title` / `"No flights in your calendar"` | …कोई उड़ान नहीं मिली | …कोई फ़्लाइट नहीं मिली | glossary (फ़्लाइट for a trip) |

---

## 4. Tap targets (minimum 44 pt iOS / 48 dp Android)

| # | Platform | File:line | Now | Fix |
|---|---|---|---|---|
| T1 | iOS | `Theme.swift:157-161` `HitTarget` | `frame(minWidth: 44, minHeight: 44)` only. On `.plain` / `.borderless` buttons the padding around the label is laid out but may not be tappable | add `.contentShape(Rectangle())` after the frame. Verify by hand on these call sites: `CalendarImportScreens.swift:753-756` (Dismiss), `:806-808` (Not now), `GmailScreens.swift:121-126` (Add / Dismiss), `FriendsScreen.swift:215-217` (Compare Passports), `P4Screens.swift:1183-1195` (POI chips). If the outer content shape does not widen the tap area, move frame + contentShape into the label |
| T2 | iOS | `TimelineTreeView.swift:362` `ChildRow` | `.frame(minHeight: 40)`, tappable when it has a destination (`:154`) | `minHeight: 44` |
| T3 | iOS | `TimelineTreeView.swift:43-46` Pro hint | plain footnote, not tappable (Android opens the paywall) | make it a `Button` that opens `shell.paywall` (existing route) with `.hitTarget()`, hidden in crew mode as now. Parity, not a new feature |
| T4 | Android | `feature/intel/TimelineTreeBlock.kt:150-158` Pro hint | clickable `bodySmall` text + 8 dp padding ≈ 34 dp | `.defaultMinSize(minHeight = 48.dp)` before `.clickable` |
| T5 | Android | `feature/intel/TimelineTreeBlock.kt:436-441` child row | clickable row with `height(IntrinsicSize.Min)`, no minimum | `.defaultMinSize(minHeight = 48.dp)` when `onClick != null` |
| T6 | Android | `feature/friends/FriendsRoute.kt:306` "Compare" `TextButton(contentPadding = 0.dp)` | touch is 48 dp (M3 minimum interactive size), visual is cramped | keep the touch size; set `contentPadding = ButtonDefaults.TextButtonContentPadding` |
| T7 | both | Settings rows, flight rows, icon actions | 56 dp / `IconButton` 48 dp / iOS rows 44+ | OK, no change |

Builders also self-check every new control in this pass (tour buttons and page dots, confirmation buttons, state-view buttons) against the minimum.

---

## 5. Destructive actions: confirm first

Same dialog on both platforms: title as a question, one line on what is lost, a destructive confirm button with the same verb as the action, and "Cancel". iOS uses `.confirmationDialog(titleVisibility: .visible)` with `role: .destructive`. Android uses `AlertDialog` with the confirm `TextButton` in the error colour.

| Action | iOS today | Android today | Change |
|---|---|---|---|
| **Stop tracking** (detail) | `Screens.swift:759-772`: **no confirmation** | `FlightDetailScreen.kt:202-215`: confirms | iOS: add a dialog reusing the Android copy (new iOS keys below) |
| **Stop tracking** (list menu / hero menu) | n/a (no list menu) | `FlightsRoute.kt:446-452` → `viewModel.untrack` with only an Undo snackbar; the PNR and seat are deleted | Android: show the same `flights_untrack_confirm_*` dialog before `onUntrack`. Keep the Undo snackbar after |
| Hide from my list (Archive) | n/a | menu + detail, Undo snackbar | no dialog: it is reversible and alerts come back on Undo. Keep the Undo |
| **Sign out** | `SettingsPages.swift:303-309`: **no confirmation** | `SettingsRoute.kt:360-367`: **no confirmation** | both: confirm. A guest who signs out **loses their flights** |
| **Disconnect Gmail** | `GmailScreens.swift:153`: **no confirmation** | `SettingsRoute.kt:458-462`: **no confirmation** | both: confirm |
| **Disconnect TripIt** | `P4Screens.swift:507-511`: confirms | `TripItSettingsSection.kt:163-168`: **no confirmation** | Android: confirm, reusing the iOS copy (new Android keys) |
| Reset calendar link | confirms (`Wave2Screens.swift:507`) | confirms (`CalendarUi.kt:154-168`) | OK |
| Remove friend | confirms | confirms | OK |
| Leave / end family, remove member | confirms | confirms | OK |
| Remove from Passport | confirms (`CalendarImportScreens.swift:896`) | confirms (`LogbookSection.kt:76`) | OK |

New strings:

| Android key (file) | iOS key | EN | HI |
|---|---|---|---|
| reuse `flights_untrack_confirm_title` | `"Stop tracking this flight?"` | Stop tracking this flight? | इस फ़्लाइट को ट्रैक करना बंद करें? |
| reuse `flights_untrack_confirm_message` | `"You won't get alerts for it any more, and the PNR and seat you saved for it are removed."` | (same) | आपको इसके अलर्ट अब नहीं मिलेंगे, और इसके लिए सेव किया गया PNR और सीट हटा दिए जाएँगे। |
| `settings_sign_out_confirm_title` (strings_settings) | `"Sign out?"` | Sign out? | साइन आउट करें? |
| `settings_sign_out_confirm_guest` | `"You're a guest, so your flights are only on this phone. If you sign out, they're gone. Link Google first to keep them."` | (same) | आप मेहमान हैं, इसलिए आपकी फ़्लाइट्स सिर्फ़ इसी फ़ोन पर हैं। साइन आउट करने पर वे हट जाएँगी। उन्हें रखने के लिए पहले Google जोड़ें। |
| `settings_sign_out_confirm_google` | `"Your flights stay in your Google account. Sign in again to see them."` | (same) | आपकी फ़्लाइट्स आपके Google खाते में रहेंगी। उन्हें देखने के लिए फिर से साइन इन करें। |
| `settings_gmail_disconnect_confirm_title` | `"Disconnect Gmail?"` | Disconnect Gmail? | Gmail डिस्कनेक्ट करें? |
| `settings_gmail_disconnect_confirm_message` | `"Flights you already added stay. We stop looking for new booking emails."` | (same) | जो फ़्लाइट्स आप जोड़ चुके हैं, वे रहेंगी। हम नए बुकिंग ईमेल ढूँढना बंद कर देंगे। |
| `tripit_disconnect_confirm_title` (strings_tripit) | reuse `"Disconnect TripIt?"` | Disconnect TripIt? | (copy iOS hi) |
| `tripit_disconnect_confirm_message` | reuse `"Flights already added stay in your list. New TripIt trips won't be added any more."` | (same) | (copy iOS hi) |

Confirm buttons reuse the existing labels ("Stop tracking", "Sign out", "Disconnect Gmail", `tripit_disconnect`). Cancel reuses `action_cancel` / `"Cancel"`. The sign-out message is picked by account kind (guest vs Google), using state the screen already has.

---

## 6. Empty, loading, offline and error states

Rule: each state has (1) a short title saying **what happened**, (2) one line saying **what to do**, and (3) **one** primary button that does it. Loading states say what is loading ("Finding your flights…"), never a bare spinner.

Shared building blocks:

- Android already has `EmptyState` / `ErrorState` / `OfflineState` / `LoadingState` (`ui/components/StateBlocks.kt`). Change `ErrorState` so that `message` defaults to a new generic `state_error_message` when none is passed. Every call site must pass `onRetry` / `onAction`.
- iOS: add one `FlyStateView(title:message:systemImage:actionTitle:action:)` in a new `ios/FlyTrack/StateViews.swift`, built on `ContentUnavailableView` with title2 type and one `.borderedProminent` capsule button. Use it for the iOS rows below. `P4Notice` stays but must always be given an action.

New shared strings:

| Android key (strings.xml) | iOS key | EN | HI |
|---|---|---|---|
| `state_error_message` | `"Something went wrong on our side. Try again in a minute."` | (same) | हमारी तरफ़ कुछ गड़बड़ हुई। एक मिनट बाद फिर से कोशिश करें। |
| reuse `state_offline_message` | `"You're offline. Connect to the internet and try again."` | (new iOS key; Android already says "Check your internet connection and try again.") | आप ऑफ़लाइन हैं। इंटरनेट से जुड़ें और फिर से कोशिश करें। |
| `action_back_to_flights` | `"Back to my flights"` | Back to my flights | मेरी फ़्लाइट्स पर वापस जाएँ |
| `action_add_flight` (reuse an existing "Add flight" key if one exists) | `"Add flight"` (exists) | Add flight | फ़्लाइट जोड़ें |
| `action_open_travel_tools` | `"Open Travel tools"` | Open Travel tools | यात्रा टूल खोलें |

### 6.1 Android: states without a next step

| File:line | State | Today | Fix |
|---|---|---|---|
| `gmailimport/GmailImportRoute.kt:121` | `gmail_more_to_read` | EmptyState, no button | button "Scan again" (the existing scan action) |
| `gmailimport/GmailImportRoute.kt:227` | `gmail_empty_title` | title only, no button | align with iOS (`GmailScreens.swift:73-76`): two actions are allowed here, primary "Type it instead" (Add flight), secondary "Import a ticket". Message: "We looked at your booking emails from the last few months." / "हमने पिछले कुछ महीनों के आपके बुकिंग ईमेल देखे।" (new `gmail_empty_message`) |
| `map/FlightMapSheet.kt:105` | `map_unavailable` | no button | message + " You can still follow the flight on its page." / " आप फ़्लाइट को उसके पेज पर देख सकते हैं।"; button "Close" (dismiss the sheet; reuse an existing close/done key) |
| `passport/PassportRoute.kt:149` | `passport_empty` | no button | button "Add flight" → AddFlight |
| `radar/RadarRoute.kt:183` | `radar_unknown_airport` | no button, message not passed | pass `radar_unknown_airport_message`; button "Back to my flights" |
| `radar/RadarRoute.kt:206` | `radar_coming_soon` | no button | button "Back to my flights" |
| `radar/RadarRoute.kt:219`, `terminalmap/TerminalMapRoute.kt:73,157` | `*_pro_locked_crew` | title only | message "Crew mode hides Pro offers. You can turn crew mode off in Travel tools." / "क्रू मोड में Pro ऑफ़र नहीं दिखते। आप यात्रा टूल में क्रू मोड बंद कर सकते हैं।" (new `crew_pro_hidden_message`); button "Open Travel tools" → `SettingsPage("travel")`. No paywall is shown, so the crew-mode gate is unchanged |
| `social/FriendPassportRoute.kt:99` | `social_compare_not_shared` | no button | button "Back to friends" (new `social_back_to_friends` / "दोस्तों पर वापस जाएँ") |
| `terminalmap/TerminalMapRoute.kt:129,135` | `terminalmap_empty`, `terminalmap_not_available` | no button | button "Back to my flights" |
| `family/FamilyRoute.kt:155`, `friends/FriendsRoute.kt:153`, `forwarding/EmailForwardingRoute.kt:113`, `passport/PassportRoute.kt:136`, `social/FriendPassportRoute.kt:93`, `calendarimport/CalendarImportRoute.kt:164` | load failed | title + Try again, **no message** | default message `state_error_message` (via the `ErrorState` default) |
| `gift/GiftRoutes.kt:172` | My gifts failed | title is `gift_redeem_failed` "Something went wrong. Please try again." (wrong string for a load failure) | new title `gift_my_load_failed` "Couldn't load your gifts" / "आपके गिफ़्ट लोड नहीं हो पाए" + default message |
| `flights/FlightsRoute.kt:251-262` | snackbars `Offline`, `RefreshFailed` | no action | snackbar action "Try again" (`action_retry`) → `viewModel.refresh()` |
| `ui/components/StateBlocks.kt:148` | `BackendNotConfiguredState` | developer text | unchanged (DEBUG builds only, per `UI_LIVELY_SPEC.md` 11) |

### 6.2 iOS: states without a clear message or next step

| File:line | Today | Fix |
|---|---|---|
| `Screens.swift:1390-1398` `detailMessage` | "You're offline." / "Couldn't refresh this flight." / "That didn't work. Try again.", in a dismissable card with no retry | offline → new offline key; refreshFailed → "Couldn't update this flight. Pull down to try again." / "यह फ़्लाइट अपडेट नहीं हो सकी। फिर से कोशिश करने के लिए नीचे खींचें।"; actionFailed → `state_error` text; add a "Try again" button next to Dismiss for offline/refreshFailed (calls the store's refresh) |
| `Screens.swift:1677-1686` `trackText` | "You're offline." / "That didn't work. Try again." under the Track button | offline key; failed → error key. The Track button is the retry |
| `Screens.swift:1697-1708` `settingsMessage` | "You're offline." / "That didn't work. Try again." | offline key; failed → "Couldn't change your account. Try again in a minute." / "आपका खाता नहीं बदल सका। एक मिनट बाद फिर से कोशिश करें।" |
| `Screens.swift:1730-1740` `importNotice` | "You're offline.", "Cloud reading failed." | offline key; 3.4 texts |
| `PassportScreen.swift:282-298` | title + "You're offline." / "That didn't work. Try again." + Try again | use `FlyStateView` with the offline / error keys |
| `RouteSearchViews.swift:120,167-170`, `P3Screens.swift:158-160,471-473`, `P4Screens.swift:622-623,912-914`, `IntelScreens.swift:395,482` | bare "You're offline." / "That didn't work. Try again." | offline / error keys; add "Try again" where the screen has a reload |
| `P4Screens.swift:281-283` radar `.failed` | "We'll try again in a moment.", no button | add a "Try again" button (parity with Android `RadarRoute.kt:194`) |
| `P4Screens.swift:276-277` radar `.unknownAirport` | no button | button "Back to my flights" |
| `P4Screens.swift:1095-1100` terminal map empty / not available | no button | button "Back to my flights" |
| `PassportScreen` empty ("Nothing flown…") | message only | button "Add flight" |
| `FriendsScreen.swift:152` | `Button("Couldn't load your friends. Try again")` (message inside the button) | title "Couldn't load your friends" + Try again button (`FlyStateView`) |
| `"Backend not configured."` (every site) | developer text in release paths | leave the text, but only in DEBUG. In release these states are unreachable (keys are compiled in). No new behaviour |

---

## 7. First-run tour

### 7.1 What

Three swipeable cards, full screen on the paper background. Each card has an icon in a 72 pt / 72 dp `highlight` circle (SF Symbol / existing `ic_*` drawable), a title (title1), a 1-2 line body (body, muted) and page dots. There are no illustrations and no animation beyond the system page swipe (Reduce Motion: the system cross-fade).

| # | Icon iOS / Android | Title EN | Title HI | Body EN | Body HI |
|---|---|---|---|---|---|
| 1 | `airplane` / `ic_plane` | Add a flight | फ़्लाइट जोड़ें | Type your flight number and date. FlightNudge keeps an eye on it for you. | अपना फ़्लाइट नंबर और तारीख डालें। एयरबॉर्न आपके लिए उस पर नज़र रखेगा। |
| 2 | `bell.badge` / `ic_bell` | Get alerts — gate, delay, belt | अलर्ट पाएँ — गेट, देरी, बेल्ट | We tell you when your gate changes, when your flight is late, and which belt your bags come on. | गेट बदलने पर, फ़्लाइट लेट होने पर, और आपका सामान किस बेल्ट पर आएगा, हम आपको बताएँगे। |
| 3 | `calendar` / `ic_calendar` | Find my flights from your calendar | अपने कैलेंडर से फ़्लाइट्स ढूँढें | Already booked? We can find your flights in your calendar. Your calendar stays on your phone. | पहले से बुक है? हम आपके कैलेंडर में आपकी फ़्लाइट्स ढूँढ सकते हैं। आपका कैलेंडर आपके फ़ोन पर ही रहता है। |

Controls:

- Cards 1-2: primary "Next" / "आगे", and top-trailing text button "Skip" / "छोड़ें".
- Card 3: primary **"Find my flights"** (existing key `calendarimport_cta_find` / `"Find my flights"`) and secondary "Not now" (existing `calendarimport_promo_dismiss` / `"Not now"`). There is no Skip on card 3.
- All controls ≥ 44 pt / 48 dp. Swiping works in both directions. RTL is not needed (en, hi are LTR).

### 7.2 Strings

| Android key (new `values/strings_tour.xml` + `values-hi/strings_tour.xml`) | iOS key (`ios/FlyTrack/Localizable.xcstrings`) | EN | HI |
|---|---|---|---|
| `tour_add_title` | `"Add a flight"` | Add a flight | फ़्लाइट जोड़ें |
| `tour_add_body` | `"Type your flight number and date. FlightNudge keeps an eye on it for you."` | (as 7.1) | (as 7.1) |
| `tour_alerts_title` | `"Get alerts — gate, delay, belt"` | Get alerts — gate, delay, belt | अलर्ट पाएँ — गेट, देरी, बेल्ट |
| `tour_alerts_body` | `"We tell you when your gate changes, when your flight is late, and which belt your bags come on."` | (as 7.1) | (as 7.1) |
| `tour_calendar_title` | `"Find my flights from your calendar"` | Find my flights from your calendar | अपने कैलेंडर से फ़्लाइट्स ढूँढें |
| `tour_calendar_body` | `"Already booked? We can find your flights in your calendar. Your calendar stays on your phone."` | (as 7.1) | (as 7.1) |
| `tour_next` | `"Next"` | Next | आगे |
| `tour_skip` | `"Skip"` | Skip | छोड़ें |
| `tour_skip_a11y` | `"Skip the introduction"` | Skip the introduction | परिचय छोड़ें |
| `tour_page_a11y` | `"Card %lld of %lld"` | Card %1$d of %2$d | %2$d में से कार्ड %1$d |
| (reuse) `calendarimport_cta_find` | `"Find my flights"` | Find my flights | मेरी फ़्लाइट्स ढूँढें |
| (reuse) `calendarimport_promo_dismiss` | `"Not now"` | Not now | अभी नहीं |

### 7.3 When it is shown

- **Once per install**, at the first appearance of the Flights screen, as an overlay (iOS `.fullScreenCover`, Android a full-screen composable layered over `FlightsRoute`, not a nav destination, so the back stack is unchanged).
- Shown only when the flag is unset **and** the cached tracked-flight count is known to be **0**. A user upgrading with flights already gets the flag set silently and never sees it.
- Not shown on a launch that came from a link or notification (friend invite, gift redeem, calendar banner, push tap). It waits for the next plain launch.
- The **notification permission ask waits until the tour is closed**: card 2 is the primer. iOS: `FlightsScreen.task` calls `askForNotifications()` only once `tourDecision` is `.none`. Android: `NotificationPermissionPrompt` does not show its rationale while the tour is visible.
- On "Find my flights": mark the tour seen, mark the calendar promo done (`setPromoDone()` iOS / `promoDone = true` Android, the same as tapping the promo card's button), then open the existing Find-my-flights screen (iOS `Route` used by `Screens.swift:285`; Android `navigator` call used by `CalendarImportPromoCard`). The permission is asked there, as today.
- On "Skip" / "Not now" / system back (Android): mark the tour seen and do **not** mark the promo done. The existing one-time promo card stays as the gentle reminder on the empty home.

### 7.4 Storage and pure logic

- Flag: iOS `UserDefaults` key **`first_run_tour_seen`** (Bool), via two new requirements on `SettingsStore` (`ios/FlyTrackCore/Sources/FlyTrackCore/Repositories.swift:34`): `firstRunTourSeen() async -> Bool`, `setFirstRunTourSeen(_:) async`, implemented in `DeviceSettings` (`ios/FlyTrack/Services.swift:19`). Update the test fake in `BehaviorTests.swift`. Android DataStore `booleanPreferencesKey("first_run_tour_seen")` on `SettingsStore` / `DataStoreSettingsStore` (`android/app/src/main/kotlin/app/flytrack/data/repo/SettingsStore.kt`): `val firstRunTourSeen: Flow<Boolean>`, `suspend fun setFirstRunTourSeen(seen: Boolean)`. Update `FakeRepositories.kt`. Local only, never synced, not cleared on sign-out.
- Pure decision (iOS `FlyTrackCore/FirstRunTour.swift`, Android `feature/onboarding/FirstRunTour.kt`):

```
enum TourDecision { wait, show, markSeenSilently, none }
func tourDecision(seen: Bool, trackedFlightCount: Int?, openedFromLink: Bool) -> TourDecision
  seen                      -> none
  trackedFlightCount == nil -> wait            (cache not loaded yet)
  trackedFlightCount > 0    -> markSeenSilently
  openedFromLink            -> none            (do not mark: show next time)
  else                      -> show
enum TourPage: 0,1,2; const TOUR_PAGES = 3
func tourPrimaryAction(page) -> next | findMyFlights   (page 2 → findMyFlights)
func tourShowsSkip(page) -> page < 2
```

The iOS type is `Sendable`, with no `@MainActor` in core.

---

## 8. Settings explanations and accessibility

### 8.1 One-line explanations where the meaning isn't obvious

Each row below gets a footnote (iOS `Text(...).font(.footnote).foregroundStyle(muted)` under the control; Android `LabeledSwitch` / row `message`). Rows that already explain themselves (Crew mode, Quiet hours, Language for alerts, Gmail auto-check, Friends, Family sharing, Import by email, Calendar link, TripIt, Planes near me, App language) are unchanged.

| Row (both) | Android key (new) | iOS key (new) | EN | HI |
|---|---|---|---|---|
| Alerts for new flights (section) | reuse `settings_alerts_message` | `"New flights start with these alerts. You can change them for one flight on its page."` | (same; Android updated to match) | नई फ़्लाइट्स इन अलर्ट के साथ शुरू होती हैं। किसी एक फ़्लाइट के अलर्ट उसके पेज पर बदल सकते हैं। |
| Notifications allowed | `settings_health_permission_message` | — (iOS `healthText` already explains) | Without this, FlightNudge can't send you any alert. | इसके बिना एयरबॉर्न आपको कोई अलर्ट नहीं भेज सकता। |
| Gate, delay and cancellation (channel) | `settings_health_channel_critical_message` | — | Urgent alerts. Keep these on, with sound. | ज़रूरी अलर्ट। इन्हें आवाज़ के साथ चालू रखें। |
| Flight updates (channel) | `settings_health_channel_updates_message` | — | Take-off, landing and the first gate. | टेक-ऑफ़, लैंडिंग और पहला गेट। |
| Battery saver for FlightNudge | `settings_health_battery_message` | — | If it's on, your phone may delay alerts. | चालू होने पर फ़ोन अलर्ट देर से दे सकता है। |
| Time-Sensitive (iOS) | — | `"Lets gate changes reach you even in Focus or Do Not Disturb."` | (same) | फ़ोकस या डू नॉट डिस्टर्ब में भी गेट बदलने का अलर्ट आप तक पहुँचेगा। |
| Send a test alert | `settings_test_alert_message` (only if the row exists on Android) | `"Sends one alert to this phone so you can check sound and banners."` | (same) | इस फ़ोन पर एक अलर्ट भेजता है, ताकि आप आवाज़ और बैनर जाँच सकें। |
| Read tickets online | reuse `settings_cloud_message` (3.4) | (iOS footnote with the same text) | | |
| Appearance | `settings_appearance_message` | `"Light, dark, or follow your phone."` | Light, dark, or follow your phone. | हल्का, गहरा, या फ़ोन के हिसाब से। |
| Passport (Settings row) | `settings_passport_message` | `"Your flights, countries and distance flown."` | (same) | आपकी फ़्लाइट्स, देश और तय की गई दूरी। |
| Account (guest) | reuse `settings_account_anonymous` | `"You're using FlightNudge as a guest. Link Google to keep your flights if you change phones."` | (Android text, "without an account" → "as a guest") | आप एयरबॉर्न मेहमान के रूप में इस्तेमाल कर रहे हैं। फ़ोन बदलने पर भी फ़्लाइट्स रखने के लिए Google जोड़ें। |

### 8.2 VoiceOver / TalkBack labels in plain words

- Every a11y label that contains a renamed term in section 3 uses the new word (they share the same keys or keys built from them, e.g. timeline `intel_timeline_a11y_row` composes the milestone title).
- Terminal: spoken labels say "Terminal 2", never "T2" (widget, Watch, complication and Live Activity `accessibilityLabel` per 3.1).
- Times: speak "Expected 18:50", not "18:50, Estimated" (`flights_cd_time` composes with `flights_time_estimated` → "Expected").
- Icon-only buttons must have a label that says the action: "More options for 6E 331", "Dismiss", "Skip the introduction". The builder greps for `Image(systemName:` inside `Button` without `accessibilityLabel` / `Label`, and for Android `contentDescription = null` on clickable icons, and fixes any it finds.
- Tour: each card is one a11y element ("Card 1 of 3. Add a flight. Type your flight number…"); the page dots are hidden from a11y; Skip says "Skip the introduction".

---

## 9. Tests

Android (`cd android && ./gradlew -I <mirror.init.gradle> --continue -q :app:testDebugUnitTest :app:assembleDebug`):

- `app/src/test/kotlin/app/flytrack/feature/onboarding/FirstRunTourTest.kt`: the table in 7.4 (seen → none; nil count → wait; count 3 → markSeenSilently; 0 + link → none; 0 → show), `tourPrimaryAction(0/1/2)`, `tourShowsSkip(0/1/2)`, `TOUR_PAGES == 3`.
- `app/src/test/kotlin/app/flytrack/ui/FriendlyCopyTest.kt` (reads the files from the module directory):
  - Fonts: no `.kt` under `src/main/kotlin` contains `FontStyle.Italic`, `InstrumentSerif`, `DmSans`, `GoogleFont(`, `FontFamily.Serif`; `src/main/res/font` does not exist; `src/main/res/values/font_certs.xml` does not exist; `../wear/src/main/res/layout/*.xml` has no `fontFamily="serif"`.
  - English copy (`values/strings*.xml`, translatable strings only), case-insensitive, none of: `push ?back`, `off-?block`, `on-?block`, `\bOOOI\b`, `\bET[AD]\b`, `tail number`, `\bICAO\b`, `taxi[- ]?(in|out)`, `\binbound`, `\bsync`, `\bfeed\b`, `\barchive`, `\bleg(s)?\b`, `\bhops?\b`, `following`, `provider`, `Takeoff`.
  - Hindi copy (`values-hi/strings*.xml`): none of `पुशबैक`, `टैक्सी-आउट`, `टैक्सी-इन`, `टेल नंबर`, `ICAO`, `अकाउंट`, `प्लेन`, `सिंक`, `फ़ीड`, `आर्काइव`, `ब्लॉक टाइम` outside keys starting `social_crew`, `दिखावट`.
- Existing tests that assert old strings or `Type.kt` values are updated, not deleted.

iOS (no toolchain here: write the tests, self-review, validate JSON):

- `ios/FlyTrackCore/Tests/FlyTrackCoreTests/UIFriendlyTests.swift`: the same `tourDecision` / page cases as Android.
- The same copy guard, reading `ios/FlyTrack/Localizable.xcstrings` (and the four other catalogs) through `#filePath` (`../../../FlyTrack/Localizable.xcstrings`): the English keys and `en` values, and the `hi` values, against the same lists (adjusted for the iOS spelling). Plus a source guard over `ios/FlyTrack/**/*.swift`, `ios/FlyTrackWidget/*.swift` and `ios/FlyTrackWatch*/**/*.swift`: no `serif`, `Instrument`, `DM Sans`, `.italic`, `design: .rounded`, `Font.custom` / `.custom(`. If the test target cannot read app sources in CI, keep the test and gate it with `XCTSkipUnless(FileManager.default.fileExists(...))`.
- Every `.xcstrings` file parses with `python3 -c "import json;json.load(open(p))"`, keeps its key order, and ends with `}` and no trailing newline.
- `plutil -lint` is not available here: the builder diffs `ios/FlyTrack/Info.plist` and `ios/FlyTrackWidget/Info.plist` by hand, to make sure the `UIAppFonts` removal left a valid dict.

---

## 10. File ownership (exact)

### iOS builder (`ios/**` only)

- Delete: `ios/FlyTrack/Fonts/` (6 files).
- Edit config: `ios/project.yml` (lines 119-123, 211, 222-225, 246-250), `ios/FlyTrack/Info.plist` (81-87), `ios/FlyTrackWidget/Info.plist` (33-39), `ios/ARCHITECTURE.md` (106).
- Type: `ios/FlyTrack/Theme.swift`, `FlyTrackApp.swift`, and the serif call sites in `PassportScreen.swift`, `P3Screens.swift`, `HeroViews.swift`, `CalendarImportScreens.swift`, `IntelScreens.swift`, `Wave2Screens.swift`, `SettingsPages.swift`, `P4Screens.swift`, `AirportHealthCard.swift`, `FlightMapView.swift`, `FlightUI.swift`, `Screens.swift`, `Motion.swift`, `GmailScreens.swift`, `FriendsScreen.swift`, `PaywallScreen.swift`, `ios/FlyTrackWidget/FlyTrackWidget.swift`, `ios/FlyTrackWatch/FlyTrackWatchApp.swift`, `ios/FlyTrackWatchComplication/FlyTrackWatchComplication.swift`. Also every `FlyFont.numeral` caller, and caption `.uppercased()` callers.
- Copy: `ios/FlyTrack/Localizable.xcstrings`, `ios/FlightActivity/Localizable.xcstrings`, `ios/FlyTrackWidget/Localizable.xcstrings`, `ios/FlyTrackWatch/Localizable.xcstrings`, `ios/FlyTrackWatchComplication/Localizable.xcstrings`, and the Swift call sites of changed keys (`TimelineTreeView.swift`, `P3Screens.swift`, `IntelScreens.swift`, `Screens.swift`, `P4Screens.swift`, `SettingsPages.swift`, `Wave2Screens.swift`, `CalendarImportScreens.swift`, `CalendarImportServices.swift`, `RouteSearchViews.swift`, `PassportScreen.swift`, `FriendsScreen.swift`, `PaywallScreen.swift`, `GmailScreens.swift`, `FlightActivity/FlightLiveActivity.swift`, `FlyTrackWidget/FlyTrackWidget.swift`, `FlyTrackWatch/*`, `FlyTrackWatchComplication/*`).
- Behaviour: Stop-tracking confirm (`Screens.swift`), sign-out confirm (`SettingsPages.swift`), Gmail-disconnect confirm (`GmailScreens.swift`), tap targets (`Theme.swift` HitTarget, `TimelineTreeView.swift`), states (new `StateViews.swift` + the sites in 6.2), settings footnotes (`SettingsPages.swift`, `AlertPrefsSection.swift`).
- Tour: new `ios/FlyTrack/FirstRunTour.swift` (view), new `ios/FlyTrackCore/Sources/FlyTrackCore/FirstRunTour.swift`, `Repositories.swift`, `Services.swift`, `Screens.swift` (host + notification-ask gating).
- Tests: new `ios/FlyTrackCore/Tests/FlyTrackCoreTests/UIFriendlyTests.swift`; update the fake in `BehaviorTests.swift`.

### Android builder (`android/**` only)

- Delete: `android/app/src/main/res/values/font_certs.xml`; the dependency at `android/app/build.gradle.kts:102` and `android/gradle/libs.versions.toml:60`.
- Type: `ui/theme/Type.kt`, `ui/components/Primitives.kt` (StatusWord / TopBar comments, `SectionCaption` case), `feature/addflight/AddFlightForm.kt` (+ its headline caller), `feature/billing/ui/PaywallScreen.kt`, `feature/passport/PassportRoute.kt`, `feature/passport/YearInReviewCard.kt`, `feature/widget/NextFlightWidget.kt`, `feature/flights/presentation/FlightCardUiModel.kt`, `feature/flights/ui/FlightCard.kt` (comments), `android/wear/src/main/res/layout/activity_next_flight.xml`, `android/ARCHITECTURE.md`.
- Copy: `app/src/main/res/values/strings*.xml` and `values-hi/strings*.xml` (strings_intel, strings_flights, strings_billing, strings_settings, strings_social, strings_tripit, strings_calendar, strings_calendarimport, strings_addflight, strings_search, strings_gift, strings_radar, strings_airporthealth, strings, strings_live, strings_map), plus the new `strings_tour.xml` in both. Kotlin callers of removed keys (`addflight_headline_key`).
- Behaviour: list-menu Stop-tracking confirm (`feature/flights/FlightsRoute.kt`), sign-out and Gmail-disconnect confirms (`feature/settings/SettingsRoute.kt` or wherever `SettingsPages.kt` now hosts them), TripIt-disconnect confirm (`feature/tripit/TripItSettingsSection.kt`), tap targets (`feature/intel/TimelineTreeBlock.kt`, `feature/friends/FriendsRoute.kt`), states (`ui/components/StateBlocks.kt` + the sites in 6.1), snackbar retry (`FlightsRoute.kt`), settings messages (`feature/settings/SettingsRoute.kt` / `SettingsPages.kt` / `AlertPrefsSection.kt`).
- Tour: new `feature/onboarding/FirstRunTour.kt` (logic) and `feature/onboarding/FirstRunTourScreen.kt` (`HorizontalPager` from compose foundation, already a dependency), `data/repo/SettingsStore.kt`, `feature/flights/FlightsRoute.kt` (host), `push/NotificationPermission.kt` (gating), `feature/calendarimport/CalendarImportBanner.kt` (expose the promo-done call).
- Tests: new `app/src/test/kotlin/app/flytrack/feature/onboarding/FirstRunTourTest.kt`, `app/src/test/kotlin/app/flytrack/ui/FriendlyCopyTest.kt`; update `app/src/test/kotlin/app/flytrack/testing/FakeRepositories.kt`.

---

## 11. Acceptance checklist

- [ ] `grep -rniE "instrument|dm ?sans|serif|italic|design: \.rounded" ios android --include=*.swift --include=*.kt --include=*.xml --include=*.plist --include=*.yml` finds nothing (except `FontFamily.Monospace` and `Typeface.SANS_SERIF`).
- [ ] No font files are in either app, and no `UIAppFonts` or Google Fonts provider/dependency remains.
- [ ] With the largest accessibility text size, home, detail, settings and the tour all stay readable. The belt numeral shrinks (minimum scale) rather than truncating.
- [ ] No string on either platform uses the "Do not use" words of section 2 (guard tests pass).
- [ ] Stop tracking, Sign out, Disconnect Gmail and Disconnect TripIt ask first, on both platforms.
- [ ] Every state in 6.1 / 6.2 has a message and one button.
- [ ] Fresh install with no flights: the tour shows once. Skip → the home empty state with the promo card. "Find my flights" → the calendar screen, and the promo card is gone. The notification ask comes after the tour. An upgrade with flights never sees the tour.
- [ ] Android translation check: 0 missing. All `.xcstrings` parse, key order kept, no trailing newline.

## 12. Open issues

- **U1**: `web/**` (the share page) and old docs (`docs/design-brief.md`, `docs/HANDOFF.md`) still name Instrument Serif + DM Sans. They are out of the app builders' scope. The owner decides whether the web page follows.
- **U2**: iOS `FlyFont.sans(size:…)` ignores `size` after this pass, and the text style decides. A few screens move by 1-2 pt (e.g. `sans(16, .body)` → 17 pt). This is intentional, because real Dynamic Type is worth more. Call sites can migrate to `FlyFont.text(_:weight:)` over time.
- **U3**: iOS has no "Hide from my list" (archive) action, while Android does. Adding it would be new behaviour. Decide in a later pass.
- **U4**: Crew mode keeps the term "block time" in brackets, because pilots and cabin crew expect it. Everywhere else the plain "gate to gate" is used.
- **U5**: The Hindi glossary choices (विमान over प्लेन, खाता over अकाउंट, मुफ़्त over फ़्री) should get a quick read by a native speaker before release.
