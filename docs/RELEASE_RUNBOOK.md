# Release runbook: accounts, TestFlight and Play

What only you (the owner) can do, in order, for Sprint 1 and 2 of `docs/SPRINT_PLAN.md`. Everything else
(code, migrations, tests, workflows) is already in the repo; the contract is `docs/ACCOUNTS_RELEASE_SPEC.md`.

Rules for the whole runbook:

- **Never commit a secret.** Values go into the Supabase Dashboard, GitHub secrets, `ios/Config/Secrets.xcconfig`
  or `android/local.properties` (the last two are gitignored). This file names secrets; it never holds a value.
- **Keep every downloaded key file.** Apple lets you download a `.p8` key **once**. Store each key file and each
  password in your password manager, and keep an offline copy of the Android upload keystore.
- Ids used everywhere: iOS bundle id `com.flightnudge.ios` (Apple reports `com.flightnudge.app` unavailable),
  Android package `com.flightnudge.app`, App Group `group.com.flightnudge.app`,
  URL scheme `flightnudge://`, site `https://flightnudge.com`.

Suggested order: **(b) first steps → (g) Path 1 on your current phone build** (protects your lifetime Pro before
anything else changes), then (a), (c), (d), the rest of (b), (f), and (e) for Android.

At the end of each section there is a short "check" so you know it worked.

---

## (a) Apple

Prerequisite: the paid Apple Developer Program membership is active (developer.apple.com → Account shows
"Apple Developer Program"). Note your **Team ID** (Account → Membership details, 10 characters). It is
`APPLE_TEAM_ID` below and `DEVELOPMENT_TEAM` in Xcode.

### a1. App ID capabilities

1. developer.apple.com → **Account → Certificates, Identifiers & Profiles → Identifiers**.
2. If `com.flightnudge.ios` is not listed yet, build once from Xcode with the paid team selected (automatic
   signing registers every id), or click **+ → App IDs → App** → Bundle ID "Explicit" `com.flightnudge.ios`.
   If Xcode says the id "is not available", stop: the free personal team may hold it (see `docs/SPRINT_PLAN.md`).
3. Click `com.flightnudge.ios` → **Capabilities** tab, tick:
   - **Sign In with Apple** → Edit → "Enable as a primary App ID" → Save.
   - **Push Notifications** (no certificate needed; we use a key, a3).
   - **App Groups** → Edit → tick `group.com.flightnudge.app` (create it under Identifiers → + → App Groups if
     it is missing) → Continue → Save.
4. **Save**, confirm the "modify capabilities" dialog.
5. For each extension and watch id that Xcode registered — `com.flightnudge.ios.share`, `.activity`,
   `.widget`, `.watchkitapp`, `.watchkitapp.widgets` — open it and tick **App Groups** →
   `group.com.flightnudge.app`. (Only the main app gets Sign In with Apple and Push.)

Check: Identifiers → `com.flightnudge.ios` shows Sign In with Apple, Push Notifications and App Groups enabled.

### a2. Sign in with Apple key (for token revocation on account deletion)

1. Certificates, Identifiers & Profiles → **Keys → +**.
2. Key name `FlightNudge Sign in with Apple`, tick **Sign in with Apple** → **Configure** → Primary App ID
   `com.flightnudge.ios` → Save → Continue → **Register**.
3. **Download** the `AuthKey_XXXXXXXXXX.p8` (only once). Note the **Key ID** (10 characters).
4. Supabase Dashboard → your project → **Edge Functions → Secrets** (or the CLI line below), add:
   - `APPLE_TEAM_ID` = your Team ID
   - `APPLE_KEY_ID` = the Key ID from step 3
   - `APPLE_SIGNIN_PRIVATE_KEY` = the whole contents of the `.p8` file, including the `-----BEGIN PRIVATE KEY-----`
     and `-----END PRIVATE KEY-----` lines (real newlines or `\n` both work)
   - `APPLE_BUNDLE_ID` = `com.flightnudge.ios` (optional; that is the default)
   - `APPLE_TOKEN_KEY`: set automatically. The "Deploy backend" workflow generates it once if it is missing (and
     never replaces it). To set it by hand instead: run `openssl rand -hex 32` in Terminal and paste the 64 characters.
     It encrypts the stored Apple tokens. **Required**: without it `apple-token` stores nothing (503
     `token_key_missing`), so no Apple token can be revoked when the account is deleted. **Never change it
     later** (stored tokens could not be read any more; queued revocations wait while it is missing).

   CLI alternative (from the repo root):

   ```bash
   supabase secrets set --project-ref <project-ref> APPLE_TEAM_ID=XXXXXXXXXX APPLE_KEY_ID=XXXXXXXXXX \
     APPLE_TOKEN_KEY="$(openssl rand -hex 32)" APPLE_SIGNIN_PRIVATE_KEY="$(cat ~/Downloads/AuthKey_XXXXXXXXXX.p8)"
   ```

