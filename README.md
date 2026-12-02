# Music Box · Family app (Flutter)

Mobile app for the relatives and carers of the **Interactive Nostalgia & Well-being Music Box**. They use it to manage the audio library, send voice messages from anywhere and configure the device, which has no screen.

- **Stack:** Flutter 3.50 · Riverpod 3 · go_router · Material 3 (`material_ui`)
- **UI language:** English only
- **Launch** — The app opens on Home. Fresh installs use the microphone, Bluetooth and NFC on supported phones without an account. Test fixtures are used by automated tests.
- **Data** — Imported audio, voice drafts, routines, NFC cards and device settings are saved on the phone. A configured Supabase build can reopen an existing signed-in family and use cloud sync.
- **Music on the box:** the family uploads their own recordings and music files; the box downloads them and plays offline. (Spotify and Apple Music don't allow copying songs to other devices.)
- **Backend:** `supabase/` (migrations with RLS, box API, Edge Functions). Setup guide in **[docs/SETUP.md](docs/SETUP.md)**; firmware contract in **[docs/BOX_API.md](docs/BOX_API.md)**.

```bash
flutter pub get
flutter run                                   # open the local workspace
flutter test                                  # includes the phone and text-size layout audit
cd supabase/tests && npm install && npm test  # 22 database tests

# To reopen a stored Supabase session:
flutter run --dart-define=SUPABASE_URL=https://<ref>.supabase.co \
            --dart-define=SUPABASE_PUBLISHABLE_KEY=<key>
# Existing live project configuration and Linux iPhone build:
flutter run --dart-define-from-file=config/supabase_live.json
tool/install_ios.sh
```

For a physical iPhone with NFC, follow the [Xcode installation steps](docs/SETUP.md#install-on-an-iphone-with-xcode).

The full developer handoff (tokens, components, routes, providers, business rules and integrations) is in **[docs/HANDOFF.md](docs/HANDOFF.md)**.

Fonts: DM Sans and Fraunces, both under the SIL Open Font License 1.1.
