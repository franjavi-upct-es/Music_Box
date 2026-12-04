# Setup with Supabase and real hardware

Music Box opens a local workspace on Home when there is no existing Supabase family session. The steps below configure the cloud services for builds that reopen an existing family.

---

## 1. Create the Supabase project

1. Go to [supabase.com](https://supabase.com), create a project and pick a European region (Frankfurt or Paris) for GDPR.
2. In **Project Settings → API**, copy the **Project URL** and the **publishable key** (called the *anon key* in older projects).
   - ⚠️ The *service role / secret key* **never** goes into the app. Only the Edge Functions use it, and they receive it automatically.

## 2. Apply the schema

With the [Supabase CLI](https://supabase.com/docs/guides/cli):

```bash
cd music_box
supabase login
supabase link --project-ref <project-ref>
supabase db push            # applies supabase/migrations/*.sql in order
```

Without the CLI, you can also paste the five files in `supabase/migrations/`, in order, into the dashboard's **SQL Editor**.

| Migration | What it creates |
|---|---|
| `…01_schema.sql` | Tables, enums, indexes |
| `…02_permissions.sql` | Permission functions and **RLS** on every table (mirrors the app's permission table) |
| `…03_rpc_and_device_api.sql` | App RPCs (`create_family`, `claim_device`, `accept_invitation`, `start_card_registration`) and the box API (`device_sync`, `device_report`) |
| `…04_storage.sql` | Private `audio` bucket and its per-family folder policies |
| `…05_phone_cards_and_uploads.sql` | One NFC UID format for the phone and the box, cards added from the app, and the bucket's 50 MB / audio-only limit |

If you already applied 01–04, `supabase db push` only adds 05.

**Check the schema without Supabase** (in-memory Postgres; 22 security tests):

```bash
cd supabase/tests && npm install && npm test
```

## 3. Deploy the Edge Functions

```bash
supabase functions deploy device-sync --no-verify-jwt   # the box uses serial + secret, not a JWT
supabase functions deploy send-invitation
supabase secrets set APP_INVITE_URL=musicbox://app/join
# Optional: the address boxes reach the server at, if a proxy in front of it
# hides it (device-sync builds the audio download links from it).
# supabase secrets set PUBLIC_SUPABASE_URL=https://music.example.org
```

## 4. Authentication settings (dashboard → Authentication)

- **URL Configuration → Site URL:** `musicbox://app/login-callback` (the default `http://localhost:3000` sends people from the confirmation email to a page that doesn't exist).
- **URL Configuration → Redirect URLs:** add `musicbox://app/join` and `musicbox://app/login-callback`. For the web build, also add `https://<your-web-domain>/login-callback`. The app asks for `musicbox://app/login-callback` on sign-up and browser sign-ins; Supabase only honours it when it's in this list, and otherwise uses the Site URL.
- **Email:** the prototype has confirmation **off** (`supabase/config.toml` → `[auth.email] enable_confirmations = false`, already applied to the live project), so a new account is signed in straight away. Before real users, turn it back on: The confirmation link opens the app on the phone, which signs the person in and continues with the profile step. Opened on another device, the link still confirms the email; the person then signs in on the phone.
- **Custom SMTP** (Resend, Brevo…) before production: Supabase's built-in SMTP has very low limits.

## 5. Register manufactured boxes

Each box leaves the factory with a **serial number** and a single-use **claim code**, which the box stores in its memory and only exposes over Bluetooth after *Play* is pressed. The server only stores the *hash*. Run this with the service key, from the SQL Editor or a factory script:

```sql
insert into public.device_registry (serial, claim_code_hash)
values ('MB-4F21', public.hash_secret('CLAIM-1234'));
```

For local development, `supabase/seed.sql` already registers `MB-4F21` / `CLAIM-1234`, the values returned by the simulated Bluetooth.

## 6. Sign-in (prototype)

Fresh installs skip account setup. Email/password onboarding is retained for cloud development. Google and Apple sign-in are deferred.

### 6.1 Live project settings

Applied with `supabase config push` from `supabase/config.toml`:

| Setting | Value |
|---|---|
| Email sign-up | on, **no confirmation** |
| Site URL | `musicbox://app/login-callback` |
| Redirect URLs | `musicbox://app/join`, `musicbox://app/login-callback`, `http://localhost:3000/login-callback` |
| Google, Apple | off |

⚠️ `supabase config push` applies **every** difference it prints, even when the prompt is answered "n" in a non-interactive shell, and pushes CLI defaults for keys missing from `config.toml`. That's why `config.toml` also pins the API schemas, email rate limit, OTP length, MFA and vector buckets to the hosted values. Check the printed diff before relying on it.

## 7. Run the app against the project

```bash
flutter run \
  --dart-define=SUPABASE_URL=https://<ref>.supabase.co \
  --dart-define=SUPABASE_PUBLISHABLE_KEY=<publishable key>
```

Or, with the values of the live project already filled in (`config/supabase_live.json`):

```bash
flutter run --dart-define-from-file=config/supabase_live.json
```

**iPhone build without Xcode** (Linux, with [omarchy-apple-dev](https://github.com/joshuaswarren/omarchy-apple-dev) installed and `flutter/setup.sh` run once per Flutter version). It builds a release app, signs it with the Apple ID `xtool` is logged in with, and installs it over USB:

```bash
tool/install_ios.sh     # every value in config/supabase_live.json becomes a dart-define
```

Release mode only (no hot reload). After a Flutter upgrade, run `flutter/setup.sh` again.

The URL and publishable key are public build identifiers. The app uses the real microphone, player, file picker, Bluetooth and NFC in both the local workspace and an existing cloud session.

Full local development (Docker): `supabase start` brings up Postgres, Auth, Storage and Functions at `http://127.0.0.1:54321`, using `supabase/config.toml` and `seed.sql`. To test the app, the server and a virtual box together, see [sandbox/README.md](../sandbox/README.md).

### Install on an iPhone with Xcode

Use Flutter 3.50 and an Xcode version that supports your iPhone’s iOS version. The Xcode build opens the local workspace on Home for NFC testing.

1. Unzip the source archive on the Mac and run these commands from the `music_box` directory.

   ```bash
   flutter pub get
   flutter build ios --debug --config-only --no-codesign
   open ios/Runner.xcworkspace
   ```

2. In Xcode select the **Runner** target and open **Signing & Capabilities**. Keep **Automatically manage signing** on and select an Apple Developer Program team. If that team cannot register `com.musicbox.musicBox`, set a bundle identifier that it owns.
3. Verify that **Near Field Communication Tag Reading** is listed for Runner. Add it with **+ Capability** if needed. The target already points to `Runner/Runner.entitlements`, which requests `TAG`.
4. Connect the iPhone, trust the Mac, and enable **Developer Mode** if prompted. Select the iPhone in Xcode and press **Run**. In Music Box, open **NFC cards → Register a new card** and hold the card near the top of the iPhone.

Use the source archive for the Xcode steps. The Linux-built IPA is unsigned and needs a signature and provisioning profile with NFC Tag Reading. The automatic `xtool` installer uses standard signing. [Flutter iOS setup](https://docs.flutter.dev/platform-integration/ios/setup) · [Apple Core NFC setup](https://developer.apple.com/documentation/corenfc/building-an-nfc-tag-reader-app)

## 8. Platforms (already configured)

| | Android | iOS |
|---|---|---|
| Microphone | `RECORD_AUDIO` | `NSMicrophoneUsageDescription` |
| Bluetooth | `BLUETOOTH_SCAN` (neverForLocation), `BLUETOOTH_CONNECT`; location only on Android 11 and below | `NSBluetoothAlwaysUsageDescription`; Core Bluetooth asks for access when the adapter starts |
| NFC (phone reads cards) | `NFC` permission; `android.hardware.nfc` not required, so phones without NFC can still install the app | `NFCReaderUsageDescription`, entitlement `nfc.readersession.formats = TAG`, ISO 7816 select identifier, FeliCa system code (the app polls ISO 18092 too). iPhone 7 or later with an NFC-capable provisioning profile |
| File picker | System document picker, no storage permission | Files app (document picker), no media-library permission |
| Deep links | intent-filter `musicbox://app` (invitations and `/login-callback`) | `CFBundleURLTypes` `musicbox`, `FlutterDeepLinkingEnabled` |
| Minimum | minSdk 24 | **iOS 15** (Podfile and Xcode project) |
| Build | compileSdk 37 (required by `permission_handler`; install *Android SDK Platform 37* in Android Studio) | Xcode 16+ |

## 8.1 Screen sizes and text size

Every screen is checked by `test/layout_test.dart` on an iPhone 13 (6.1", with notch and home indicator), an iPhone SE (4.7"), a compact 360-wide Android and a Pixel 10 Pro XL (6.8"), at 100 %, 118 %, 135 %, 150 % and 200 % text size. The test fails on any overflow and, up to 150 %, on any word broken over two lines. The app follows the phone's text size up to 200 %; the tab bar labels grow only up to 115 %, like the system tab bars.

To look at the screens yourself:

```bash
SHOTS_DIR=/tmp/shots flutter test test/layout_test.dart --update-goldens   # PNGs per phone and text size
LAYOUT_REPORT=/tmp/layout.txt flutter test test/layout_test.dart            # also lists text cut with "…"
```

## 9. Physical device test checklist

These can't be tested in the environment where the project was built. Use two phones (relative A and relative B), ideally one Android and one iPhone, and, if available, a box prototype.

**Accounts**
- [ ] **Sign-up with email:** register → signed in at once → create the profile → the family appears in `families`/`members`.
- [ ] **Invite B** as *Family* → B receives the email → opens the link → signs in with email → joins the family.

**Messages and audio**
- [ ] **Microphone permission denied:** the recording screen explains the problem and offers "Open settings".
- [ ] **Record 10 s and send** with the box off → *Pending*. Turn the box on → *Delivered* without refreshing (realtime).
- [ ] **Preview:** the recording plays on the phone, not on the box.
- [ ] **Upload an MP3** from Files/Downloads → title and artist are suggested from the file name → Upload → it appears in its category → with "Send to the box" on, the box downloads it (*On the box*).
- [ ] **Upload a 60 MB file** or a PDF → refused before uploading, with a clear reason.
- [ ] **B (Family) uploads** a file: allowed. A carer with "Manage music" turned off: the screen explains they can't.

**Box and cards**
- [ ] **Permissions:** turn on "Change routines" for *Family* → B can now create routines.
- [ ] **Bluetooth:** pair → tap *Start confirmation* → press *Play* → try a wrong Wi-Fi password → retry with the correct password.
- [ ] **NFC with the phone (Android):** "Register a new card" → hold the card to the back → content sheet. An existing cloud session first shows a choice of reader. Repeat with the same card → "already registered".
- [ ] **NFC with the iPhone:** the system NFC sheet appears; hold the card near the top of the phone.
- [ ] **NFC with NFC turned off** (Android): the app explains how to turn it on. An existing cloud session can also register a card on an online box.
- [ ] **Card registered by phone while the box is offline:** turn the box on → place the card → it plays what was assigned.
- [ ] **Phone offline:** change a setting → the "Couldn't save the last change…" notice appears.

## 10. Licences and caveats

- **flutter_blue_plus** (Bluetooth): free for **personal, educational or non-profit** use (`License.nonprofit`, which is what the code declares). **Any commercial use requires a paid licence**, and the library sends minimal telemetry at build time. If the project is commercialised, buy the licence or replace it with a BSD library such as `flutter_reactive_ble`: only `lib/data/ble_provisioning.dart` changes, because the rest of the app uses the `ProvisioningService` interface.
- **nfc_manager** (MIT) still applies the Kotlin Gradle Plugin. Flutter warns that a future release will refuse to build such plugins; watch for an update of `nfc_manager` before upgrading Flutter. Only `lib/data/nfc/phone_nfc.dart` uses it.
- **Music from streaming services:** Spotify and Apple Music don't allow copying songs to other devices. Spotify only plays on third-party hardware through its commercial partner SDK, and Apple Music only plays inside Apple's own player. That's why the box plays files the family **uploads** (their recordings, or music they own as files). The upload screen explains this in one line.
- **DM Sans and Fraunces:** SIL OFL 1.1, bundled with the app.