Until these are set, the app still works: the `apple-token` function answers "not configured" (or 503
`token_key_missing` without `APPLE_TOKEN_KEY`) and account deletion queues the token for `apple-revoke-retry`.
**Set them before external testers sign in with Apple**, otherwise their tokens are never stored and cannot be
revoked later.

Check: after your first Apple sign-in on the new build, in the Supabase SQL editor
`select user_id, client_id, left(refresh_token, 3) from public.apple_credentials;` shows one row starting `v1:`.

### a3. APNs key (push)

1. Certificates, Identifiers & Profiles → **Keys → +** → name `FlightNudge APNs` → tick **Apple Push
   Notifications service (APNs)** → Configure → Environment "Sandbox & Production" → Save → Continue → Register.
2. **Download** the `.p8` and note its **Key ID**. It is uploaded to Firebase in (c) step c3 (Firebase sends iOS
   pushes for us). It is not a Supabase or GitHub secret.

### a4. App Store Connect app record

1. appstoreconnect.apple.com → **Apps → + → New App**.
2. Platforms **iOS**; Name **FlightNudge: Flight Tracker**; Primary language **English (U.S.)** (or UK; English
   only); Bundle ID `com.flightnudge.ios`; SKU `flightnudge-ios` (any text you like, never shown);
   User Access **Full Access** → **Create**.
3. App Information → Category **Travel**. Privacy policy URL `https://flightnudge.com/privacy/`.

### a5. App Store Connect API key (for the upload script and CI)

1. App Store Connect → **Users and Access → Integrations → App Store Connect API → Team Keys** (click
   "Request Access" first if it asks).
2. **+** (Generate API Key) → name `FlightNudge CI` → Access **Admin** (needed so Xcode can create the
   distribution certificate and profiles in the cloud) → Generate.
3. **Download API Key** (once) → `AuthKey_YYYYYYYYYY.p8`. Note the **Key ID** and, at the top of the page, the
   **Issuer ID** (a UUID).
4. Keep the file outside the repo (for example `~/.appstoreconnect/private_keys/`). The repo ignores `*.p8`.
5. GitHub secrets (f): `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (the .p8 file's text, or `base64 -i
   AuthKey_YYYYYYYYYY.p8 | pbcopy` on a Mac, then paste).

### a6. First TestFlight build and testers

Upload from your Mac (once `ios/Config/Secrets.xcconfig` is filled, see (f)):

```bash
cd ios
DEVELOPMENT_TEAM=XXXXXXXXXX ASC_KEY_ID=YYYYYYYYYY ASC_ISSUER_ID=<issuer uuid> \
ASC_KEY_PATH=~/.appstoreconnect/private_keys/AuthKey_YYYYYYYYYY.p8 \
  bash scripts/testflight.sh
