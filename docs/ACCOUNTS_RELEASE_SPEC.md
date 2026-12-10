# Accounts and release plumbing: binding contract

Status: plan for four builders working in parallel (branch `feat/accounts-release`). Written 3 Dec 2026 after
reading `ios/FlyTrack/Backend.swift`, `Services.swift` (`GoogleConfig`, `GoogleLinker`), `Gmail.swift`,
`SettingsPages.swift`, `AccountDeletionScreen.swift`, `Billing.swift`, `FlyTrackCore` (`Repositories.swift`,
`Results.swift`, `FeatureModels.swift` `SettingsModel`, `Confirmations.swift`, `AccountDeletion.swift`),
`ios/project.yml`, `ios/Config/*`, `ios/fastlane/Fastfile`, `PrivacyInfo.xcprivacy`; Android
`data/remote/AuthGateway.kt`, `data/repo/AuthRepository.kt`, `feature/settings/GoogleSignIn.kt`,
`SettingsViewModel.kt`, `feature/account/DeleteAccount.kt`, `feature/billing/RevenueCatBilling.kt`,
`app/build.gradle.kts`, `wear/build.gradle.kts`, `proguard-rules.pro`, `gradle/libs.versions.toml`; backend
migrations 01 to 45 (live schema checked in a local database built by `scripts/test-sql.sh`),
`_shared/delete-account.ts`, `delete-account/index.ts`, `_shared/billing.ts`, `_shared/tripit.ts`,
`supabase/config.toml`; `.github/workflows/*`; `docs/SPRINT_PLAN.md`, `docs/LAUNCH_CORE_SPEC.md` B.

| | Workstream | Why |
|---|---|---|
| A | Accounts: save (link), sign in + merge, sign out, delete with Apple revocation | Reinstalls and the iOS team switch strand flights and Pro on an anonymous user today. |
| B | iOS release plumbing | Sign in with Apple, push, build numbers, TestFlight upload from a script or CI. |
| C | Android release plumbing | Release signing, versionCode, R8, signed AAB to the internal track. |
| D | Runbook | Exact owner steps for everything that needs the owner's accounts or secrets. |

Rules that bind every builder:

1. **English only.** One key per platform, one English text (tables in A.9). The product is global: no copy may
   assume a country.
2. **Design and wording:** Midnight & Pearl tokens, `flyCard()` / `FlyCard`, system fonts, plain words
   (`docs/UI_LIVELY_SPEC.md`, `docs/UI_FRIENDLY_PASS.md`). **No new third-party dependency** in either app.
   iOS may import Apple's `AuthenticationServices` and `CryptoKit` (system frameworks) in the app target only.
3. **Migrations 01 to 45 are never edited.** New ones are `20261203000046_account_merge.sql` and
   `20261203000047_apple_tokens.sql`, appended to the file list in `scripts/test-sql.sh` directly after
   `…045_email_forwarding.sql` and before `supabase/seed.sql`, in that order.
4. **Nobody commits, pushes, deploys, or calls live services** (Apple, Google, Supabase, RevenueCat, Play,
   App Store Connect). Tests use fakes and fixtures. The workflows are written, not run.
5. **No secret is ever committed.** Not in code, not in a workflow, not in an example file (placeholders only).
   Workflows read GitHub secrets; local builds read `ios/Config/Secrets.xcconfig` (gitignored) and
   `android/local.properties` (gitignored).
6. **The server decides.** Apps never move data between users themselves; they call the merge function.
7. **MVP first.** Each area below has an "MVP" list and an "After the MVP line" list. Finish every MVP item of
   your part with tests green before any later item. A control for a later item is not drawn at all until it
   works (no dead buttons).
8. **iOS cannot be compiled here.** Write conservative Swift 6 (strict concurrency, `@MainActor` UI types, no
   `nonisolated(unsafe)`), re-read every file as the compiler would, check that every symbol you reference
   exists (grep it), and use only the supabase-swift 2.55.7 API listed in A.3.1. `FlyTrackCore` stays pure
   Foundation (its `swift test` runs on Linux): no `CryptoKit`, `Security`, `AuthenticationServices` or UIKit there.
9. New iOS strings use `String(localized: "English text")` (the English text is the key in
   `Localizable.xcstrings`; add every new key there with `"extractionState" : "manual"` like its neighbours).
   Android strings go in the file named in A.9.
10. The unsigned simulator CI build (`mobile-builds.yml`, `CODE_SIGNING_ALLOWED=NO`) and the Android PR build
    (`:app:testDebugUnitTest :app:assembleDebug :wear:testDebugUnitTest`) must stay green. `mobile-builds.yml`
    and `backend-tests.yml` are **not edited** by anyone in this round.
11. On a contradiction, take the more conservative reading and list it in your summary.

---

## 0. Ownership and shared facts

### 0.1 Exact file ownership

| Builder | Owns (may create and edit) | Must not edit |
|---|---|---|
| Backend | `supabase/**`, `scripts/**`, `docs/**` (writes `docs/RELEASE_RUNBOOK.md` and updates `docs/DEPLOYMENT.md`), and may **append** lines to the root `.gitignore` | everything else, migrations 01 to 45, every workflow file |
| Android | `android/**`, `.github/workflows/android-play.yml` (new) | everything else, including `mobile-builds.yml` |
| iOS | `ios/**`, `.github/workflows/ios-testflight.yml` (new) | everything else, including `mobile-builds.yml` |
| (Runbook) | written by the Backend builder (section D) | |

There are four builders only in the sense of four parallel tasks: Backend, Android, iOS, and the runbook (done
by Backend after its code). Nobody edits a file outside their row; if you need a change there, list it in your
summary.

### 0.2 New files

| File | Owner | Section |
|---|---|---|
| `supabase/migrations/20261203000046_account_merge.sql` | Backend | A.5 |
| `supabase/migrations/20261203000047_apple_tokens.sql` | Backend | A.7 |
| `supabase/tests/sql/99z5_account_merge.sql`, `99z6_apple_tokens.sql` | Backend | A.10 |
| `supabase/functions/merge-guest/index.ts`, `_shared/merge-guest.ts` | Backend | A.6 |
| `supabase/functions/apple-token/index.ts`, `_shared/apple-signin.ts` | Backend | A.7 |
| `supabase/functions/tests/merge-guest.test.ts`, `apple-signin.test.ts` (+ new cases in `delete-account.test.ts`) | Backend | A.10 |
| `scripts/admin-merge-accounts.sql` | Backend | A.5.6, D (g) |
| `docs/RELEASE_RUNBOOK.md` | Backend | D |
| `ios/FlyTrackCore/Sources/FlyTrackCore/SaveAccount.swift`, `Tests/FlyTrackCoreTests/SaveAccountTests.swift` | iOS | A.3 |
| `ios/FlyTrack/AppleSignIn.swift`, `ios/FlyTrack/SaveAccountViews.swift`, `ios/FlyTrack/AccountMergeService.swift` | iOS | A.3 |
| `ios/scripts/testflight.sh`, `ios/Config/ExportOptions.plist` | iOS | B |
| `.github/workflows/ios-testflight.yml` | iOS | B |
| `android/app/src/main/kotlin/app/flytrack/feature/account/SaveAccount.kt` (pure machine + ViewModel), `SaveAccountViews.kt`, `data/remote/AccountMergeGateway.kt` | Android | A.4 |
| `android/app/src/test/kotlin/app/flytrack/feature/account/SaveAccountTest.kt` (+ cases in `AuthRepositoryImplTest.kt`) | Android | A.4 |
| `.github/workflows/android-play.yml` | Android | C |

### 0.3 What the code does today (verified)

- **Session start:** both apps create an anonymous Supabase user on first launch (`ensureSignedIn()`).
  iOS stores the session in the Keychain (supabase-swift default storage), which is scoped to the Team ID, so a
  signing-team change loses it. Android stores it in supabase-kt's default settings storage, so uninstalling
  loses it.
- **Google linking exists on both platforms**, Settings → Account & plan → "Link Google account":
  - iOS: `GoogleLinker.token()` (GoogleSignIn 10.1.0, no nonce) → `SettingsModel.linkGoogle(idToken:)` →
    `LiveAuthRepository.linkGoogle` → `client.auth.linkIdentityWithIdToken(credentials:)` with
    `OpenIDConnectCredentials(provider: .google, idToken:, nonce: nil)`. On
    `AuthError.api(_, .identityAlreadyExists, _, _)` it returns `AuthResult.googleAccountInUse`; the settings
    screen then offers "Sign in to that Google account", which calls `signInWithIdToken` with the **same**
    ID token and **wipes local data**. The guest's flights are stranded on the server. This is the gap.
  - Android: `CredentialManagerGoogleSignIn.request()` (Credential Manager + `GetGoogleIdOption`, server
    client id = `GOOGLE_WEB_CLIENT_ID`, no nonce) → `SettingsViewModel.onGoogleAttempt` →
    `AuthRepositoryImpl.linkGoogle` → `SupabaseAuthGateway.linkGoogleIdToken` →
    `auth.linkIdentityWithIdToken(Google, idToken) { nonce = … }`. Same "in use → sign in, wipe" behaviour.
- **Sign-out** wipes local data and starts a new guest on both platforms. Guests see a warning
  (`signOutWarning`, `settings_sign_out_confirm_guest`) but may still sign out.
- **Account deletion** (`delete-account`, migration 44) works for any user and has an empty hook
  `revokeIdentityTokens` that runs before the auth user is deleted.
- **RevenueCat** follows the Supabase user: iOS `Purchases.shared.logIn(userId)` on every user change
  (`FlyTrackApp.swift`, `Billing.swift`); Android `RevenueCatBilling.ensureLoggedIn`. The webhook handles
  `TRANSFER` events (`_shared/billing.ts` `transferFromEvent`).
