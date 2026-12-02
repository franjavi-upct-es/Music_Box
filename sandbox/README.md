# Sandbox: app ↔ server ↔ box without hardware

Runs the two services in Docker and lets you test how they talk to each other:

| Service | What runs | Where |
| --- | --- | --- |
| **Server** | The local Supabase stack (Postgres with all migrations + `seed.sql`, Auth, Storage, Realtime, the `device-sync` Edge Function) | `http://127.0.0.1:54321` · Studio `http://127.0.0.1:54323` |
| **Box** | A virtual Music Box (`box/main.ts`) that implements [docs/BOX_API.md](../docs/BOX_API.md): pairing, provisioning, the `device-sync` loop, message delivery and playback, library downloads, and the 24 h message expiry | `http://127.0.0.1:8080` (control page with the box's buttons) |

The virtual box doesn't play sound: "playing" lasts the recording's length.
Its Bluetooth setup is served over HTTP (`/ble/*`) with the same steps and
status codes as the real GATT service.

## Start

```bash
supabase start                                    # first time: downloads the images
docker compose -f sandbox/compose.yaml up --build -d
```

If `supabase start` reuses an older local database, its migrations can be
behind (`supabase migration list --local` shows the gap) and the box's first
sync fails with a 500. Rebuild it with `supabase db reset --local`: it only
touches the local Docker database and erases its data.

## Automatic check

```bash
deno run -A sandbox/e2e.ts
```

Acts as the app against the real server and the virtual box, and checks each
hand-off: pairing (identity only after Play) → claim → wrong Wi-Fi password
(`0xE1`) → provisioning (`5`) → first sync → message **Delivered** → Play on
the box → **Played** → memory downloaded (`on_device`) → message deleted on the
box after its lifetime and on the server at the next sync (play time
fast-forwarded 25 h) → the memory is still there.

The box's message lifetime is **120 s** in the sandbox so you can watch it
(`MESSAGE_LIFETIME_SECONDS=86400 docker compose … up` for the real 24 h).

## With the real app

Build the app against the local server and the virtual box:

```bash
# Android emulator (10.0.2.2 is the computer running Docker)
flutter run \
  --dart-define=SUPABASE_URL=http://10.0.2.2:54321 \
  --dart-define=SUPABASE_PUBLISHABLE_KEY=$(supabase status -o env | sed -n 's/^ANON_KEY="\(.*\)"/\1/p') \
  --dart-define=BOX_SIM_URL=http://10.0.2.2:8080
```

On a real phone, use the computer's LAN address instead of `10.0.2.2`
(same Wi-Fi). Then:

1. Create an account (no email confirmation locally) and the profile.
2. On the box page (`:8080`), press **Hold Stop 3 s**. "Connect a box" finds
   `Music Box MB-4F21`; press **Play** on the box page when the app asks.
3. Pick a Wi-Fi network and type any password of 8+ characters (shorter ones
   simulate a wrong password).
4. Record and send a message: it appears on the box page, the app shows
   **Delivered**. Press **Play** on the box page: the app shows **Played**. Two
   minutes later the box deletes it.
5. Record a memory with **Send to the box now**: it appears under "Library on
   the box" and stays.

`BOX_SIM_URL` only replaces Bluetooth setup; without it the app uses the real
Bluetooth (or the built-in simulation in sample-data mode). Debug Android
builds allow plain HTTP for this; release builds don't.

## Useful

- **Box page** buttons: Play, Stop, Hold Stop (pairing), Sync now, Factory
  reset. `GET /state` returns everything the box holds.
- **Logs:** `docker compose -f sandbox/compose.yaml logs -f box` · Edge
  Function: `docker logs -f supabase_edge_runtime_music-box`.
- **Start over:** factory reset on the box page, and in Studio delete the row
  in `devices` (the e2e script does both).
- **Test-only shortcuts** in `e2e.ts` (cleanup, moving a play time back 25 h)
  use `psql` in the `supabase_db_music-box` container: the service role has no
  direct table rights on this project.
- **Stop:** `docker compose -f sandbox/compose.yaml down` and `supabase stop`.

## What it doesn't cover

Real radio and hardware: BLE pairing/bonding and MTU, Wi-Fi joins, audio
decoding, the ESP32's memory, flash wear, clock drift, NFC, power loss. Those
still need the physical box.