```

or from GitHub once the secrets of (f) are in: push a tag `ios-vX.Y.Z` (or **Actions → iOS TestFlight → Run
workflow**). `.github/workflows/ios-testflight.yml` runs `fastlane beta`, which sets the build number to TestFlight's
latest + 1. The version comes from `ios/Config/Shared.xcconfig`.

1. App Store Connect → your app → **TestFlight**. The build appears after 5 to 30 minutes of processing.
   Export compliance is answered by the app itself (`ITSAppUsesNonExemptEncryption = NO`), so no question.
2. **Internal Testing → +** → group `Owner` → add yourself (your App Store Connect user) → enable automatic
   distribution. Install **TestFlight** on the iPhone and accept the invite.
3. For friends (Sprint 2): **External Testing → +** → group `Friends` → add the build → fill **Test
   Information**: beta app description (two lines on what to test), feedback email (`hello@flightnudge.com`),
   privacy policy URL, and "Sign-in required: **No**" with the review notes of a8 in the notes box (the iOS
   app no longer starts a guest: a fresh install opens the sign-in screen, but Sign in with Apple lets the
   reviewer use their own Apple ID, so no demo account is needed) → **Submit for Review** (Beta App Review,
   usually about a day). Then add testers by email or turn on a public link.

### a7. App Privacy answers (App Store Connect → your app → App Privacy → Get Started)

Matches `ios/FlyTrack/PrivacyInfo.xcprivacy`.

1. "Do you or your third-party partners collect data from this app?" **Yes**.
2. Tick these types, and for **each**: used for **App Functionality** only; **linked to the user: Yes**;
   **used for tracking: No**.
   - Contact Info → **Name** (the optional profile display name, and the Google account name Google sign-in
     may share)
   - Contact Info → **Email Address** (the Apple or Google sign-in email; the Gmail import address stays on the device)
   - User Content → **Other User Content** (tracked flights, booking references, forwarded emails)
   - Identifiers → **User ID** (the account id)
   - Identifiers → **Device ID** (the push token)
   - Purchases → **Purchase History** (Pro purchases and linked account entitlements)
3. Do **not** tick Location: the location is rounded, used for one nearby-airport request and never stored.
4. Publish. Tracking: none, so no App Tracking Transparency prompt.

### a8. App Review information (App Store Connect → your app → the version → App Review Information)

A fresh iOS install shows the sign-in screen (`RootView` shows the tabs only for a non-anonymous session; the app
no longer starts guests). Production offers Sign in with Apple and Google; phone sign-in is off (the phone option
is hidden while the Supabase phone provider is disabled).

1. **Sign-in required:** untick it. Sign in with Apple works with the reviewer's own Apple ID, so no demo
   account is needed. (Apple asks for credentials only when its reviewers cannot create an account.)
2. **Notes:** paste the "App Review notes" from `docs/store-listing.md`.
3. **Contact:** your name, phone and `hello@flightnudge.com`.

---

## (b) Supabase

Dashboard: supabase.com/dashboard → your project.

### b1. Auth providers

1. **Authentication → Sign In / Providers** (in older dashboards: Authentication → Providers):
   - **Allow anonymous sign-ins**: on (already on).
   - **Allow manual linking**: **on**. Without it every "Save your account" fails with "Signing in isn't set up
     in this build".
2. **Apple** → Enable → **Client IDs** = `com.flightnudge.ios,app.heygate.flytrack` (drop the old id once the pre-rename build is gone) → leave "Secret Key (for OAuth)" empty (native
   sign-in sends an ID token; the secret is only for a web flow we do not use) → Save.
3. **Google** → Enable →
   - **Client IDs** = the **Web** client id, then a comma, then the **iOS** client id (both from (d)).
   - **Client Secret (for OAuth)** = the Web client's secret (from (d) d2).
   - **Skip nonce checks**: on (Google Sign-In on iOS does not expose its nonce).
   - Save.
4. **Authentication → URL Configuration → Redirect URLs → Add URL** `flightnudge://auth-callback` (reserved for
   later; native sign-in uses no redirect). Site URL can stay as it is.
5. **Authentication → Rate Limits**: keep "anonymous sign-ins per hour per IP" at the default (30) or lower.

### b2. Deploy the backend for accounts

Order matters: migrations first, then functions.

```bash
supabase db push --project-ref <project-ref>
# applies, in order, everything not yet live:
#   20261203000043_provider_budget, 044_account_deletion (if not yet), 045_email_forwarding,
#   20261203000046_account_merge, 20261203000047_apple_tokens,
#   20261210000048_account_merge_fixes (merge fixes; guard trigger on user_flights and logbook_legs),
#   20261210000049_apple_revocation_retry (table apple_revocations, a trigger on apple_credentials, and the
#   hourly pg_cron job flytrack-apple-revoke-retry; it uses the Vault secrets project_url and cron_secret)
supabase functions deploy --remote=<project-ref> --use-api
# includes the new merge-guest, apple-token and apple-revoke-retry (Verify JWT off: it checks
# x-cron-secret), and the updated delete-account
```