- `supabase/config.toml` already has `enable_anonymous_sign_ins = true` and a Google provider with
  `skip_nonce_check = true` (needed because GoogleSignIn on iOS sends no nonce we can see).
- `ios/project.yml`: every target sets `MARKETING_VERSION: "0.1.0"` and `CURRENT_PROJECT_VERSION: "1"`; app
  entitlements: `aps-environment: development`, time-sensitive, App Group `group.com.flightnudge.app`. Info
  already has `ITSAppUsesNonExemptEncryption: false` (and `INFOPLIST_KEY_ITSAppUsesNonExemptEncryption: NO`).
  `PrivacyInfo.xcprivacy` declares no collected data types (inaccurate, fixed in B.6).
- Android `:app` release: `isMinifyEnabled = true`, `isShrinkResources = true`, no signing config,
  `versionCode = 1`. `:wear` has the same `applicationId` and `versionCode = 100_001`.

---

## A. Accounts

### A.1 MVP

Backend: migration 46 (`begin_guest_merge`, `merge_guest_into_account`, `finish_guest_merge`,
`admin_merge_accounts`), Edge Function `merge-guest`, migration 47 + Edge Function `apple-token`, Apple token
revocation in `delete-account`, config.toml, all tests of A.10.
iOS: Sign in with Apple and Google in a "Save your account" sheet, link-first; identity in use → mint ticket →
sign in → merge offer (silent merge when the guest has nothing); the save card on My flights after the first
tracked flight; Settings → Account & plan rows of A.8; sign out only for linked accounts; `apple-token` call
after every successful Apple link or sign-in; pending-merge row.
Android: the same with Google only.

After the MVP line (in this order): (1) "Add Apple" / "Add Google" for an already-linked account (second
identity, `linkIdentityWithIdToken` on a non-anonymous user); (2) "Leave them behind" (discard) for a pending
merge (A.6 `action: "discard"`); (3) `delete-account` accepts `apple_authorization_code` and the iOS delete
screen re-authorizes with Apple when the account has an Apple identity but the server says no token is stored
(A.7.4); (4) Sign in with Apple on Android through web OAuth — **not in v1** (A.4.6).

### A.2 Shared vocabulary and rules

- **Guest**: a session whose user is anonymous (`is_anonymous = true`) and has no identities.
- **Linked**: any non-anonymous user, or any user with an `apple` or `google` identity. Apps decide "linked" from
  the session: `!isAnonymous || providers ∩ {apple, google} ≠ ∅` (both checks, because whether GoTrue flips
  `is_anonymous` on `linkIdentity` must not matter to the app).
- **Link-first**: every "Continue with Apple / Google" first tries to **link** the identity to the current
  user. If the current user is already linked (after the MVP line only), it is the "add identity" path.
- **Identity in use**: link fails with error code `identity_already_exists` (HTTP 422). Only then does the app
  switch users, and only after minting a merge ticket as the guest.
- **Merge ticket**: an opaque 43-character string minted by `begin_guest_merge()` **with the guest's own
  session**. It is the ownership proof: only the holder of the guest's valid JWT can mint one, the server stores
  only its SHA-256, it is single-use and expires after 7 days. The apps keep it in a local store that the
  user-data wipe does **not** clear (A.3.5 / A.4.4), so a crash between switch and merge loses nothing.
- **Silent merge**: when the ticket answer says `has_data = false`, the app merges without asking (this cleans
  up the empty guest) and shows nothing.
- **Plan rule**: the merged account ends with the better of the two plans; never a downgrade (A.5.4).
- The idToken obtained for the link attempt is reused for the sign-in call (the existing Google flow already does
  this). If that sign-in fails with anything but offline, the app asks the provider again once.

### A.3 iOS

#### A.3.1 supabase-swift 2.55.7 calls (verified in the tagged source)

Only these, all on `stack.client!.auth` / `stack.client!`:

| Purpose | Call |
|---|---|
| Link Apple / Google to the current user | `try await client.auth.linkIdentityWithIdToken(credentials: OpenIDConnectCredentials(provider: .apple / .google, idToken: String, accessToken: nil, nonce: String?))` (returns `Session`, `@discardableResult`) |
| Sign in as the owner of the identity | `try await client.auth.signInWithIdToken(credentials: OpenIDConnectCredentials(...))` |
| Identity in use | `catch let error as AuthError` → `if case .api(_, let code, _, _) = error, code == .identityAlreadyExists` (already used in `Backend.swift`) |
| Manual linking off on the server | same pattern with `code == .manualLinkingDisabled` → treat as `.notConfigured` |
| Providers of the current user | `client.auth.currentSession?.user.identities?.map(\.provider) ?? []` (`User.identities: [UserIdentity]?`, `UserIdentity.provider: String`) |
| Anonymous flag | `session.user.isAnonymous` (already used) |
| Mint the ticket (as the guest) | `try await client.rpc("begin_guest_merge").execute().data` → decode `BeginMergeWire` (A.5.2) with `JSONDecoder` |
| Merge (as the signed-in user) | `try await client.functions.invoke("merge-guest", options: FunctionInvokeOptions(body: MergeRequest))` decoded as `MergeResponseWire`; on `FunctionsError.httpError(code:data:)` decode the error body `{ "error": String }` |
| Store Apple token | `try await client.functions.invoke("apple-token", options: FunctionInvokeOptions(body: ["authorization_code": code]))` (result ignored) |
| Sign out | existing `client.auth.signOut()` |

`OpenIDConnectCredentials.Provider` has `.apple` and `.google`. Do not use `linkIdentity(provider:)` (web
OAuth) on iOS.

#### A.3.2 Apple credential (`ios/FlyTrack/AppleSignIn.swift`, app target)

- `enum AppleNonce { static func random() -> String; static func sha256(_ raw: String) -> String }`: 32 random
  bytes from `SecRandomCopyBytes(kSecRandomDefault, …)` encoded as hex (64 chars); `sha256` uses
  `CryptoKit.SHA256.hash(data:)` and returns lowercase hex. The request gets `sha256(raw)`, Supabase gets `raw`.
- UI: the SwiftUI `SignInWithAppleButton(.continue, onRequest:onCompletion:)` from `AuthenticationServices`,
  `.signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)`, height 50, corner radius 12.
  `onRequest`: `request.requestedScopes = [.email]` (no full name: we never store it), `request.nonce =
  AppleNonce.sha256(raw)` where `raw` is generated just before and kept in `@State`.
  `onCompletion`: `.success(let authorization)` → `authorization.credential as? ASAuthorizationAppleIDCredential`
  → `identityToken: Data?` and `authorizationCode: Data?` decoded with `String(data:encoding: .utf8)`. Missing
  token → `.missingCredential`. `.failure(let error)`: `(error as? ASAuthorizationError)?.code == .canceled` →
  `.cancelled`, else `.failed`.
- Produces `ProviderCredential(provider: .apple, idToken:, nonce: raw, authorizationCode:)` (A.3.3).
- Google keeps using `GoogleLinker.token()` unchanged; produces `ProviderCredential(provider: .google,
  idToken:, nonce: nil, authorizationCode: nil)`.

#### A.3.3 FlyTrackCore changes (`SaveAccount.swift`, `Repositories.swift`, `Results.swift`, `FeatureModels.swift`, `Confirmations.swift`)

```swift
public enum LinkProvider: String, Sendable, Equatable, CaseIterable { case apple, google }

public struct ProviderCredential: Sendable, Equatable {
    public var provider: LinkProvider
    public var idToken: String
    public var nonce: String?
    public var authorizationCode: String?   // Apple only; sent to apple-token after success
    public init(provider: LinkProvider, idToken: String, nonce: String?, authorizationCode: String?)
}
```

- `AuthResult`: rename `googleAccountInUse` → `identityInUse` and update every reference (`Backend.swift`,
  `FeatureModels.swift`, `Billing.swift:369`, tests). No other case changes.
- `AuthRepository` gains three requirements (implement in `LiveAuthRepository`, `FakeAuth` in tests and any
  other conformer; grep `: AuthRepository`):
  - `func link(_ credential: ProviderCredential) async -> AuthResult` — `linkIdentityWithIdToken`; maps
    `identityAlreadyExists` → `.identityInUse`, `manualLinkingDisabled` → `.notConfigured`, `URLError` →
    `.offline`. Never wipes.
  - `func signIn(_ credential: ProviderCredential) async -> AuthResult` — `signInWithIdToken`; on success it
    wipes local user data (existing `wipeUserData()`), exactly as `signInWithGoogle` does today.
  - `func linkedProviders() async -> Set<LinkProvider>` — from `currentSession?.user.identities`; unknown
    provider strings are ignored.
  `linkGoogle` / `signInWithGoogle` stay as thin wrappers over `link` / `signIn` (they keep the Gmail flow and
  old tests compiling) or are removed together with every caller; builder's choice, list it.
- `AccountKind`: add `case apple(email: String?)` next to `.google(email:)`. `SettingsModel.account(_:)` needs
  the providers: render() reads `await auth.linkedProviders()`; a linked session with `.apple` in its providers
  is `.apple(email:)`, else `.google(email:)`; an anonymous session **with** a provider is treated as linked
  (A.2). `isLinked(_ account: AccountKind) -> Bool` (public, pure): true for `.apple`, `.google`.
- `signOutWarning`: `.apple` and `.google` → `.linkedKeepsFlights` (rename `googleKeepsFlights`); everything else
  `.guestLosesFlights` (only used if a guest could reach it; the button is hidden for guests).
- New pure function `public func signOutAllowed(_ account: AccountKind) -> Bool` = `isLinked(account)`.
- New pure function `public func showsSaveCard(account: AccountKind, trackedCount: Int, dismissedAt: Date?,
  now: Date) -> Bool`: true when the account is `.anonymous`, `trackedCount >= 1`, and `dismissedAt` is nil or
  more than 14 days before `now`.
