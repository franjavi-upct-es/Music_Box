# Developer Handoff · Music Box (Flutter)

> Handoff document between the design (canvas "Music Box — App screens") and development.
> UI language: **English only**. State management: **Riverpod 3**. Navigation: **go_router**.

![Phase 1 screens](phase1_screens.png)

![Phase 2 screens](phase2_screens.png)

![Phase 3 screens](phase3_screens.png)

---

## 1. Project status

| Phase | Scope | Status |
|---|---|---|
| **1** | Project foundation, tokens, theme, models, demo data, router with 5 tabs, shared widgets · **Home**, **Library** (3 screens) and **Family Messages** (4 screens) | ✅ Done |
| **2** | **Onboarding** (5 screens + simulated BLE pairing behind an interface) · **Daily Routines** (list, create/edit, detail) | ✅ Done |
| **3** | **More · Family** (menu, members, invite, permissions) · **Device Management** (device, NFC cards, dial, settings, connection) | ✅ Done |
| **4** | **Real integrations:** Supabase (accounts, data, audio, server-side permissions, realtime), real audio, real Bluetooth, box API | ✅ Done (still to be tested on physical phones) |
| **5** | **More real services:** NFC cards read by the phone, uploading the family's own audio files to the library and the box | ✅ Done (still to be tested on physical phones) |

All **26 canvas screens are built** and wired together, plus 2 new ones (Upload an audio file, the sign-in callback). Every demo simulation has a real counterpart behind the same interface.

**Verification (phases 1–5):**
- `flutter analyze` with no issues.
- **70 Flutter tests** passing: logic, end-to-end flows, server mode with an in-memory backend, the phase 5 services, flows at 160 % text size, and a layout audit of every screen on four phone sizes (iPhone SE to Pixel 10 Pro XL) at 100–200 % text size (`test/layout_test.dart`).
- **22 database tests** running the real migrations on Postgres 18 (PGlite).
- Edge Functions checked with `deno check`.
- Web build and **Android APK** build succeed.

Anything that can't be verified without physical devices (microphone, Bluetooth, NFC) is in the test checklist in [SETUP.md](SETUP.md#9-physical-device-test-checklist).