Then set the secrets of (a) a2 (and `FCM_SERVICE_ACCOUNT_JSON` from (c) c5).

Check, in the SQL editor:

```sql
select count(*) from public.guest_merge_tickets;   -- 0, the table exists
select count(*) from public.apple_credentials;     -- 0, the table exists
select count(*) from public.apple_revocations;     -- 0, the table exists
select jobname from cron.job where jobname = 'flytrack-apple-revoke-retry';   -- one row
```

and Edge Functions lists `merge-guest` and `apple-token` with "Verify JWT" on, and `apple-revoke-retry` with
"Verify JWT" off.

---

## (c) Firebase (push on both platforms)

Use one Firebase project for both apps, in the **same Google Cloud project** as the OAuth clients of (d).

1. console.firebase.google.com → **Add project** (or open the existing one) → Google Analytics **off** (not
   needed).
2. **c1. iOS app:** Project Overview → **Add app → iOS** → bundle id `com.flightnudge.ios`, nickname
   `FlightNudge iOS` → Register → **Download `GoogleService-Info.plist`** → put it in `ios/FlyTrack/` on your Mac
   (gitignored) → skip the SDK steps (already in the code) → Continue to console.
3. **c3. APNs:** Project settings (gear) → **Cloud Messaging → Apple app configuration → APNs Authentication
   Key → Upload** → the APNs `.p8` from (a) a3, its Key ID, your Team ID → Upload.
4. **c2. Android app:** Project Overview → **Add app → Android** → package `com.flightnudge.app`, nickname
   `FlightNudge Android`, debug signing SHA-1 (from (d) d4) → Register → **Download `google-services.json`** → put
   it in `android/app/` (gitignored). Later add the upload key and Play app signing SHA-1s too: Project settings
   → Your apps → FlightNudge Android → **Add fingerprint**.
5. **c5. Server key for sending pushes:** Project settings → **Service accounts → Generate new private key** →
   JSON file. Then:

   ```bash
   supabase secrets set --project-ref <project-ref> FCM_SERVICE_ACCOUNT_JSON="$(cat ~/Downloads/<file>.json)"
   supabase secrets unset --project-ref <project-ref> PUSH_DRY_RUN
   ```

   Delete the JSON file from Downloads afterwards (it is in Supabase now; keep a copy in your password manager).
6. GitHub secrets (f): `IOS_GOOGLE_SERVICE_INFO_PLIST_BASE64` (`base64 -i ios/FlyTrack/GoogleService-Info.plist`)
   and `ANDROID_GOOGLE_SERVICES_JSON_BASE64` (`base64 -i android/app/google-services.json`).

Check: Settings → Notifications → "Send a test push" in the app arrives on the phone.

---

## (d) Google Cloud OAuth clients (Google sign-in)

console.cloud.google.com → pick the project Firebase created (top bar project picker).

1. **d1. Consent screen:** **APIs & Services → OAuth consent screen** (newer UI: Google Auth Platform →
   Branding / Audience / Data access):
   - User type **External**; App name **FlightNudge**; support email `hello@flightnudge.com`; app logo optional.
   - App domain: home page `https://flightnudge.com`, privacy policy `https://flightnudge.com/privacy/`.
   - Authorized domain `flightnudge.com`; developer contact `hello@flightnudge.com`.
   - Scopes (Data access): only `openid`, `.../auth/userinfo.email`, `.../auth/userinfo.profile`. (The Gmail
     import scope is separate and off in release builds.)
   - Audience: **Publish app** (In production). With only these basic scopes no Google verification is needed.
2. **d2. Web client** (Supabase checks tokens against it; Android asks for tokens for it):
   **APIs & Services → Credentials → + Create credentials → OAuth client ID** → Application type **Web
   application** → name `FlightNudge web (Supabase)` → no origins or redirect URIs needed → Create. Copy the
   **Client ID** → `GOOGLE_WEB_CLIENT_ID` (Android `local.properties`, iOS `Secrets.xcconfig`, GitHub secret) and
   into Supabase (b1 step 3). Copy the **Client secret** → Supabase Google provider only.