- **The save/merge state machine**, `@MainActor public final class SaveAccountModel` with
  `public private(set) var state: SaveAccountState`, `public var onChange: ((SaveAccountState) -> Void)?`,
  dependencies `AuthRepository`, `AccountMergeGateway`, `PendingMergeStore`, `FlyClock`:

```swift
public protocol AccountMergeGateway: AnyObject {            // @MainActor
    func beginGuestMerge() async -> BeginMergeAnswer        // RPC begin_guest_merge, as the CURRENT (guest) user
    func merge(ticket: String) async -> MergeAnswer         // Edge Function merge-guest, as the CURRENT (signed-in) user
    func storeAppleCode(_ code: String) async               // Edge Function apple-token; errors swallowed
}
public enum BeginMergeAnswer: Sendable, Equatable {
    case ticket(PendingMerge)          // ticket minted
    case offline, notGuest, failed     // notGuest: server says the caller is not anonymous
}
public struct PendingMerge: Codable, Sendable, Equatable {
    public var ticket: String; public var expiresAt: Date
    public var flights: Int; public var hasData: Bool
}
public enum MergeAnswer: Sendable, Equatable {
    case merged(MergeSummary)          // 200 (also a replay)
    case ticketGone                    // only by error code: 404 ticket_not_found, 409 same_account / guest_not_anonymous, 400 bad_input (a bare gateway 404 = function not deployed -> failed)
    case offline, failed               // network; 5xx / anything else (retry allowed)
}
public struct MergeSummary: Sendable, Equatable {
    public var flightsMoved: Int; public var planUpgraded: Bool; public var restorePurchases: Bool
    public var forwardingAddressChanged: Bool; public var calendarLinkChanged: Bool
}
public protocol PendingMergeStore: AnyObject {             // @MainActor; NOT cleared by the user-data wipe
    func load() -> PendingMerge?; func save(_ merge: PendingMerge); func clear()
}
```

  States (`SaveAccountState.phase`) and transitions. Every arrow not listed is ignored (a second tap while busy
  does nothing):

| From | Event | Action | To |
|---|---|---|---|
| `idle` | `begin(provider)` | — | `authorizing(provider)` (the view shows the provider UI) |
| `authorizing` | `cancelled` | — | `idle` |
| `authorizing` | `failed(missing/other)` | message `.noCredential` / `.failed` | `idle` |
| `authorizing` | `credential(c)` | `auth.link(c)` | `linking` |
| `linking` | `.success` | if `c.authorizationCode` → `storeAppleCode` (not awaited for the UI) | `saved` (message `.saved`) |
| `linking` | `.offline` / `.notConfigured` / `.failed` | message | `idle` |
| `linking` | `.identityInUse` | `merges.beginGuestMerge()` | `preparingSwitch` |
| `preparingSwitch` | `.ticket(p)` | `store.save(p)`; `auth.signIn(c)` | `switching` |
| `preparingSwitch` | `.notGuest` | (a linked user hit "in use": after MVP only) message `.identityInUse` | `idle` |
| `preparingSwitch` | `.offline` / `.failed` | message; **no sign-in happens**, still the guest | `idle` |
| `switching` | `.success` | `storeAppleCode` if any; if `p.hasData` → show offer, else `merges.merge(p.ticket)` silently | `offerMerge(p)` or `merging(silent: true)` |
| `switching` | failure | `store.clear()` (the ticket is harmless and expires); message | `idle` |
| `offerMerge` | `acceptMerge` | `merges.merge(ticket)` | `merging(silent: false)` |
| `offerMerge` | `notNow` | ticket stays in the store (Settings row, A.8) | `idle` (message `.mergeLater`) |
| `merging` | `.merged(s)` | `store.clear()`; if `s.restorePurchases` the view calls the billing sync (A.3.6) | `idle` (message `.merged(s)`; none when silent) |
| `merging` | `.ticketGone` | `store.clear()` | `idle` (message `.mergeGone`; none when silent) |
| `merging` | `.offline` / `.failed` | ticket stays | `idle` (message `.mergeFailed`; none when silent) |
| `idle` | `resumePendingMerge()` (Settings row) | `store.load()`; expired → `clear()`; else `merge` | `merging(silent: false)` |

  `SaveAccountMessage`: `saved, noCredential, notConfigured, offline, failed, identityInUse, mergeLater,
  merged(MergeSummary), mergeGone, mergeFailed`. Public helper `pendingMergeVisible(store: PendingMerge?, now:)
  -> Bool` (exists and `expiresAt > now`).

#### A.3.4 Sign out and delete

- Sign out (`SettingsModel.signOut()`): unchanged code path, but the **button is shown only when
  `signOutAllowed(account)`**. Before signing out, `PendingMergeStore.clear()`.
- Delete account: unchanged flow (`docs/LAUNCH_CORE_SPEC.md` B.5); `finishAccountDeletion` also calls
  `PendingMergeStore.clear()`. Apple revocation happens on the server (A.7); nothing new in the app for the MVP.

#### A.3.5 Live implementations (`ios/FlyTrack/AccountMergeService.swift`)

- `LiveAccountMerge: AccountMergeGateway` using A.3.1. Maps RPC errors: `URLError` → `.offline`;
  `PostgrestError` with `message` containing `not_a_guest` → `.notGuest`; else `.failed`. Function errors per
  the A.6 table.
- `UserDefaultsPendingMergeStore: PendingMergeStore`: key `flightnudge.pendingGuestMerge` in
  `UserDefaults.standard`, JSON-encoded `PendingMerge` (ISO-8601 dates). Read `LocalCache.wipeUserData` and
  every `onUserDataWiped` hook: none may remove this key (if one clears whole defaults domains, exclude it).
- Wire: `SettingsModel` / `SettingsStoreBox` stay for settings; add `SaveAccountStore` (`@Observable`, same
  pattern as `SettingsStoreBox`) owned by `AppShell` so the card, the sheet and Settings share one instance.

#### A.3.6 After a switch or merge

- After `signIn` succeeds, the existing `authStateChanges` handler in `FlyTrackApp.swift` sees the new user id:
  it re-registers the device and calls RevenueCat `logIn`. Do not duplicate that.
- After `.merged`: run the same full refresh the app runs after a user change (flights, profile, Pro, Air Time);
  if `restorePurchases`, call `Purchases.shared.syncPurchases()` (RevenueCat 5.x; it does not prompt) through the
  existing billing gateway, adding a `syncPurchases()` method to `BillingGateway` with a no-op in fakes. If
  `forwardingAddressChanged` or `calendarLinkChanged`, show `mergeAddressChanged` once (A.9).

#### A.3.7 Screens (iOS)

- **Save card** on My flights (`FlightsScreen` in `Screens.swift`), below the hero card and above the list,
  when `showsSaveCard(...)` is true: `flyCard()`, icon `person.crop.circle.badge.checkmark`, title
  `save_card_title`, body `save_card_body`, primary button `save_card_action` (opens the sheet), text button
  `save_card_dismiss` (stores `Date()` in `@AppStorage("flightnudge.saveCardDismissedAt")` as a time interval).
- **Save sheet** (`SaveAccountSheet` in `SaveAccountViews.swift`), `.presentationDetents([.medium, .large])`,
  `paperRaised` background: title `save_sheet_title`, body `save_sheet_body`, the Apple button, then (only when
  `AppConfig.isGoogleConfigured`) a bordered full-width button `save_continue_google` with SF Symbol `globe`
  (no Google logo asset exists and none is added), then the footnote `save_sheet_privacy`. While busy: the buttons are disabled and a `ProgressView` with `save_working` shows.
  The sheet closes on `saved` (toast `save_done`) and turns into the **merge offer** on `offerMerge`.
- **Merge offer** (same sheet, replaced content): title `merge_offer_title`, body `merge_offer_body` with the
  number of flights (`merge_offer_count`, a separate line "Flights from this phone: 3" so no plural rules are
  needed), primary `merge_offer_accept`, secondary `merge_offer_later`. Busy: `merge_working`.
- Messages appear as the existing settings message text / toast, wording in A.9.
- VoiceOver: the card reads as one element plus its two buttons; the Apple button keeps its system label.

### A.4 Android

#### A.4.1 supabase-kt 3.9.0 calls (BOM `io.github.jan-tennert.supabase:bom:3.9.0`, verified in the cached jars)

| Purpose | Call |
|---|---|
| Link Google | existing `auth.linkIdentityWithIdToken(Google, idToken) { this.nonce = nonce }` |
| Sign in | existing `auth.signInWith(IDToken) { this.idToken = …; this.provider = Google; this.nonce = … }` |
| Identity in use | existing mapping: `AuthRestException.errorCode?.value == "identity_already_exists"` → `BackendException.Http(code = …)` → `AuthResult.GoogleAccountInUse` (rename to `IdentityInUse`, update references) |
| Manual linking off | `code == "manual_linking_disabled"` → `AuthResult.NotConfigured` |
| Providers | `auth.currentUserOrNull()?.identities?.map { it.provider }.orEmpty()`; expose on `RemoteSession` as `providers: Set<String>` |
| Mint ticket | `client.postgrest.rpc("begin_guest_merge").decodeAs<BeginMergeWire>()` |
| Merge | `BackendApi.invokeFunction("merge-guest", jsonBody)` (existing `SupabaseBackendApi`: `client.functions.invoke(name) { setBody(TextContent(json, ContentType.Application.Json)) }`, non-2xx → `functionError(status, text)`) |

#### A.4.2 Pure machine (`feature/account/SaveAccount.kt`)