**Music sources: why uploads.** Spotify and Apple Music don't allow copying songs to other hardware: Spotify only plays on third-party devices through its commercial partner SDK, and Apple Music only plays inside Apple's own player. The box plays offline, so it uses files the family uploads: their recordings, or music they own as files. Details in [SETUP.md §10](SETUP.md#10-licences-and-caveats).

---

## 2. How to run it

```bash
flutter pub get
flutter run                 # Android / iOS / Chrome
flutter test                # tests (screenshots are excluded)
flutter test --run-skipped --tags screenshots --update-goldens   # regenerates the screenshots
```

Requirements: **Flutter 3.50 (stable)** and Dart 3.14.

> ⚠️ Since Flutter 3.47, Material is imported with `package:material_ui/material_ui.dart`. `package:flutter/material.dart` still exists but is deprecated. The project already uses the new import.

**First launch.** The app opens on Home with a local workspace and uses the phone's hardware. With the Supabase URL and publishable key configured, it can reopen a family from an existing session. See [SETUP.md](SETUP.md) for cloud and device setup.

Tests opt in to sample data and simulated hardware through provider overrides.

---

## 3. Structure

```
lib/
├─ main.dart                       App + ProviderScope + MaterialApp.router
├─ core/
│  ├─ config.dart                  --dart-define settings (Supabase)
│  ├─ theme/                       app_colors · app_tokens · app_typography · app_theme
│  ├─ router/app_router.dart       AppRoutes + routerProvider
│  ├─ widgets/                     shared components (see §5)
│  └─ utils/                       format.dart (dates, durations, greetings) · ids.dart (UUID v4)
├─ domain/                         immutable models (device, message, library, routine, family, box)
├─ data/
│  ├─ mock_seed.dart               sample data for tests
│  ├─ stores.dart                  session, boxes, profiles, messages, library, routines
│  ├─ family_store.dart            members, invitations, permission table
│  ├─ box_store.dart               NFC cards, dial, box settings
│  ├─ provisioning.dart            BLE contract (ProvisioningService) + simulated implementation
│  ├─ ble_provisioning.dart        real BLE implementation (flutter_blue_plus)
│  ├─ remote_sync.dart             initial load + realtime
│  ├─ backend/                     Backend contract, Supabase implementation, row mappers
│  ├─ audio/                       recording, preview playback, file picker + duration probe (real + simulated)
│  └─ nfc/                         reading card UIDs with the phone (real + simulated)
└─ features/
   ├─ shell/                       bottom bar (StatefulShellRoute)
   ├─ home/                        Dashboard
   ├─ library/                     Library, Category, Audio detail, actions, Upload an audio file
   ├─ messages/                    Messages, Record, Preview, Delivery, recorder
   ├─ onboarding/                  Welcome, Account, Sign in, Join, Profile, Connect (+ PairingController), Done,
   │                               auth_callback_screen: return from Supabase email links
   ├─ routines/                    Routines, editor (create/edit), detail
   ├─ more/                        More, Family members, Invite, Permissions
   └─ device/                      Device, NFC cards (+ CardActions), Dial, Box settings, Connection (+ test)
assets/fonts/                      DM Sans and Fraunces (OFL), bundled with the app
supabase/                          migrations, Edge Functions, seed, config, database tests
test/                              sync logic, flows, accessibility, server mode
test/screenshots/goldens/          reference screenshots of every screen
```

**Dependency rule:** `features → data → domain`. `core` doesn't depend on `features`, except `app_router.dart`, which assembles them.

---

## 4. Design tokens

Everything lives in `lib/core/theme/`. No raw hex values should appear in screen code.

### 4.1 Colour (`AppColors`)

| Token | Hex | Use |
|---|---|---|
| `ground` | `#F5EFE6` | Page background |
| `surface` | `#FFFDF9` | Cards, inputs, bottom bar |
| `surfaceWarm` | `#FBF4EC` | Tips, "add" elements |
| `border` / `divider` | `#E6DCCF` / `#EFE6DA` | Card outline / row separator |
| `ink` / `inkSoft` / `muted` | `#2A211C` / `#4E423A` / `#6B5D53` | Primary / secondary / meta text |
| `accent` | `#A8481F` | Primary action, selection (white text ≈ 5.9:1) |
| `accentSoft` / `accentTint` | `#F1D9CB` / `#FBEFE7` | Icon background / selected card |
| `pine` · `pineSoft` · `pineInk` | `#2F5D50` · `#DCE8E2` · `#1F4A3E` | Online, *Delivered*, *Played* |
| `amberSoft` · `amberInk` | `#F6E7C8` · `#6E4700` | *Pending*, waiting notices |
| `danger` | `#A12C2C` | Delete |
| `night` · `nightLine` · `nightMuted` | `#2A211C` · `#4A3E36` · `#CBBFB2` | Dark device card |
| Categories | `music #EBC9B4` · `radio #E3D5B0` · `memories #E8CACB` · `wellbeing #CDDBCF` | Background of each category (each with its own `…Ink`) |

Every text/background pair meets WCAG AA (≥ 4.5:1). States never rely on colour alone: they always carry an icon and text.

### 4.2 Typography (`AppTypography` → `TextTheme`)

Fonts are **bundled with the app** (not downloaded from Google Fonts at runtime). This way it works offline and the app makes no third-party requests, which matters for GDPR.

| Style | Font | Size / weight | Where |
|---|---|---|---|
| `displayLarge` | Fraunces | 76 / 500, tabular figures | Recording timer |
| `headlineLarge` | Fraunces | 30 / 600 | Tab title |
| `headlineMedium` | Fraunces | 28 / 600 | Detail title |
| `headlineSmall` | Fraunces | 24 / 600 | "Maria's Music Box" |
| `titleLarge` | Fraunces | 20 / 600 | Card titles, CTA |
| `titleMedium` | DM Sans | 17 / 600 | Top bar |
| `titleSmall` | DM Sans | 16 / 600 | Section headers |
| `bodyLarge` / `bodyMedium` / `bodySmall` | DM Sans | 16 / 15 / 13 | Inputs / body / meta |
| `labelLarge` / `labelMedium` / `labelSmall` | DM Sans | 16·700 / 15·600 / 12·600 | Buttons / row titles / chips |

Shortcut from screens: `context.text.titleSmall`.

### 4.3 Spacing, radii and sizes (`app_tokens.dart`)

- **Spacing:** 2 · 4 · 8 · 12 · 16 · 20 · 24 · 32. Page margin is **20** and card padding is **14**.
- **Radii:** 10 · 12 · 16 (card) · 20 (hero) · pill.
- **Accessibility:** minimum touch target **44**, button **56**, input **48** and avatar **40**.

---

## 5. Components: from canvas to widget

| On the canvas | Widget | File |
|---|---|---|
| White outlined card | `AppCard` | `core/widgets/surfaces.dart` |
| List inside a card | `CardList` | same |
| "Recent messages ··· See all" | `SectionHeader` | same |
| Grey note with icon | `InfoNote` | same |
| Notice (tip / amber) | `Callout` | same |
| Icon in a rounded square | `IconTile` | same |
| Avatar with initial | `InitialAvatar` | same |
| Small chip | `Pill` | same |
| Round 44 × 44 button | `CircleIconButton` | `core/widgets/controls.dart` |
| Flow top bar | `ScreenTopBar` | same |
| "‹ Library" | `BackLink` | same |
| Pill filters | `FilterPills<T>` | same |
| Radio-style option card | `SelectableCard` | same |
| Segmented control (Duration…) | `SegmentedPills<T>` | same |
| Row with a switch | `SwitchRow` | same |
| Menu row (More / Device) | `NavRow` | same |
| Onboarding step scaffold | `OnboardingScaffold`, `FieldLabel` | `features/onboarding/onboarding_widgets.dart` |
| Box illustration | `MusicBoxIllustration` | same |
| Action row | `ActionRow` | same |
| Delivery status chip | `DeliveryStatusChip` | `core/widgets/delivery_status_chip.dart` |
| Dark device card | `DeviceStatusCard`, `ConnectionPill`, `StorageBar` | `core/widgets/device_status_card.dart` |
| Audio waveform | `Waveform` (CustomPainter) | `core/widgets/waveform.dart` |
| Preview playback | `PreviewPlayback` (mixin) | `core/widgets/preview_playback.dart` |
| 5-step tracking | `DeliveryTimeline` | `features/messages/widgets/` |
| Message row | `MessageTile` | same |
| Category tile, track, playlist | `CategoryTile`, `TrackTile`, `PlaylistTile`, `AvailabilityIndicator` | `features/library/library_widgets.dart` |

Icons are Flutter's **Material Icons (rounded)**, equivalent to the hand-drawn icons on the canvas.

---

## 6. Navigation

```
StatefulShellRoute (bottom bar, each tab keeps its own stack)
├─ /home                         DashboardScreen
├─ /library                      LibraryScreen
│  └─ /library/:category         CategoryScreen      (category ∈ music|radio|memories|wellbeing)
│     └─ /library/:category/:id  AudioDetailScreen
├─ /messages                     MessagesScreen
├─ /routines                     RoutinesScreen
│  └─ /routines/:id              RoutineDetailScreen
└─ /more                         MoreScreen
   ├─ /more/family               FamilyScreen
   ├─ /more/permissions          PermissionsScreen
   └─ /more/device               DeviceScreen
      ├─ /more/device/cards      NfcCardsScreen
      ├─ /more/device/dial       DialScreen
      ├─ /more/device/settings   DeviceSettingsScreen
      └─ /more/device/connection ConnectionScreen

Full-screen routes (root navigator, no bottom bar) — flow A:
/compose/record  →  /compose/preview  →  /compose/delivery  →  back to /messages
/routine-editor           new routine       /routine-editor/:id   edit
/invite                   invite someone
/upload?category=…        upload an audio file (category optional)

Onboarding (root navigator):
/welcome → /onboarding/account → /onboarding/profile → /onboarding/connect → /onboarding/done → /home
/sign-in                  existing account   /join?token=…        accept an invitation
/login-callback           return from a Supabase email link (e.g. confirmation, when on)
```

- **Global redirect:** while `session.onboarded` is `false`, any route leads to `/welcome` (except `/join` and `/login-callback`). Once onboarding is complete, onboarding routes redirect to `/home`.
- Always use `AppRoutes`, never hand-written paths.
- An unknown category redirects to `/library`.
- Record → Preview uses `pushReplacement`, so "back" doesn't return to a finished recording.
- Delivery ends with `go(/messages)`, which clears the flow from the stack.
- Tapping the active tab again returns to its first screen.

---

## 7. State (Riverpod)

The providers live in `lib/data/` (`stores.dart`, `family_store.dart`, `box_store.dart`, `remote_sync.dart`, `backend/`, `audio/`):

| Provider | Type | Responsibility |
|---|---|---|
| `clockProvider` | `Provider<DateTime Function()>` | Injectable clock (tests pin it) |
| `initialOnboardedProvider` · `sessionProvider` | Provider / Notifier | First launch, relative's name, family id, sign-up and sign-in |
| `backendProvider` · `syncIssuesProvider` | Provider / Notifier | Local workspace or Supabase and readable sync errors |
| `remoteSyncProvider` | Notifier | Loads the family into every store and applies realtime changes |
| `profilesProvider` | `NotifierProvider<ProfilesStore, …>` | Profiles; `updatePrimary` saves the onboarding profile and renames the box |
| `provisioningServiceProvider` | `Provider<ProvisioningService>` | Bluetooth (real hardware, with a test double) |
| `audioCaptureFactoryProvider` · `previewPlayerFactoryProvider` | `Provider` | Microphone and player (real or simulated) |
| `audioFilePickerProvider` · `audioProbeProvider` | `Provider` | Choose a file on the phone and read its duration (real or simulated) |
| `phoneNfcReaderProvider` | `Provider<PhoneNfcReader>` | Read a card's UID with the phone (real or simulated; unsupported on the web) |
| `pairingProvider` | `NotifierProvider.autoDispose` | "Connect the box" state machine, including claiming the box |
| `devicesProvider` | `NotifierProvider<DevicesStore, …>` | Boxes, online/offline, `markSynced` |
| `currentProfileProvider` · `currentDeviceProvider` | `Provider` | Profile and box in focus |
| `messagesProvider` | `NotifierProvider<MessagesStore, …>` | Messages, sending and **sync rules** |
| `currentMessagesProvider` | `Provider` | Messages for the current box, sorted |
| `messageDraftProvider` | `NotifierProvider<MessageDraftStore, MessageDraft>` | Draft for the Record → Preview → Delivery flow |
| `libraryProvider` · `playlistsProvider` | `NotifierProvider` | Library, **upload**, copy to the box, delete, playlists |
| `routinesProvider` · `sortedRoutinesProvider` · `nextRoutineProvider` | Notifier / Provider | Routines (save, duplicate, pause, delete), sorted by time, and next run |
| `recorderProvider` | `NotifierProvider.autoDispose` | Recorder; released when leaving the screen |
| `familyProvider` · `currentMemberProvider` | Notifier / Provider | Members and roles (there is always at least one admin) |
| `invitationsProvider` | Notifier | Invite (rejects duplicates), resend, cancel |
| `permissionsProvider` | Notifier | Values of the optional cells; `isAllowed(role, action)` |
| `nfcCardsProvider` | Notifier | Register (UID read by the box or **by the phone**), assign direct content or a category, enable, rename, forget |
| `dialProvider` · `boxSettingsProvider` | Notifier | Dial positions and box settings |
| `connectionTestProvider` | `NotifierProvider.autoDispose` | Step-by-step connection diagnostics |

Screens use `ref.watch` to read and `ref.read(x.notifier).action()` to modify. No code generation, to keep the project simple.

---

## 8. Business rules already implemented

1. **Delivery states** (`DeliveryStatus`): `draft → uploaded → pending → delivered → played`.
   - *Delivered* = the audio **is stored on the box**, not just on the server.
   - *Played* only appears once the box reports the event.
2. **Remote send** (`MessagesStore.submit`): the message becomes *uploaded*. After the latency:
   - if the box is online, it becomes *delivered*;
   - otherwise, *pending*.
   - With Supabase, the box drives these transitions through `device-sync`; the app only reflects them.
3. **Reconnection:** when a box comes back online, all its waiting messages become *delivered* (`ref.listen` on `devicesProvider`). Covered by a test.
4. **Offline content:** only `Availability.onDevice` counts as available. If the box is offline, "Send to the box" doesn't start the copy and shows a notice.
5. **Recording:** 5:00 maximum. *Finish* is only enabled from 1 s. Closing with recorded audio asks for confirmation.
6. **Routines:**
   - `Routine.nextRun()` respects weekdays and pauses (`pausedUntil`).
   - `MissedPolicy.skip` is the default ("don't play by surprise").
   - A duplicated copy starts disabled.
   - "Pause a week" resumes on its own; "Resume now" cancels it.
   - On save, the app says whether the routine is already on the box or will arrive when it reconnects.
7. **Onboarding and pairing:**
   - Phases: Bluetooth permission → scan → connect → **physical confirmation** (Play on the box) → claim → Wi-Fi → provisioning with visible steps.
   - Boxes already linked to another family are listed but can't be selected.
   - If the Wi-Fi fails, the error is explained and the user can retry without pairing again.
   - Sign-up validation: email, password ≥ 8, confirmation and acceptance of the terms.
8. **Permissions** (`PermissionPolicy`, sealed type `Always | OwnOnly | Never | Optional`):
   - *Add people* is never open to relatives or carers.
   - *Change box settings* is never allowed for relatives; for carers it is optional and starts off.
   - Only `Optional` cells have a switch. The last admin can't be demoted.
9. **NFC cards** (flow B):
   - Register → the box reads the UID → the content is chosen in the same sheet.
   - *Direct* plays one thing (messages, a playlist or a specific message). *Category* opens a category that is browsed with the dial.
   - A disabled card is ignored by the box; cards with no content are marked *Not linked*.
   - From Library, "Link to an NFC card" assigns the track to an existing card. In Delivery, the real active cards are offered.
10. **Box settings:**
    - Maximum volume (30–100 %), spoken hints, quiet hours and playback order.
    - Default policy for missed routines, "family messages go first" and overnight updates.
    - Voice messages always expire 24 hours after the box first plays them (box, server and app); messages linked to an NFC card are kept. Recordings to keep go to the library's Memories category ("Record a memory").
    - If the box is offline, the app warns that changes will apply when it reconnects.
11. **Sign-in (prototype):** email and password only; new accounts are signed in at once (email confirmation is off on the live project).
12. **Phone NFC:**
    - "Register a new card" asks how to read it: phone (works with the box offline) or box. Phones without NFC go straight to the box; NFC switched off is explained.
    - UIDs are normalised (`04:A3:5B:1C`) on the phone and in the database, so a card can't be registered twice.
    - If the server refuses the card, it disappears from the list and the reason is shown.
13. **Uploading audio:**
    - MP3, M4A/AAC, WAV, OGG/Opus, FLAC; up to 50 MB and 2 hours. Other files are refused before uploading, with the reason.
    - Title, artist and year are suggested from the file name ("Artist - Title (1962).mp3").
    - Needs "Manage music" (family: always; carers: optional). Without it the screen explains why.
    - "Send to the box now" (on by default) queues the download; if the box is offline it downloads on reconnection.
    - Deleting an item also deletes its file from Storage.
14. **Connection diagnostics:** checks the phone, the service and the box. If the box is offline, it explains what to check and that waiting messages will download when it comes back.

---

## 9. Integrations (phases 4–5)

### 9.1 Architecture

```
UI ──► Stores (Riverpod) ──► Backend ──┬─ LocalBackend     (records are persisted on the phone)
          ▲                            └─ SupabaseBackend  (Auth · Postgres · Storage · Realtime · Functions)
          └──── RemoteSync ◄── watch(familyId): MessageChanged · DeviceChanged · CardChanged · AudioAvailabilityChanged
```

- **Optimistic:** each store updates the UI instantly and writes to the server in the background (`ref.remote(...)`). If the server rejects it (missing permission, offline…), a readable notice appears on any screen (`syncIssuesProvider` + `rootMessengerKey`).
- **Same ids on phone and server:** new rows use UUID v4 generated on the phone (`core/utils/ids.dart`), so there is no id swap after saving.
- **Hydration:** `RemoteSync.load()` fills every store after sign-in, after creating the profile and after pairing. It then listens for realtime changes.
- **Box presence:** online if it reported within the last 2 min. The app re-evaluates this every 30 s.
- **Rejected message:** kept as a **draft**, so the recording isn't lost.
- **Box settings:** writes are debounced (600 ms) so the volume slider doesn't send one request per step.

### 9.2 Server-side security

- **RLS on all 18 tables.** `has_permission(family, action)` mirrors `PermissionPolicy`, and a constraint prevents overwriting the fixed cells of the permission table.
- **Data only the server changes.**
  - A message's delivery status is only changed by the box (column privileges); the app can only edit its drafts.
  - The sender name is set by the server from the membership, not by the app.
  - The app can only change a box's name, room and profile; never its status.
- **Unreachable secrets.** The factory registry and the box secrets live in tables with no policies, invisible to every client.
- **Last admin.** A trigger prevents a family from being left without an admin.
- **Storage:** private bucket `audio/<family>/<messages|library|photos>/…`. Reading requires membership; uploading depends on each folder's permission. The bucket only accepts audio and images up to 50 MB (migration 05).
- **Cards from the app:** inserting into `nfc_cards` requires "Change box settings" and a box of the same family; a trigger normalises the UID and rejects malformed ones.

### 9.3 Pieces and files

| Piece | Implementation | File |
|---|---|---|
| Configuration | `--dart-define` (URL and publishable key) | `core/config.dart` |
| Server contract | `Backend`, `LocalBackend`, `FamilySnapshot`, `RemoteChange` | `data/backend/backend.dart` |
| Supabase | Auth, tables, Storage (audio upload), Realtime, RPC and Functions; errors translated into readable messages | `data/backend/supabase_backend.dart` |
| Rows ↔ domain | Pure mappers, with tests | `data/backend/mappers.dart` |
| Synchronisation | Initial load and realtime | `data/remote_sync.dart` |
| Recording | `record`: AAC .m4a at 64 kbps (Opus on web), real levels for the waveform, permission with "Open settings" | `data/audio/audio_capture.dart` |
| Playback | `just_audio` with a local file or a signed URL (30 min) | `data/audio/preview_player.dart`, `core/widgets/preview_playback.dart` |
| Bluetooth | `flutter_blue_plus`, GATT protocol, Android 12+/iOS permissions, LE Secure Connections | `data/ble_provisioning.dart` |
| Claiming the box | Factory code → `claim_device` → the secret travels to the box over BLE | `features/onboarding/pairing_controller.dart` |
| Accounts | Sign-up (confirmation off for the prototype), sign-in, invitation by link `musicbox://app/join?token=` | `features/onboarding/sign_in_screen.dart`, `join_screen.dart` |
| Database | 4 migrations + `seed.sql` + `config.toml` | `supabase/` |
| Box API | `device-sync` (events + data + signed URLs) and `send-invitation` | `supabase/functions/` |
| Firmware | BLE and HTTPS contract, events, behaviour rules | **[BOX_API.md](BOX_API.md)** |
| Phone NFC | `nfc_manager` 4: Android tag id; iOS MIFARE / ISO 7816 / ISO 15693 / FeliCa identifiers | `data/nfc/phone_nfc.dart`, `features/device/nfc_cards_screen.dart` |
| Uploads | `file_picker` (document picker, no permissions), duration via `just_audio`, Storage + `audio_items` in one call (file removed if the row fails) | `data/audio/audio_file_picker.dart`, `data/audio/picked_audio.dart`, `features/library/upload_audio_screen.dart` |
| Database (phase 5) | UID normalisation, app-side card insert policy, bucket limits | `supabase/migrations/20261123000005_phone_cards_and_uploads.sql` |

### 9.4 Still needed for production

- **Push notifications** to the family (FCM/APNs) when a message is played. The box doesn't need them: it syncs every 60 s.
- **Per-box time zone** (`timezone` field on `devices`) for routines.
- **Upload progress:** Supabase's Flutter Storage client has no progress callback, so the upload shows an indeterminate bar. For very large files, switch to resumable (TUS) uploads.
- **"Record a memory"** in Library (reuse the message recorder and save to the library instead of sending).
- **Internet radio and public-domain archives** as extra sources (not chosen for this phase).
- **Profile photo** (`image_picker`). The `photos/` folder and its policies already exist.
- **Commercial `flutter_blue_plus` licence** if the project is commercialised, and an `nfc_manager` update before newer Flutter releases (see SETUP §10).

---

## 10. Accessibility (mandatory on every new screen)

- Touch targets ≥ 44 px. Icon buttons carry a `tooltip`, which also serves as the screen reader label.
- States combine icon and text (`DeliveryStatusChip`, `AvailabilityIndicator`, `ConnectionPill`).
- Headers are marked with `Semantics(header: true)`. Decorative elements (vinyl, waveform, avatars) go inside `ExcludeSemantics`.
- Elements must grow with the system text size instead of clipping (for example, the category grid uses `IntrinsicHeight`). The 160 % text test must stay green.

---

## 11. Tests

| Test | What it guarantees |
|---|---|
| Sync rules (2) | *Pending* → *Delivered* on reconnection; drafts aren't sent |
| Routines (2) | Weekday labels and next-run calculation |
| Home | The main screen renders with demo data |
| Library → Music → Moon River | Nested navigation inside the tab |
| Record → Preview → Send now | Full flow A, end to end |
| 160 % text (3) | No overflow on the 5 tabs, audio detail, onboarding and the 8 More/Device screens |
| Full first launch | Welcome → sign-up → profile → Bluetooth (with a Wi-Fi error and retry) → Home with the renamed box |
| Routines (flow) | Switch, validation, create, pause a week and delete |
| Onboarding profile | Renames the box ("Carmen's Music Box") |
| Permissions (3) | Critical actions admin-only, last admin protected, duplicate invitations rejected |
| Registered card | Starts with no content and can open a category |
| More → Family | Change a role and invite (with email validation) |
| Device | Register a card, assign a category and run diagnostics with the box offline |
| Row mappers (6) | Messages, routines, settings, boxes (online/offline), cards, permissions and invitations match the SQL schema |
| Server mode (7) | Family load, realtime, send with audio upload, draft when the server rejects, debounced routine/permission/settings writes, card registration, pairing that hands the secret to the box |
| Recorder | Microphone permission denied without crashing |
| **Phase 5 (16, `test/services_test.dart`)** | UID formatting/normalisation; file type, size and tag guessing; `audio_items` row; phone card added / duplicate refused / removed when the server refuses; upload sends the file and requests it on the box; Upload screen end to end and refusal of a PDF; NFC by phone, duplicate, phones without NFC; email link through `/login-callback` (signs in, or offers Sign in), refused link |
| **Layout (20, `test/layout_test.dart`)** | Every screen with the real fonts on iPhone 13, iPhone SE, 360-wide Android and Pixel 10 Pro XL (with safe areas) at 100–200 % text: no overflows, and up to 150 % no word split over two lines |
| **Database (22, `supabase/tests`)** | Claim a box (and not twice), invisible secrets, isolation between families, *Pending*/*Delivered*/*Played* only forward, settings by role, fixed cells, invitations, routines, deleting own messages, protected columns, last admin, NFC registration, Storage, box reports; **phase 5:** cards added from the app (normalised, family refused, no duplicates), the box not duplicating a phone-registered card, uploads following "Manage music" and the bucket limits |
| Screenshots (excluded by default) | Visual reference in `test/screenshots/goldens/` |
