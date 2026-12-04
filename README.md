# Music Box · Family app (Flutter)

Mobile app for the relatives and carers of the **Interactive Nostalgia & Well-being Music Box**. They use it to manage the audio library, send voice messages from anywhere and configure the device, which has no screen.

- **Stack:** Flutter 3.50 · Riverpod 3 · go_router · Material 3 (`material_ui`)
- **UI language:** English only
- **Launch** — The app opens on Home. Fresh installs use the microphone, Bluetooth and NFC on supported phones without an account. Test fixtures are used by automated tests.
- **Data** — Imported audio, voice drafts, routines, NFC cards and device settings are saved on the phone. A build configured with a server opens on Welcome, where people create an account or sign in with email and password, and then syncs their family through it.
- **Music on the box:** the family uploads their own recordings and music files; the box downloads them and plays offline. (Spotify and Apple Music don't allow copying songs to other devices.)
- **Backend:** `supabase/` (migrations with RLS, box API, Edge Functions). Setup guide in **[docs/SETUP.md](docs/SETUP.md)**; firmware contract in **[docs/BOX_API.md](docs/BOX_API.md)**. How app, box and server connect (Bluetooth vs Wi-Fi, what a demo network needs): **[docs/CONNECTIVITY.md](docs/CONNECTIVITY.md)**.

```bash
flutter pub get
flutter run                                   # open the local workspace
flutter test                                  # includes the phone and text-size layout audit
cd supabase/tests && npm install && npm test  # 25 database tests

# The laptop as the server (Supabase in Docker, email + password login),
# with the phone and box you have (`make` lists everything):
make run PHONE=emulator BOX=sim               # Android emulator + virtual box
make run PHONE=android  BOX=real              # Android phone by USB + ESP32 over Bluetooth
make run PHONE=iphone   BOX=sim               # iPhone (built on Linux) + virtual box
make which PHONE=… BOX=…                      # what it would use, without running anything
make test                                     # analyzer + Flutter + database tests
make down                                     # shut the server down, data is kept

# Demo for visitors + QR code (build/demo_qr.png). Static files only: it never
# contacts the server, and each visitor's copy lives in their browser.
make demo                                     # clickable design screens (demo/design.html), port 8091
make demo-app                                 # the Flutter app built for the web, with sample data
make demo LAN=1                               # QR for this laptop's Wi-Fi address instead of the devtunnels link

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