Same states, events, transitions and messages as A.3.3, as a pure Kotlin class `SaveAccountMachine` (no Android
types) with `AccountMergeGateway` (interface, suspend functions, `beginGuestMerge(): BeginMergeAnswer`,
`merge(ticket): MergeAnswer`) and `PendingMergeStore` (suspend `load/save/clear`). `storeAppleCode` does not
exist on Android. Pure helpers in the same file, tested: `isLinked(session: SessionState.SignedIn, providers)`,
`signOutAllowed(account: AccountUi)`, `showsSaveCard(account, trackedCount, dismissedAtMillis, nowMillis)`,
`pendingMergeVisible(merge, nowMillis)`.

#### A.4.3 Repository changes

- `AuthGateway`: `linkGoogleIdToken`/`signInWithGoogleIdToken` stay; `RemoteSession` gains `providers`.
- `AuthRepository`: `linkGoogle` unchanged (returns `IdentityInUse`); `signInWithGoogle` unchanged (wipes on
  user change). `SessionState.SignedIn` gains `providers: Set<String> = emptySet()`.
- `AccountUi.Google` stays; the account is "linked" by A.2. An Android session can only be linked through Google
  in v1; a user whose only identity is Apple (made on iOS) shows `settings_account_linked_other` (A.9).

#### A.4.4 Live implementations

- `SupabaseAccountMergeGateway` in `data/remote/AccountMergeGateway.kt` (Hilt `@Singleton`, bound in the
  existing settings / account module).
- `PendingMergeStore` on DataStore Preferences, key `pending_guest_merge` (JSON string), in its **own**
  DataStore file `account_merge` so the user-data wipe (`LocalUserData.clear()`) does not touch it. Sign-out and
  the deletion reset call `clear()` explicitly.
- After `.merged`: refresh flights/profile the way the app does after a user change; if `restorePurchases`,
  `Purchases.sharedInstance.syncPurchases()` through `RevenueCatBilling` (add `syncPurchases()` to its
  interface; no-op fake).

#### A.4.5 Screens (Android)

- Save card in `feature/flights` (My flights list, below the hero card), `FlyCard`, same content and rule as
  A.3.7; dismissal time in the existing app preferences DataStore key `save_card_dismissed_at`.
- `SaveAccountSheet` as a `ModalBottomSheet`: title, body, one button `save_continue_google` (opens
  Credential Manager through the existing `GoogleIdTokenRequester`), privacy footnote; merge offer content as
  iOS. Messages as snackbar.
- Settings → Account & plan (`SettingsPages.kt` / `SettingsRoute.kt`): rows of A.8.

#### A.4.6 Apple on Android: not in v1

Sign in with Apple on Android would need the web OAuth flow (`auth.linkIdentity(Apple)` with a Services ID,
return URL deep link, and Supabase's redirect error for "identity in use"), and the authorization code would be
consumed by Supabase, so the server could not store an Apple refresh token for revocation. Not cheap: iOS only.
An Apple-only account cannot sign in on Android in v1; after the MVP line, iOS offers "Add Google" so such users
can.

### A.5 Database: migration `20261203000046_account_merge.sql`

#### A.5.1 Tables (RLS on, no policies: service role and SECURITY DEFINER functions only)

- `guest_merge_tickets (ticket_hash text primary key check (ticket_hash ~ '^[0-9a-f]{64}$'), guest_id uuid not
  null unique references auth.users(id) on delete cascade, created_at timestamptz not null default now(),
  expires_at timestamptz not null)`. One live ticket per guest (`unique (guest_id)`; minting again replaces it).
- `account_merges (id bigint generated always as identity primary key, ticket_hash text not null unique,
  guest_ref text not null check (guest_ref ~ '^[0-9a-f]{64}$'), target_id uuid not null references
  auth.users(id) on delete cascade, guest_id uuid, status text not null check (status in ('data_moved','done')),
  result jsonb not null default '{}', created_at timestamptz not null default now(), finished_at timestamptz)`.
  `guest_id` has **no** foreign key: it holds the guest's id only while `status = 'data_moved'` (so a retry can
  still delete the guest after the ticket row is gone) and is set to null by `finish_guest_merge`.
  `guest_ref` = `encode(sha256(convert_to(guest_id::text,'UTF8')),'hex')` (same hash as `account_deletions`).
  Neither table holds a ticket in clear, and no guest id survives a finished merge.

#### A.5.2 `begin_guest_merge() returns jsonb` — SECURITY DEFINER, `set search_path = ''`, granted to `authenticated` only

1. `v_guest := auth.uid()`; null → raise `not_authenticated` (errcode `P0001`).
2. The caller must be anonymous: `select is_anonymous from auth.users where id = v_guest` must be true, **and**
   `coalesce((auth.jwt() ->> 'is_anonymous')::boolean, true)` must be true (the shim has no `auth.jwt()`: create
   none in the migration; read `current_setting('request.jwt.claims', true)::jsonb ->> 'is_anonymous'`
   directly). Otherwise raise `not_a_guest` (P0001).
3. Ticket: `public.new_share_token()` (43 chars, base64url, 256 random bits from two UUIDv4s; existing function).
   Upsert `guest_merge_tickets(sha256 hex of the ticket, v_guest, now(), now() + interval '7 days')` on conflict
   `(guest_id)` do update (replaces the old ticket).
4. Returns `{"ticket": text, "expires_at": timestamptz, "flights": int, "logbook_legs": int, "friends": int,
   "pro": boolean, "has_data": boolean}` where `flights` = the guest's `user_flights` rows (archived included),
   `pro` = `public.is_pro_own(v_guest)`, and `has_data` = any of: flights > 0, logbook_legs > 0, friends
   (friendships rows) > 0, pro, a `flight_shares`, `families`, `family_members`, `tripit_connections`,
   `email_imports` or `gift_codes` (purchaser/redeemer) row, `profiles.inbox_token` or `calendar_token` not null.
   Apps decode only `ticket`, `expires_at`, `flights`, `has_data`.

#### A.5.3 `merge_guest_into_account(p_guest_token text, p_target uuid) returns jsonb` — SECURITY DEFINER, `set search_path = ''`, **service role only** (revoke from public, anon, authenticated)

Called only by the `merge-guest` Edge Function, which has verified `p_target` from the caller's JWT. One
transaction. Steps in order:

1. `v_hash := sha256 hex of p_guest_token`. `pg_advisory_xact_lock(hashtextextended('guest_merge:' || v_hash, 0))`.
2. **Replay:** if `account_merges` has `ticket_hash = v_hash`: if its `target_id <> p_target` raise
   `ticket_not_found`; else return `result || {"status": <status>, "replay": true, "guest_id": <guest_id>}`
   (no work; `guest_id` is null once done).
3. Look up the ticket: missing or `expires_at <= now()` → raise `ticket_not_found`. `v_guest := guest_id`.
4. `v_guest = p_target` → raise `same_account`. Target must exist in `auth.users` and **not** be anonymous
   (`is_anonymous` false or null), else raise `target_is_guest`. Guest must still be anonymous, else raise
   `guest_not_anonymous` (someone linked it in the meantime; signing in to it is the right fix).
5. Lock both users' rows: `pg_advisory_xact_lock(hashtextextended('tracking_limit:' || p_target::text, 0))`
   (same key as `enforce_tracking_limit`), then `select … from profiles where id in (v_guest, p_target) for
   update`.
6. Call `public.merge_user_data(v_guest, p_target)` (A.5.4), which returns the counts object.
7. Insert `account_merges(ticket_hash, guest_ref, target_id, guest_id, status 'data_moved', result)`; delete
   the ticket row. Return `result || {"status": "data_moved", "replay": false, "guest_id": v_guest}`. The
   service-role caller uses `guest_id` and never forwards or logs it.

Errors are raised with `raise exception '<code>' using errcode = 'P0001'`; the function maps the message.

#### A.5.4 `merge_user_data(p_from uuid, p_into uuid) returns jsonb` — internal, SECURITY DEFINER, executable by nobody but the owner (revoke from public, anon, authenticated, service_role; the two wrappers call it)

Table-by-table rules (verified against the live schema, migrations 01 to 45). "Move" = `update … set <col> =
p_into where <col> = p_from`. Counts go into `result.moved.<table>` and `result.duplicates.<table>` (zeros
included). Order matters; follow it.