3. **d3. iOS client:** Create credentials → OAuth client ID → **iOS** → bundle id `com.flightnudge.ios`, Team ID
   → Create. Copy the **Client ID** → `GOOGLE_IOS_CLIENT_ID` in `ios/Config/Secrets.xcconfig` and GitHub; its
   reversed form (shown as "iOS URL scheme", like `com.googleusercontent.apps.123-abc`) →
   `REVERSED_GOOGLE_CLIENT_ID` in `Secrets.xcconfig` (the workflow computes it by itself). Add the client id to
   Supabase (b1 step 3, after the web id).
4. **d4. Android clients** (one per signing key, all package `com.flightnudge.app`): Create credentials →
   OAuth client ID → **Android** → package name → SHA-1 → Create. Do this three times:
   - **Debug key** (your Android Studio builds):
     `keytool -list -v -keystore ~/.android/debug.keystore -alias androiddebugkey -storepass android -keypass android`
     → the `SHA1:` line.
   - **Upload key** (from (e) e2): `keytool -list -v -keystore upload.jks -alias upload` → `SHA1:`.
   - **Play app signing key** (what users install, from (e) e3): Play Console → your app → **Test and release →
     App integrity → App signing** (older: Setup → App signing) → "App signing key certificate" → SHA-1.
   Android clients have no secret and are not typed anywhere: Google matches package + SHA-1.

Check: on Android, Settings → Account & plan → "Continue with Google" shows your Google accounts; a "developer
console is not set up correctly" error (code 10) means a SHA-1 is missing.

---

## (e) Google Play Console (Android)

1. **e1. Create the app:** play.google.com/console → **Create app** → name **FlightNudge: Flight Tracker**,
   default language **English (United States)**, App, Free, accept the declarations → Create.
2. **e2. Upload key** (on your Mac, outside the repo, once):

   ```bash
   keytool -genkeypair -v -keystore upload.jks -alias upload -keyalg RSA -keysize 2048 -validity 10000
   ```

   Use a long password; the same password for the key when asked (simplest). Store `upload.jks` and both
   passwords in your password manager **and** an offline backup. Losing it means a key reset through Google
   support.
   - Local release builds: in `android/local.properties` (gitignored) add
     `ANDROID_KEYSTORE_PATH=/absolute/path/upload.jks`, `ANDROID_KEYSTORE_PASSWORD=…`, `ANDROID_KEY_ALIAS=upload`,
     `ANDROID_KEY_PASSWORD=…` (optional: `ANDROID_VERSION_CODE`, `ANDROID_VERSION_NAME`).
   - GitHub (f): `ANDROID_KEYSTORE_BASE64` (`base64 -i upload.jks | pbcopy`), `ANDROID_KEYSTORE_PASSWORD`,
     `ANDROID_KEY_ALIAS` (`upload`), `ANDROID_KEY_PASSWORD`.
3. **e3. Play App Signing:** on by default for new apps. **Test and release → App integrity → App signing**:
   confirm "Releases signed by Google Play". After the first upload, copy the app signing SHA-1 into (d) d4 and
   Firebase (c) c2.
4. **e4. First upload (by hand, once):** Google Play accepts API uploads only after the first `.aab` was uploaded
   by hand. Build one locally with the keystore of e2 (`cd android && ./gradlew :app:bundleRelease`, output
   `app/build/outputs/bundle/release/app-release.aab`). Play Console → **Test and release → Testing → Internal
   testing → Create new release** → upload the `.aab` → release name auto → Save → Review → **Start rollout to
   Internal testing**. After that, push a tag `android-vX.Y.Z` (or **Actions → Android to Play internal → Run
   workflow**): `.github/workflows/android-play-internal.yml` tests, builds and uploads to the internal track.
5. **e5. Testers:** Internal testing → **Testers** tab → Create email list `Owner` (your Google account) → Save →
   copy the **opt-in link** and open it on your phone. (Sprint 2: a **Closed testing** track with 12 or more
   testers for 14 days is required before production.)
6. **e6. App content** (Policy → App content; each item → Start → fill → Save):
   - **Privacy policy:** `https://flightnudge.com/privacy/`.
   - **App access:** Declare restricted access for paid features. Provide a dedicated reusable reviewer account with full Pro access through a supported sign-in method. A guest trial cannot satisfy the declaration. Never put credentials in Git.
   - **Ads:** No ads.
   - **Content rating:** Use the utility category. Disclose purchases and review sharing and communication questions against the release build.
   - **Target audience:** 18 and over (simplest; not designed for children).
   - **Data safety:**
     - Collects data: **Yes**. Review the actual data flows for Supabase, Firebase, store billing and the separate web checkout before declaring data sharing. Encrypted in transit: **Yes**. Users can request
       deletion: **Yes**, and in-app deletion exists.
     - **Account deletion URL:** `https://flightnudge.com/delete-account/`.
     - Data types, each "Collected" (not shared), purpose **App functionality**, plus **Account management**
       for Email address and User IDs:
       Personal info → **Name** (optional: the profile display name, and the Google account name from sign-in);
       Personal info → **Email address** (optional: only when an account is saved with Google; the Gmail import address stays on the device);
       Personal info → **User IDs**; App activity → **Other user-generated content** (tracked flights, booking
       references, forwarded emails); Financial info → **Purchase history**; Device or other IDs → **Device or
       other IDs** (push token).
     - Disclose optional approximate location for nearby aircraft as ephemeral processing. Include transmitted search queries and forwarded email. Distinguish on-device imports from uploads.
   - **Government apps / Financial features / Health:** No.
7. **e7. API access for CI uploads:**
   1. Google Cloud console (same project) → **IAM & Admin → Service Accounts → + Create service account** → name
      `play-uploader` → Create and continue → no project role → Done.
   2. Open it → **Keys → Add key → Create new key → JSON** → download.
   3. Play Console (account level, not the app) → **Users and permissions → Invite new users** → email = the
      service account's email (`play-uploader@<project>.iam.gserviceaccount.com`) → **App permissions → Add
      app** → FlightNudge → tick **Release to testing tracks** (and "Release apps to production" only if you want CI
      to do that later) → Apply → **Invite user**. (Older consoles: Setup → API access → link the Cloud project
      → grant access to the service account.)
   4. GitHub secret `PLAY_SERVICE_ACCOUNT_JSON` = the whole JSON file contents. Delete the downloaded file.

---

## (f) Secrets, by name

### GitHub (repo → **Settings → Secrets and variables → Actions → New repository secret**)

The iOS and Android beta workflows can upload on `ios-v*` and `android-v*` tags. Production backend and email Worker deployment require manual dispatch on main with approval. GitHub Pages publishes `web/` on pushes to main, so coordinate the checkout cutover before merging. Follow [Direct payments](DIRECT_PAYMENTS.md) for provider secrets, the migration sequence and rollback.
A workflow started without its required secrets stops at once (or skips) and lists the missing names.

| Secret | Required by | Where the value comes from |
|---|---|---|
| `ASC_KEY_ID` | iOS | App Store Connect API key, Key ID (a5) |
| `ASC_ISSUER_ID` | iOS | App Store Connect API page, Issuer ID (a5) |
| `ASC_KEY_P8` | iOS | the .p8 file's text, or `base64 -i AuthKey_YYYYYYYYYY.p8` (a5) |
| `ANDROID_KEYSTORE_BASE64` | Android | `base64 -i upload.jks` (e2) |
| `ANDROID_KEYSTORE_PASSWORD` | Android | keystore password (e2) |
| `ANDROID_KEY_ALIAS` | Android | `upload` (e2) |
| `ANDROID_KEY_PASSWORD` | Android | key password (e2) |
| `PLAY_SERVICE_ACCOUNT_JSON` | Android | service account JSON key (e7) |
| `GOOGLE_SERVICES_JSON` | Android (optional) | the `google-services.json` file's text (c2) |
| `SUPABASE_ANON_KEY` | iOS and Android | Supabase → Project Settings → API Keys → anon / publishable key |
| `SUPABASE_ACCESS_TOKEN` | backend deploy | supabase.com → Account → Access Tokens |
| `SUPABASE_DB_PASSWORD` | backend deploy | Supabase → Project Settings → Database |
| `CLOUDFLARE_API_TOKEN` | email worker deploy | Cloudflare → My Profile → API Tokens → "Edit Cloudflare Workers" template |
| `CLOUDFLARE_ACCOUNT_ID` | email worker deploy | Cloudflare dashboard → Workers & Pages → Account ID (right column) |
| `INBOUND_EMAIL_WORKER_SIGNING_SECRET` | email Worker and backend deploy | GitHub production environment secret. Must match the dedicated FlyTrack Supabase secret. Both release jobs compare digests before changes. |
| `INBOUND_EMAIL_SECRET` | legacy adapter | Retain during transition. Never reuse for Worker signing. |