| # | Table | Rule |
|---|---|---|
| 1 | `flight_shares` (`user_id`) | Move all rows (share links keep working). Done **before** `user_flights` so the `user_flights_revoke_shares` trigger on deleted duplicates finds nothing of the guest's to revoke. |
| 2 | `user_flights` (`user_id`, unique `(user_id, flight_id)`) | For each guest row whose `flight_id` the target already has: fill the target row's null `pnr`, `seat`, `cabin`, `note` from the guest row (`coalesce(target, guest)`), never touch the target's `archived_at`, `notify_prefs`, `share_with_friends`; then delete the guest row (count as duplicate). Move every other guest row (`update … set user_id`). The update does not fire `enforce_tracking_limit` (only `archived_at` changes do) — on purpose: a merge never loses flights, even when the target ends above the free limit; the limit applies to new tracks. |
| 3 | `logbook_legs` (`user_id`, partial unique on number) | Delete guest rows that duplicate a target row on `(carrier_iata, flight_number, flight_date)` when the number is not null, or on `(flight_date, dep_iata, arr_iata)` when it is null; move the rest. |
| 4 | `friendships` (`user_low`, `user_high`, check `user_low < user_high`) | For each guest friendship with friend `f`: if `f = p_into`, delete it; else insert `(least(p_into,f), greatest(p_into,f), created_at, notify flags mapped to the new sides)` `on conflict do nothing`, then delete the guest row. |
| 5 | `friend_invites` | Move `user_id`; set `used_by = p_into` where `used_by = p_from`. |
| 6 | `families` (`owner_id` unique) | If the guest owns a family: when the target owns none and is not in `family_members`, and after rule 12 the target is `family_owner_eligible`, move `owner_id`; otherwise delete the guest's family (cascade members and invites) and `recount_user_flights` each former member. |
| 7 | `family_members` (`user_id` unique) | If the target owns no family and is in none: move the guest's membership; else delete the guest's membership (the trigger recounts). Do not let the target become a member of its own family. |
| 8 | `family_invites` | `used_by = p_into` where `used_by = p_from`. |
| 9 | `email_imports` | Move. |
| 10 | `forwarding_confirmations` (unique `(user_id, provider, link)`) | Delete guest rows that would collide; move the rest. |
| 11 | `tripit_connections` (pk `user_id`) → `tripit_segments` (FK on `user_id`, no `on update cascade`) | If the target has no connection: insert a copy of the guest row with `user_id = p_into`, move `tripit_segments`, delete the guest row. Else delete the guest row (segments cascade). |
| 12 | `profiles` (plan) | **Plan rule.** `rank(plan, pro_until)` = 3 for `pro` with `pro_until is null` (lifetime / manual), 2 for `pro` with `pro_until > now()`, 0 otherwise. If the guest ranks higher, or both rank 2 and the guest's `pro_until` is later, set the target's `plan, pro_until` to the guest's. Never lower the target. `trial_used := target.trial_used or guest.trial_used`; `trial_flight_id := coalesce(target, guest)` (only if that flight's `user_flights` row now belongs to the target). `display_name := coalesce(target, guest)`. Alert settings (`quiet_*`, `crew_mode`, `share_passport_with_friends`) stay the target's. |
| 13 | `profiles` (`inbox_token`, `calendar_token`, unique) | For each token: if the target's is null and the guest's is not, null it on the guest first, then set it on the target. If both are set, keep the target's and report `forwarding_address_changed` / `calendar_link_changed = true` (the guest's address stops working). |
| 14 | `billing_events` (`app_user_id text`) | `set app_user_id = p_into::text where app_user_id = p_from::text` (keeps `family_owner_eligible` and the trip-pass lookups true). `restore_purchases := true` when any of those rows has a `product_id` and the guest was `is_pro_own` before step 12. |
| 15 | `gift_codes` | `purchaser_id`, `redeemed_by`: `p_from` → `p_into`. |
| 16 | `gift_attempts` | Move (keeps the rate limit honest). |
| 17 | `devices`, `live_activities` | Delete the guest's rows (the phone re-registers under the target via `register_device`). |
| 18 | `radar_quota`, `search_quota_usage`, `ticket_parse_usage` | Delete the guest's rows (counters; never added to the target's). |
| 19 | `push_log`, `provider_calls` | Left for `delete_user_data(p_from)` (delete / null) — run by the function in A.6. |
| 20 | everything else | Nothing: every other table holds no user reference (checked; `user_rows_remaining` in the tests proves it). |

Finally `perform public.recount_user_flights(p_into)` (pro tracker counts for the moved flights and the new plan)
and return `{"moved": {...}, "duplicates": {...}, "flights_moved": int, "plan_upgraded": bool,
"restore_purchases": bool, "forwarding_address_changed": bool, "calendar_link_changed": bool}`.

#### A.5.5 `finish_guest_merge(p_guest_token text, p_target uuid) returns void` — service role only

Sets `status = 'done', finished_at = now(), guest_id = null` on the `account_merges` row of that ticket hash and
target (no-op if already done).

#### A.5.6 `admin_merge_accounts(p_from uuid, p_into uuid) returns jsonb` — service role only