Variables (same page, **Variables** tab): `SUPABASE_URL`, `SUPABASE_PROJECT_REF` (backend and email worker deploy),
`DEVELOPMENT_TEAM` (Team ID, a), `FLYTRACK_BUNDLE_ID` (optional, default `com.flightnudge.ios`),
`GOOGLE_IOS_CLIENT_ID`, `GOOGLE_WEB_CLIENT_ID` (d2, d3), `SHARE_BASE_URL`.

### Supabase function secrets (Dashboard → **Edge Functions → Secrets**, or `supabase secrets set`)

| Secret | Used by | Value |
|---|---|---|
| `APPLE_TEAM_ID` | `apple-token`, `delete-account`, `apple-revoke-retry` | Team ID (a) |
| `APPLE_KEY_ID` | `apple-token`, `delete-account`, `apple-revoke-retry` | Sign in with Apple key id (a2) |
| `APPLE_SIGNIN_PRIVATE_KEY` | `apple-token`, `delete-account`, `apple-revoke-retry` | contents of that key's `.p8` (a2) |
| `APPLE_BUNDLE_ID` | same (optional) | `com.flightnudge.ios` (the default) |
| `APPLE_SERVICES_ID` | same (optional) | only if web Sign in with Apple is added later |
| `APPLE_TOKEN_KEY` | `apple-token`, `delete-account`, `apple-revoke-retry` | **required**: `openssl rand -hex 32`, set once, never changed (a2) |
| `FCM_SERVICE_ACCOUNT_JSON` | push functions | Firebase service account JSON (c5); then unset `PUSH_DRY_RUN` |

### Local files (gitignored)

- `ios/Config/Secrets.xcconfig` (copy of `Secrets.xcconfig.example`): `DEVELOPMENT_TEAM` (paid Team ID),
  `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `GOOGLE_IOS_CLIENT_ID`, `GOOGLE_WEB_CLIENT_ID`,
  `REVERSED_GOOGLE_CLIENT_ID`.
- `android/local.properties`: `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `GOOGLE_WEB_CLIENT_ID`,
  and for local release builds the four `ANDROID_KEY…` lines of (e) e2.

---

## (g) Moving your iPhone to the paid team without losing your account

Why this needs care: today your phone's account (with your flights and lifetime Pro) is a **guest** account, and
its session lives in the iPhone Keychain, which belongs to the signing team. A build signed by the paid team
cannot read the free team's Keychain, so it would start as a **new, empty guest**. Your data is not deleted; it
just stays on the old account. Two ways to carry it over. Path 1 needs no SQL.

Before you start, in the current app: **Settings → Account & plan** → note the **Account ID** (copy it into a
note). Keep this note until the end.

### Path 1 (preferred): save the account with Google first

The free team cannot use Sign in with Apple, but it can use Google sign-in.

1. Do (d) d1 to d3 (consent screen, Web and iOS clients) and (b) b1 (manual linking on, Google provider with
   both client ids). (b) b2 (migrations 46 to 49, functions `merge-guest` and `apple-token`) must be live
   before step 6.
2. In `ios/Config/Secrets.xcconfig` fill `GOOGLE_IOS_CLIENT_ID`, `GOOGLE_WEB_CLIENT_ID`,
   `REVERSED_GOOGLE_CLIENT_ID`, and **keep `DEVELOPMENT_TEAM` = your free personal team**.