For the owner's one-off team switch (D (g) fallback) and support. Same checks as A.5.3 steps 4 to 6 without a
ticket (`p_from` must be anonymous; `p_into` may be anonymous **only** in this admin path, because after the team
switch the owner's new install is a guest), then inserts an `account_merges` row with `ticket_hash =
'admin:' || gen_random_uuid()` and `status 'data_moved'`. `scripts/admin-merge-accounts.sql` is a commented psql
script that takes `:from` and `:into` variables, prints both users' flight counts and plans, runs the function in
a transaction that the operator commits by hand, and tells the operator to delete the old auth user afterwards in
the Dashboard (Authentication → Users → … → Delete user) and to run `select public.user_rows_remaining('<from>')`.
The backend builder writes it; the owner runs it (D (g)).

#### A.5.7 Grants

`begin_guest_merge` → `authenticated`. `merge_guest_into_account`, `finish_guest_merge`,
`admin_merge_accounts` → `service_role` only. `merge_user_data` → nobody. All revoked from `public` and `anon`.

### A.6 Edge Function `merge-guest`

`POST /functions/v1/merge-guest`, `Authorization: Bearer <JWT of the signed-in target>`. `verify_jwt = true` in
`config.toml` and verified again in code with `auth.getUser(jwt)` like `delete-account`. Logic in
`_shared/merge-guest.ts` with injected deps (`getUser`, `mergeData`, `deleteUserData`, `deleteAuthUser`,
`rowsRemaining`, `finish`, `log`), exactly the `delete-account` pattern.

Request: `{ "ticket": string (43 chars, base64url), "action"?: "merge" (default) | "discard", "platform"?: "ios" |
"android" }`. `discard` is after the MVP line; until then it answers 400 `bad_input`.

| Status | Body | When |
|---|---|---|
| 200 | `{ "ok": true, "status": "done", "replay": bool, "result": {flights_moved, plan_upgraded, restore_purchases, forwarding_address_changed, calendar_link_changed} }` | merged, or a retry of a finished merge |
| 400 | `{ "error": "bad_input" }` | not JSON, ticket missing or not `^[A-Za-z0-9_-]{43}$`, unknown action |
| 401 | `{ "error": "unauthorized" }` | missing / invalid JWT |
| 403 | `{ "error": "target_is_guest" }` | the caller is anonymous |
| 404 | `{ "error": "ticket_not_found" }` | unknown, expired, already used by another account |
| 405 | `{ "error": "method" }` | not POST |
| 409 | `{ "error": "same_account" }` / `{ "error": "guest_not_anonymous" }` | A.5.3 step 4 |
| 500 | `{ "error": "merge_failed", "stage": "data" \| "cleanup" \| "auth" \| "verify" }` | safe to retry with the same ticket |
| 503 | `{ "error": "not_configured" }` | service key missing |

Steps:
1. `getUser(jwt)`; missing → 401; `is_anonymous === true` → 403.
2. RPC `merge_guest_into_account(ticket, user.id)`. P0001 messages map to the table above; any other
   error → 500 `data`. If the answer is
   `status = "done"` (a replay of a finished merge): respond 200 with `replay: true`, nothing else runs. Else
   `guest_id` from the answer is the guest to delete (also on a replay of `data_moved`).
3. `delete_user_data(guest_id, platform, true)` (existing RPC of migration 44: devices, push_log,
   provider_calls, usage rows and the audit row). Failure → 500 `cleanup`.
4. `auth.admin.deleteUser(guest_id)`; "not found" counts as success. Failure → 500 `auth`. **No** RevenueCat
   subscriber deletion here (the purchases may still need a transfer, A.3.6) and **no** Apple revocation (a guest
   has no Apple identity).
5. RPC `finish_guest_merge(ticket, user.id)` (clears `account_merges.guest_id`). Failure → 500 `verify`.
6. `user_rows_remaining(guest_id)`; when not `{}`, run `delete_user_data` once more and check again; if rows still
   remain, log the `table.column` names only and **still respond 200** (the user's merge is complete; the
   leftover is an ops task, not a user error).
7. Respond 200 with the result fields of A.5.4 (never `guest_id`).

Every failure before step 5 is retried by the app with the same ticket: step 2 then replays `data_moved` and
hands back the same `guest_id`.

Logs: the guest's `user_ref` hash and the target's hash, never ids, tickets or tokens.

### A.7 Apple token storage and revocation

#### A.7.1 Migration `20261203000047_apple_tokens.sql`

`apple_credentials (user_id uuid primary key references auth.users(id) on delete cascade, client_id text not
null, refresh_token text not null, created_at timestamptz not null default now(), updated_at timestamptz not null
default now())`, RLS on, no policies, no grants to `anon`/`authenticated`. The token is stored as
`v1:<base64(iv|ciphertext)>`, always: without `APPLE_TOKEN_KEY` (missing or malformed) `apple-token` stores
nothing (A.7.3), so a token is never stored as plain text. (Rows written before the key was required may be
plain; they are still read.) Uses `tokenCipher` / `parseTokenKey` exported from `_shared/tripit.ts` (reuse; do
not copy).

#### A.7.2 `_shared/apple-signin.ts`

- `appleConfig(env)` → `{ teamId, keyId, privateKeyPem, clientIds: string[] } | null`: from `APPLE_TEAM_ID`,
  `APPLE_KEY_ID`, `APPLE_SIGNIN_PRIVATE_KEY` (the `.p8` contents, PEM with `\n` or real newlines), client ids
  `APPLE_BUNDLE_ID` (default `com.flightnudge.ios`), optional `APPLE_SERVICES_ID`, then always the pre-rename
  bundle id `app.heygate.flytrack` (`LEGACY_BUNDLE_ID`; drop it once that build is gone). Null when any of the
  first three is missing.
- `clientSecret(cfg, clientId, nowSec)`: ES256 JWT, header `{ alg: "ES256", kid: keyId }`, claims `{ iss:
  teamId, iat: now, exp: now + 300, aud: "https://appleid.apple.com", sub: clientId }`, signed with WebCrypto
  `importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" })` and `sign({ name: "ECDSA", hash: "SHA-256" })`
  (WebCrypto returns the raw r‖s form JWS needs).
- `exchangeCode(cfg, clientId, code, fetch)`: `POST https://appleid.apple.com/auth/token`, form
  `client_id, client_secret, code, grant_type=authorization_code` → `refresh_token` (throws on non-200, never logs
  the body).
- `revokeToken(cfg, clientId, refreshToken, fetch)`: `POST https://appleid.apple.com/auth/revoke`, form
  `client_id, client_secret, token, token_type_hint=refresh_token`; 200 = done.

#### A.7.3 Edge Function `apple-token`

`POST { "authorization_code": string }`, user JWT (`verify_jwt = true`, verified again). The user must have an
`apple` identity (`user.identities[].provider` or `app_metadata.providers` includes `apple`), else 400
`not_apple`. Config missing → **200 `{ "ok": true, "stored": false, "reason": "not_configured" }`** and a log
notice `apple-token: skipped, Sign in with Apple key not configured` (the app ignores it). `APPLE_TOKEN_KEY`
missing or malformed → **503 `{ "error": "token_key_missing" }`**, checked before the exchange, nothing stored.
The account's Apple ID (`sub` of its Apple identity) unknown, or Apple returns no Apple ID → **409
`{ "error": "apple_unverified" }`**; a code of another Apple ID → 400 `apple_mismatch` (in both exchange cases
the token is revoked at once and not stored). Else exchange with each client id in order (`APPLE_BUNDLE_ID`,
`APPLE_SERVICES_ID`, `app.heygate.flytrack`) until Apple accepts one, since a code is bound to the client of the
build that asked for it, and upsert `apple_credentials` with that client id (revocation uses it too) → 200
`{ "ok": true, "stored": true }`. Apple refuses every client id → 502 `{ "error": "apple_exchange_failed" }`. Apps call it once, right after a successful Apple link or sign-in, and
ignore the answer.

#### A.7.4 Revocation in `delete-account`

`DeleteAccountUser` gains `providers: string[]` (from `user.identities` / `app_metadata.providers`).
`revokeIdentityTokens(user)` (already called before the auth delete, failures logged and not fatal):
- no `apple` provider → nothing;
- config missing → log `delete-account: Apple token not revoked, Sign in with Apple key not configured` with
  the `user_ref` only;
- read and decrypt the `apple_credentials` row; none → log `delete-account: Apple identity without a stored
  token`; else `revokeToken` with the row's `client_id`; then delete the row.
After the MVP line: the request body may carry `apple_authorization_code`; when there is no stored token, the
function exchanges that code and revokes the result at once.

### A.8 Settings → Account & plan (both platforms)

Guest (anonymous, not linked):
1. Account line `Guest on this phone` and footnote `settings_account_guest_note`.
2. iOS: the Apple button (same as the sheet) and, if configured, `save_continue_google`. Android:
   `save_continue_google`. These run the same `SaveAccountModel` (the sheet's merge offer opens over Settings).
3. When `pendingMergeVisible`: row `merge_pending_row` (button) → `resumePendingMerge()`.
4. Note `settings_guest_no_sign_out` (no Sign out button for guests).
5. Account ID and **Delete account** as today.

Linked:
1. Account line: Apple → email if present and not ending in `@privaterelay.appleid.com`, else `Signed in with
   Apple`; Google → existing email line.
2. Pending-merge row as above.
3. **Sign out** with the confirm dialog (`settings_sign_out_confirm_linked`).
4. Account ID and **Delete account**.

Remove: the "Link Google account" button, "Sign in to that Google account" button and the `googleInUse`
message (replaced by the save flow); the guest sign-out dialog text.

### A.9 Strings (English; Android file `strings_settings.xml` unless noted; iOS key = the English text)

| Android key | English |
|---|---|
| `save_card_title` (strings_flights.xml) | Save your account |
| `save_card_body` (strings_flights.xml) | You're a guest. Save your account so your flights stay with you if you reinstall or change phones. |
| `save_card_action` (strings_flights.xml) | Save account |
| `save_card_dismiss` (strings_flights.xml) | Not now |
| `save_sheet_title` | Save your account |
| `save_sheet_body` | Sign in to keep your flights, Air Time and Pro safe. Already saved it on another phone? Sign in with the same account and we'll bring this phone's flights along. |
| `save_continue_google` | Continue with Google |
| `save_sheet_privacy` | We only use this to keep your account. We never post anything or read your mail. |
| `save_working` | Saving your account… |
| `save_done` | Account saved. Your flights stay with you. |
| `save_no_credential` | No account was found on this phone. |
| `save_not_configured` | Signing in isn't set up in this build. |
| `save_offline` | You're offline. Connect and try again. |
| `save_failed` | Couldn't save your account. Please try again. |
| `save_identity_in_use` | That account is already saved on FlightNudge. Sign out first to switch to it. |
| `merge_offer_title` | Bring your flights over? |
| `merge_offer_body` | You signed in to your saved account. This phone also has flights from when you were a guest. Add them to your account? |
| `merge_offer_count` | Flights from this phone: %1$d |
| `merge_offer_accept` | Bring them over |
| `merge_offer_later` | Not now |
| `merge_working` | Bringing your flights over… |
| `merge_done` | Done. Your flights are in your account. |
| `merge_later` | You can bring them over later in Settings → Account & plan. |
| `merge_failed` | Couldn't bring your flights over. Try again in Settings → Account & plan. |
| `merge_gone` | Those guest flights can't be brought over any more. |
| `merge_address_changed` | Your forwarding address or calendar link changed. Check Settings → Imports. |
| `merge_pending_row` | Bring over flights from this phone |
| `settings_account_guest_note` | You're a guest. Your flights stay only on this account. Save it so you don't lose them. |
| `settings_guest_no_sign_out` | Guests can't sign out: your flights stay only on this account. Save it first. |
| `settings_account_apple` | Signed in with Apple |
| `settings_account_linked_other` | Signed in |
| `settings_sign_out_confirm_linked` | Your flights stay in your account. Sign in again to see them. |

iOS uses `%lld` for `merge_offer_count` via interpolation: `String(localized: "Flights from this phone: \(count)")`.
`settings_account_apple` is iOS only; `settings_account_linked_other` Android only. Delete the now-unused keys
`settings_google_in_use`, `settings_sign_out_confirm_guest`, `settings_account_anonymous` (Android) and the
matching iOS entries (`"Link Google account"`, `"Sign in to that Google account"`, the guest sign-out text, the
old guest footnote) from `Localizable.xcstrings` only if no code references them any more.

### A.10 Tests required

SQL `99z5_account_merge.sql` (sorted output with `COLLATE "C"` wherever keys or names are compared):
- Build guest G (anonymous) with a row in every table of A.5.4 that it can have, and target T (not anonymous)
  with overlapping data: the same flight tracked (T archived, G with pnr), a logbook leg duplicate, a shared
  friend F and a friendship G–T, forwarding confirmation duplicate, both with `inbox_token`, G with lifetime Pro
  and a billing event with a product, T free.
- `begin_guest_merge()` as G (set `request.jwt.claims` to `{"sub": G, "is_anonymous": true}`) returns a 43-char
  ticket and correct counts; as T raises `not_a_guest`; `authenticated` cannot execute the service functions.
- `merge_guest_into_account(ticket, T)` as service role: G's flights are T's, the duplicate kept T's
  `archived_at` and gained G's pnr, the logbook duplicate is gone, T–F exists once, G–T friendship gone, T is
  `pro` with `pro_until` null, `restore_purchases` true, `forwarding_address_changed` true, billing event
  points at T, `flights.tracker_count` is right and `pro_tracker_count` counts T as Pro.
- Replay returns `replay: true` and changes nothing; another target with the same ticket → `ticket_not_found`;
  expired ticket → `ticket_not_found`; `same_account`; `guest_not_anonymous`; `target_is_guest`.
- Plan rule matrix: free←pro, pro(later)←pro(earlier) unchanged, pro(earlier)←pro(later) upgraded,
  lifetime←anything unchanged.
- After `delete_user_data(G)` and `delete from auth.users where id = G` and `finish_guest_merge`,
  `user_rows_remaining(G)` is `{}` and T's rows are untouched.
- `admin_merge_accounts` works for an anonymous `p_into` and refuses a non-anonymous `p_from`.

SQL `99z6_apple_tokens.sql`: table exists, `authenticated` and `anon` cannot select or insert, cascade on user
delete, `user_rows_remaining` is `{}` after the user is deleted.

Deno `merge-guest.test.ts` (fake deps): happy path order (getUser → merge → deleteUserData → deleteAuthUser →
finish → verify); anonymous caller → 403 and nothing called; bad ticket → 400; each RPC error code → its status;
data stage failure → 500 and auth not called; auth "not found" → 200; replay `done` → 200 without deletion;
logs contain no ids or tickets.
Deno `apple-signin.test.ts`: the client secret JWT has the right header and claims and verifies with the public
key of a test key pair generated in the test; `exchangeCode` / `revokeToken` send the right form to the right URL
(fake fetch); missing config → `null`; `apple-token` handler: not configured → 200 `stored: false`; no Apple
identity → 400; success stores an encrypted token when `APPLE_TOKEN_KEY` is set.
Deno `delete-account.test.ts` additions: Apple user + config + stored token → revoke called before auth delete
and the row deleted; Apple user without config → logged notice, deletion still 200; non-Apple user → revoke not
called.

iOS (`SaveAccountTests.swift`, Linux `swift test`): every row of the A.3.3 table, including: begin-merge offline
→ no `signIn` call and still guest; sign-in failure → store cleared; `hasData = false` → silent merge and no
message; `notNow` keeps the store; resume with an expired ticket clears it; `storeAppleCode` called only with a
code; `showsSaveCard`, `signOutAllowed`, `isLinked`, `pendingMergeVisible`, `signOutWarning` for `.apple`.
Update `BehaviorTests` for the `identityInUse` rename.
Android (`SaveAccountTest.kt`): the same matrix for `SaveAccountMachine` and the pure helpers;
`AuthRepositoryImplTest` for `providers` and the rename; a ViewModel test that the card hides after dismiss.

---

## B. iOS release plumbing

### B.1 MVP

Entitlements and capabilities (B.2), version and build numbers (B.3), `ios/scripts/testflight.sh` +
`ExportOptions.plist` (B.4), `ios-testflight.yml` (B.5), PrivacyInfo (B.6). After the MVP line: a fastlane
`beta` lane that only calls the script (optional; the existing `archive` lane stays as is).

Not in this round (owner decisions 7 and 8 in `docs/SPRINT_PLAN.md`): lowering the deployment target and
removing the Watch targets. The Watch app stays embedded; automatic signing registers its ids.

### B.2 `ios/project.yml` and entitlements

- FlyTrack target `entitlements.properties`:
  ```yaml
  aps-environment: $(APS_ENVIRONMENT)
  com.apple.developer.applesignin:
    - Default
  com.apple.developer.usernotifications.time-sensitive: true
  com.apple.security.application-groups:
    - group.com.flightnudge.app
  ```
  and the generated `FlyTrack/FlyTrack.entitlements` updated to match (XcodeGen rewrites it; keep the committed
  file identical to what XcodeGen writes).
- `ios/Config/Shared.xcconfig` gains:
  ```
  MARKETING_VERSION = 0.1.0
  CURRENT_PROJECT_VERSION = 1
  APS_ENVIRONMENT = development
  APS_ENVIRONMENT[config=Release] = production
  ```
  and **every** target in `project.yml` drops its own `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` lines
  (target settings would override the xcconfig). The `Info` properties keep `$(MARKETING_VERSION)` /
  `$(CURRENT_PROJECT_VERSION)`.
- Unsigned simulator builds ignore entitlements (`CODE_SIGNING_ALLOWED=NO`), so CI stays green; keep the
  `excludes` of the entitlements file as is.
- `ITSAppUsesNonExemptEncryption` is already `false` (Info) / `NO` (build setting): keep both, verify nothing
  else sets it.
- Add `FlyTrack/AppleSignIn.swift` etc. under the existing `FlyTrack` source path (no project.yml change needed).
  `AuthenticationServices` and `CryptoKit` are system frameworks: no package change.

### B.3 Build numbers

`CURRENT_PROJECT_VERSION` comes from the environment at archive time: the script passes
`CURRENT_PROJECT_VERSION=$BUILD_NUMBER MARKETING_VERSION=$MARKETING_VERSION` to `xcodebuild` (command-line build
settings apply to every target, so the app and its extensions always match). `BUILD_NUMBER` defaults to
`$(date -u +%y%m%d%H%M)` (e.g. `2612031530`; always increasing, same rule locally and in CI); `MARKETING_VERSION`
defaults to the value in `Shared.xcconfig` (read with `xcodebuild -showBuildSettings` or a `sed` on the file).

### B.4 `ios/scripts/testflight.sh` (bash, `set -euo pipefail`, runnable on the owner's Mac and in CI)

Required env: `DEVELOPMENT_TEAM`, `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_PATH` (path to the `.p8`). Optional:
`BUILD_NUMBER`, `MARKETING_VERSION`, `UPLOAD=0` (archive and export only). Missing required env → print which,
exit 2. Steps: `cd ios`; require `Config/Secrets.xcconfig` (print the `cp` hint otherwise); `xcodegen generate`;
`xcodebuild -project FlyTrack.xcodeproj -scheme FlyTrack -configuration Release -destination 'generic/platform=iOS'
-archivePath build/FlyTrack.xcarchive -allowProvisioningUpdates -authenticationKeyPath "$ASC_KEY_PATH"
-authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID" DEVELOPMENT_TEAM=… 
CURRENT_PROJECT_VERSION=… MARKETING_VERSION=… archive`; then `xcodebuild -exportArchive -archivePath …
-exportOptionsPlist Config/ExportOptions.plist -exportPath build/export` with the same authentication flags.
`Config/ExportOptions.plist`: `method` = `app-store-connect`, `destination` = `upload` (or `export` when
`UPLOAD=0`: the script copies the plist to `build/` and edits `destination` with `/usr/libexec/PlistBuddy`),
`signingStyle` = `automatic`, `uploadSymbols` = true, `manageAppVersionAndBuildNumber` = false. `teamID` is
**not** in the committed plist; the script adds it with PlistBuddy from `DEVELOPMENT_TEAM`. Add `ios/build/` to
the ignore list (iOS builder lists it; Backend appends it to `.gitignore`). The script never prints key
contents.

### B.5 `.github/workflows/ios-testflight.yml`

`on: workflow_dispatch` only (inputs: `marketing_version`, optional). `runs-on: xcode-27` (same label as
`mobile-builds.yml`), `timeout-minutes: 60`, `permissions: contents: read`. Steps:
1. Check secrets through `env:` (secrets cannot be used in `if:`): required `APPLE_TEAM_ID`, `ASC_KEY_ID`,
   `ASC_ISSUER_ID`, `ASC_KEY_P8_BASE64`, `SUPABASE_URL`, `SUPABASE_ANON_KEY`. If any is empty: `echo
   "::error::TestFlight upload is not set up. Missing secrets: <names>. See docs/RELEASE_RUNBOOK.md (f)."` and
   `exit 1` before anything else runs.
2. Checkout; `brew install xcodegen` if missing.
3. Write `ios/Config/Secrets.xcconfig` from secrets (with the `https:/$()/` trick for URLs): `DEVELOPMENT_TEAM`,
   `FLYTRACK_BUNDLE_ID = com.flightnudge.ios`, `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `GOOGLE_IOS_CLIENT_ID`,
   `GOOGLE_WEB_CLIENT_ID`, `REVERSED_GOOGLE_CLIENT_ID` (computed from the iOS client id; placeholder when empty),
   `REVENUECAT_IOS_KEY`. Optional `IOS_GOOGLE_SERVICE_INFO_PLIST_BASE64` → `ios/FlyTrack/GoogleService-Info.plist`.
4. Decode `ASC_KEY_P8_BASE64` to `$RUNNER_TEMP/AuthKey.p8` (`chmod 600`).
5. `swift test` in `ios/FlyTrackCore` (fail fast), then `ios/scripts/testflight.sh` with the env above.
6. Always: delete the key file and `Secrets.xcconfig`.

### B.6 PrivacyInfo.xcprivacy

`NSPrivacyTracking` false, no tracking domains. `NSPrivacyCollectedDataTypes` (each: linked = true, tracking =
false, purposes `NSPrivacyCollectedDataTypePurposeAppFunctionality`):
`NSPrivacyCollectedDataTypeUserID` (account id), `NSPrivacyCollectedDataTypeEmailAddress` (Apple / Google
email when an account is saved, Gmail import), `NSPrivacyCollectedDataTypeOtherUserContent` (tracked flights,
booking references, forwarded emails), `NSPrivacyCollectedDataTypePurchaseHistory` (RevenueCat),
`NSPrivacyCollectedDataTypeDeviceID` (push token). Location is **not** listed (rounded, used for one request and
not stored); state that in an XML comment. Keep the UserDefaults reason `CA92.1`; grep the app for other
required-reason APIs (`creationDate`/`modificationDate` file attributes → `C617.1`,
`systemUptime`/`mach_absolute_time` → `35F9.1`, disk space → `E174.1`) and add only those actually used. The
App Store privacy "nutrition label" answers go into the runbook (D (a)).

---

## C. Android release plumbing

### C.1 MVP

Signing config, versionCode/versionName from env, `:wear` out of the release, R8 check, `android-play.yml`.
After the MVP line: Play upload of the R8 mapping and native debug symbols (if the upload action supports it).

### C.2 `android/app/build.gradle.kts`

Uses the existing `secret(name)` helper (local.properties first, then env):
```kotlin
val releaseStore = secret("ANDROID_KEYSTORE_FILE")
android {
    defaultConfig {
        versionCode = secret("FLYTRACK_VERSION_CODE").toIntOrNull() ?: 1
        versionName = secret("FLYTRACK_VERSION_NAME").ifEmpty { "0.1.0" }
    }
    signingConfigs {
        if (releaseStore.isNotEmpty()) create("release") {
            storeFile = file(releaseStore)
            storePassword = secret("ANDROID_KEYSTORE_PASSWORD")
            keyAlias = secret("ANDROID_KEY_ALIAS")
            keyPassword = secret("ANDROID_KEY_PASSWORD")
        }
    }
    buildTypes { release { if (releaseStore.isNotEmpty()) signingConfig = signingConfigs.getByName("release") } }
}
```
Without a keystore, `:app:bundleRelease` still builds an **unsigned** AAB (good for checking R8). Keep
`GMAIL_IMPORT_ENABLED=false` in release. `local.properties` example lines go in a comment block at the top of
`build.gradle.kts` (names only).

### C.3 `:wear` out of v1

The Play workflow builds and uploads `:app` only. Leave `:wear` in `settings.gradle.kts` (PR CI tests it) and
unchanged. Write in `android/wear/build.gradle.kts` a comment: "Not uploaded in v1 (docs/SPRINT_PLAN.md decision
8). Phone versionCodes come from the CI run number and stay below 100000; watch builds must stay in 1xxxxx."
The Play workflow fails if `FLYTRACK_VERSION_CODE >= 100000`.

### C.4 R8

Run `./gradlew -I <mirror init> :app:bundleRelease` locally (no keystore → unsigned) and fix every R8 error or
missing-class warning that fails the build. Keep the existing rules; add only what the release build proves is
needed (likely candidates: RevenueCat `-dontwarn`, MapLibre, Glance, play-services-code-scanner, credentials
`-keep class * extends androidx.credentials.CredentialProvider`, kotlinx-datetime). Every new rule gets a comment
saying which library and why. Do not keep whole packages that ship their own consumer rules unless the build
proves it.

### C.5 `.github/workflows/android-play.yml`

`on: workflow_dispatch` with inputs `track` (choice: `internal` default, `alpha`), `release_status` (choice:
`completed` default, `draft` — use `draft` while the Play app has never been published), `version_name` (default
`0.1.0`), `version_code_offset` (default `0`). `runs-on: ubuntu-latest`, Java 21 (temurin), `gradle/actions/setup-gradle@v4`.
1. Secret check via `env:` (same pattern and message as B.5): required `ANDROID_KEYSTORE_BASE64`,
   `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`, `PLAY_SERVICE_ACCOUNT_JSON`,
   `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `GOOGLE_WEB_CLIENT_ID`; optional `REVENUECAT_ANDROID_KEY`,
   `ANDROID_GOOGLE_SERVICES_JSON_BASE64`.
2. Decode the keystore to `$RUNNER_TEMP/upload.jks`; optional google-services.json to `android/app/`.
3. `FLYTRACK_VERSION_CODE = github.run_number + version_code_offset` (fail if ≥ 100000).
4. `./gradlew :app:testReleaseUnitTest :app:bundleRelease` with env `ANDROID_KEYSTORE_FILE`, the passwords,
   `FLYTRACK_VERSION_CODE`, `FLYTRACK_VERSION_NAME`, `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `GOOGLE_WEB_CLIENT_ID`,
   `REVENUECAT_ANDROID_KEY`.
5. Upload `android/app/build/outputs/bundle/release/app-release.aab` as a workflow artifact (14 days) — the
   owner's very first Play upload is this file, by hand (D (e)).
6. `r0adkll/upload-google-play@v1.1.3` with `serviceAccountJsonPlainText`, `packageName: com.flightnudge.app`,
   `releaseFiles`, `track`, `status`, `mappingFile: android/app/build/outputs/mapping/release/mapping.txt`.
7. Always: remove the keystore and google-services.json.

---

## D. Runbook `docs/RELEASE_RUNBOOK.md` (Backend builder writes it after A)

Plain English, numbered, each step says where to click (site → menu → button) and what to copy where. No secret
values, only names. Sections in this order:

(a) **Apple.** Prerequisite: paid Apple Developer Program. 1. Certificates, Identifiers & Profiles →
Identifiers → `com.flightnudge.ios`: enable Sign in with Apple (primary App ID), Push Notifications, App
Groups (`group.com.flightnudge.app`); the extension and watch ids (`.share`, `.activity`, `.widget`,
`.watchkitapp`, `.watchkitapp.complication`) get App Groups. 2. Keys → + → "Sign in with Apple" key (choose the
primary App ID) → download `.p8` once → note Key ID → Supabase function secrets `APPLE_TEAM_ID`,
`APPLE_KEY_ID`, `APPLE_SIGNIN_PRIVATE_KEY` (paste the file contents), optional `APPLE_BUNDLE_ID`; generate
`APPLE_TOKEN_KEY` (`openssl rand -hex 32`). 3. Keys → APNs key (.p8) → uploaded to Firebase (c). 4. App Store
Connect → Apps → + New App (platform iOS, name "FlightNudge: Flight Tracker", bundle id, SKU). 5. Users and
Access → Integrations → App Store Connect API → Team Keys → + (role **Admin**, needed for cloud signing) →
download `.p8` → GitHub secrets (f). 6. TestFlight → Internal Testing group (owner) → first build from
`ios/scripts/testflight.sh` or the workflow → export compliance is answered by the Info.plist key; External
group (friends) → Beta App Review info (description, feedback email, privacy URL) → submit. 7. App Privacy
questionnaire answers matching B.6.

(b) **Supabase Auth.** Authentication → Sign In / Providers: Anonymous on; **Allow manual linking** on; Apple:
enable, Client IDs = `com.flightnudge.ios,app.heygate.flytrack` (the old id only while the pre-rename build is in use; add the Services ID only if web sign-in is added later), secret key
not needed for native sign-in; Google: enable, Client IDs = Web client id and iOS client id (comma separated),
client secret = the Web client's secret, Skip nonce checks on. URL Configuration: add `flightnudge://auth-callback`
to Redirect URLs (reserved; native id-token sign-in uses no redirect). Rate limits: anonymous sign-ins per IP.
Deploy: migrations 43 to 47 in order (43 and 45 are merged but not applied yet), functions `merge-guest`,
`apple-token`, `delete-account`; `config.toml` entries; secrets of (a) step 2.

(c) **Firebase.** Project → add iOS app (`com.flightnudge.ios`) → `GoogleService-Info.plist` →
`ios/FlyTrack/` locally and `IOS_GOOGLE_SERVICE_INFO_PLIST_BASE64` in GitHub; Cloud Messaging → APNs
Authentication Key upload (Key ID, Team ID); add Android app (`com.flightnudge.app`, SHA-1s from (d)) →
`google-services.json` → `android/app/` locally and `ANDROID_GOOGLE_SERVICES_JSON_BASE64`; Service accounts →
generate key → Supabase secret `FCM_SERVICE_ACCOUNT_JSON`; remove `PUSH_DRY_RUN`.

(d) **Google Cloud OAuth** (same project as Firebase): consent screen (External, app name, support email, privacy
URL `https://flightnudge.com/privacy/`, scopes openid/email/profile only for sign-in); clients: Web
(→ `GOOGLE_WEB_CLIENT_ID` in both apps, secret into Supabase), iOS (bundle id → `GOOGLE_IOS_CLIENT_ID`,
`REVERSED_GOOGLE_CLIENT_ID`), Android ×3 (package `com.flightnudge.app` with the SHA-1 of the debug key, the
upload key and the Play app signing key; how to read each: `keytool -list -v`, Play Console → Test and release →
App integrity → App signing).

(e) **Play Console.** Create app; App integrity → Play App Signing on; create the upload keystore (`keytool
-genkeypair -v -keystore upload.jks -alias upload -keyalg RSA -keysize 2048 -validity 10000`), back it up
offline, passwords in a password manager; first AAB uploaded by hand from the workflow artifact; Internal testing
track + testers list; App content: privacy policy, Data safety (account deletion URL
`https://flightnudge.com/delete-account/`, data types matching B.6), ads No, app access "no login
needed", content rating, target audience; Setup → API access → link a Google Cloud service account with
"Release manager" permission for this app → JSON key → `PLAY_SERVICE_ACCOUNT_JSON`.

(f) **GitHub secrets** (Settings → Secrets and variables → Actions → New repository secret), by name, with where
each value comes from: iOS `APPLE_TEAM_ID`, `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8_BASE64` (`base64 -i
AuthKey_XXXX.p8`), `IOS_GOOGLE_SERVICE_INFO_PLIST_BASE64`, `GOOGLE_IOS_CLIENT_ID`, `REVENUECAT_IOS_KEY`;
Android `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`,
`PLAY_SERVICE_ACCOUNT_JSON`, `ANDROID_GOOGLE_SERVICES_JSON_BASE64`, `REVENUECAT_ANDROID_KEY`; shared
`SUPABASE_URL`, `SUPABASE_ANON_KEY`, `GOOGLE_WEB_CLIENT_ID`. Plus the Supabase function secrets (not GitHub):
`APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_SIGNIN_PRIVATE_KEY`, `APPLE_BUNDLE_ID` (optional), `APPLE_SERVICES_ID`
(optional), `APPLE_TOKEN_KEY`, `FCM_SERVICE_ACCOUNT_JSON`.

(g) **Switching the iPhone to the paid team without losing the guest account.** The free personal team cannot
sign Sign in with Apple, so the old build cannot save with Apple. Path 1 (preferred): on the **current**
free-team build, configure Google (b, d) and tap Settings → Account & plan → Link Google account; check the
account line shows the Google email. Then set `DEVELOPMENT_TEAM` to the paid team, build the new version,
install, tap "Continue with Google" → it signs in to the saved account and merges the new empty guest. Then
(after the MVP line) add Apple too. Path 2 (no Google): before switching, copy the Account ID from Settings →
Account & plan; after switching and installing, copy the new install's guest Account ID; run
`scripts/admin-merge-accounts.sql` with `from` = the **old** account and `into` = the **new** install's user (so
the phone keeps its current session), commit, then delete the old auth user in the Dashboard; reopen the app
(flights and Pro are back) and tap "Continue with Apple" to save the account. Explain both paths, and that Path 2 needs the owner
to run SQL in the Supabase SQL editor.

Also update `docs/DEPLOYMENT.md`: new migrations, functions, secrets, config.toml entries.

---

## E. Per-builder checklist

- **Backend:** A.5, A.6, A.7, `config.toml` (`[auth] enable_manual_linking = true`; `[auth.external.apple]
  enabled = true`, `client_id = "com.flightnudge.ios,app.heygate.flytrack"`, `secret = "env(APPLE_SIGNIN_SECRET)"` with a comment
  that the secret is only needed for web OAuth (native sign-in sends an ID token); `[functions.merge-guest] verify_jwt = true`; `[functions.apple-token]
  verify_jwt = true`), `scripts/test-sql.sh`, `scripts/admin-merge-accounts.sql`, `.gitignore` lines
  (`ios/build/`, `*.p8`, `AuthKey_*.p8`), D, `docs/DEPLOYMENT.md`. Tests: SQL suite, `deno test -A`,
  `deno check` on new functions.
- **iOS:** A.3, A.8, A.9 (iOS column), B. Re-read every changed Swift file as a compiler; `swift test` logic in
  FlyTrackCore must pass on Linux if a Swift toolchain exists, otherwise reason it through and say so.
- **Android:** A.4, A.8, A.9, C. Tests: `:app:testDebugUnitTest :app:assembleDebug :wear:testDebugUnitTest`
  and one local `:app:bundleRelease` (unsigned) for R8.

Each builder's summary lists: files changed, tests run with results, every deviation from this contract and
why, and owner steps that remain.