3. Build and run on the phone from Xcode **from the same code your phone runs today** (the commit before the
   accounts work, with the same local tweaks you used last time), same free team, so the Keychain and your guest
   session are kept and your flights are still there after the install. Do **not** build the new accounts code
   with the free team: it carries the Sign in with Apple entitlement, which a personal team cannot sign, and Xcode
   stops with a signing error. To get the old code next to the new one:
   `git log --oneline -- ios/FlyTrack/FlyTrack.entitlements` → take the commit **before** the one that added
   Sign in with Apple → `git worktree add ../flightnudge-free <that commit>` → copy your `ios/Config/Secrets.xcconfig`
   into `../flightnudge-free/ios/Config/` → `cd ../flightnudge-free/ios && xcodegen` → open and run.
4. In the app: **Settings → Account & plan → "Continue with Google"** (on older builds "Link Google account") →
   pick your Google account. The account line should now show your Google email, and the Account ID is
   **unchanged**. If it says the Google account is already used, stop and use Path 2.
5. Now switch: set `DEVELOPMENT_TEAM` to the **paid** Team ID, do (a) a1, build and install the new build.
6. The new build opens as an empty guest. Go to **Settings → Account & plan → "Continue with Google"** → the same
   Google account. The app sees that Google account is already saved, signs in to it, and quietly brings over
   the (empty) new guest. Your flights, Air Time and lifetime Pro are back, and the Account ID is the old one.
7. Then tap **"Continue with Apple"** once it is offered for saved accounts (after the first release), so the
   account has both.

### Path 2 (no Google): an SQL merge

1. Before switching, note the **old** Account ID (above).
2. Switch: set `DEVELOPMENT_TEAM` to the paid Team ID, do (a) a1, build and install. The app opens as a new guest.
   In the new app: **Settings → Account & plan** → note the **new** Account ID. Do **not** delete the app.
3. Make sure migration 46 is live ((b) b2).
4. Run the merge. The data moves **into the new account** (the one the phone now uses), so the phone keeps its
   session.
   - With psql on your Mac (Dashboard → Project Settings → Database → Connection string → URI):

     ```bash
     psql "<connection string>" -v from=<OLD account id> -v into=<NEW account id> -f scripts/admin-merge-accounts.sql
     ```

     It prints both accounts before and after, then asks "Keep this merge?": type `yes` and Enter if the
     "after" table shows your flights on the **new** id and 0 on the old one; anything else undoes everything.
     If it prints "WARNING ... probably SWAPPED", answer `no` and check the two ids.
   - Or in the Dashboard **SQL editor** (one run, no undo, so double-check the order: OLD first, NEW second):

     ```sql
     select public.admin_merge_accounts('<OLD account id>', '<NEW account id>');
     select public.delete_user_data('<OLD account id>', 'support', true);
     select user_id, count(*) from public.user_flights
      where user_id in ('<OLD account id>', '<NEW account id>') group by 1;   -- only the NEW id may appear
     ```

5. Only when the check of step 4 shows **0 flights on the old id**: Dashboard → **Authentication → Users** →
   search the **old** id → **⋯ → Delete user**. (If the ids were swapped, everything now sits on the old id and
   deleting it would lose it all. In that case stop and run the merge again the right way round first.)
6. SQL editor: `select public.user_rows_remaining('<OLD account id>');` must print `{}`.
7. On the phone, pull to refresh My flights (or reopen the app): flights and lifetime Pro are back.
8. Then save the account right away: **Settings → Account & plan → "Continue with Apple"**.

If anything looks wrong at step 4, answering anything but `yes` (psql) changes nothing. The merge refuses to move a saved
(non-guest) account and never lowers a plan.

---

## Final checks (both platforms)

1. Fresh install → track one flight → the "Save your account" card appears on My flights.
2. Save with Apple (iOS) / Google → the card disappears; Settings shows the account and a Sign out button.
3. Delete the app, reinstall, track a different flight as the new guest, then "Continue with Apple / Google" with
   the same account → "Bring your flights over?" → **Bring them over** → both flights are there and Pro is kept.
   In the SQL editor `select status, result -> 'flights_moved' from public.account_merges order by id desc limit 1;`
   shows `done` and `1`.
4. Delete a test account that was saved with Apple: deletion succeeds, the Supabase function logs for
   `delete-account` show "Apple token revoked", and on the iPhone Settings → [your name] → Sign-In & Security →
   Sign in with Apple no longer lists FlightNudge.
