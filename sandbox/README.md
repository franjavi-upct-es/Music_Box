# Sandbox: app ↔ server ↔ box without hardware

Runs the two services in Docker and lets you test how they talk to each other:

| Service | What runs | Where |
| --- | --- | --- |
| **Server** | The local Supabase stack (Postgres with all migrations + `seed.sql`, Auth, Storage, Realtime, the `device-sync` Edge Function) | `http://127.0.0.1:54321` · Studio `http://127.0.0.1:54323` |
| **Box** | A virtual Music Box (`box/main.ts`) that implements [docs/BOX_API.md](../docs/BOX_API.md): pairing, provisioning, the `device-sync` loop, message delivery and playback, library downloads, and the 24 h message expiry | `http://127.0.0.1:8080` (control page with the box's buttons) |

The virtual box doesn't play sound: "playing" lasts the recording's length.
Its Bluetooth setup is served over HTTP (`/ble/*`) with the same steps and
status codes as the real GATT service.

## The laptop as the server

**Shortcut:** the `Makefile` at the repository root wraps everything below:
`make run PHONE=<emulator|android|iphone> BOX=<sim|real>` starts the server if
needed and builds the app with the right configuration (table in
[docs/CONNECTIVITY.md §5](../docs/CONNECTIVITY.md)); `make box-pair`,
`make box-play`, `make box-reset` press the virtual box's buttons.

`sandbox/server.sh` runs the whole environment on this laptop and keeps it
running in the background (Docker) until you shut it down. Data (accounts,
families, messages, files) lives in Docker volumes, so it survives `down`/`up`
and reboots.

```bash
sandbox/server.sh up        # start, apply new migrations, start the virtual box
sandbox/server.sh status    # containers, addresses, health, row counts
sandbox/server.sh accounts  # logins in the database and the family each belongs to
sandbox/server.sh ssh       # how to connect through an SSH tunnel instead
sandbox/server.sh logs      # follow Auth, API gateway and box logs
sandbox/server.sh down      # shut everything down, keep the data
sandbox/server.sh wipe      # shut down and erase all data (asks first)
```

`up` writes one app config per way of reaching the laptop (git-ignored, since
the Wi-Fi address changes):

| Phone | Config | Server address |
| --- | --- | --- |
| Real phone on the same Wi-Fi | `config/supabase_lan.json` | `http://<laptop LAN IP>:54321` |
| Android emulator on this laptop | `config/supabase_emulator.json` | `http://10.0.2.2:54321` |
| SSH tunnel, or Android over USB with `adb reverse tcp:54321 tcp:54321` | `config/supabase_tunnel.json` | `http://127.0.0.1:54321` |

```bash
flutter run --dart-define-from-file=config/supabase_lan.json
```

A build with a server config opens on **Welcome**: *Get started* creates an
account with name, email and password (no confirmation email: the demo signs
in straight away), *I already have an account* signs in with email and
password. Supabase Auth stores the password as a bcrypt hash in
`auth.users`; a trigger gives every login a row in `public.accounts` (its
profile), and the family it creates or joins links to the same user id
(`members.user_id`). `sandbox/server.sh accounts` shows the chain.

**Network exposure.** The Supabase CLI publishes its ports on every network
interface, and Docker's published ports bypass `ufw`. Phones only need the API
gateway (`54321`, protected by the publishable key and row-level security);
without a firewall rule, Postgres (`54322`, user `postgres` / password
`postgres`), Studio (`54323`, no login), Mailpit, analytics and the box page
(`8080`) are reachable from the same network too. Close them with:

```bash
sudo sandbox/lan-firewall.sh install    # now, at every boot and Docker restart
sandbox/lan-firewall.sh ports           # no sudo: which published ports are open/blocked
sudo sandbox/lan-firewall.sh status     # the rules and how many packets they dropped
sudo sandbox/lan-firewall.sh uninstall  # back to everything reachable
```

(`apply` / `remove` do the same without the boot service.) The rules sit in
Docker's `DOCKER-USER` chain and in `INPUT`, match the port the other computer
asked for, and leave this laptop, its containers and other ports alone; Studio
stays available here on `http://127.0.0.1:54323` or through `sandbox/server.sh
ssh`. `sandbox/lan-firewall.test.sh` checks them in a throwaway container
(see its header) without touching this computer's firewall.

On iOS the first connection shows the Local Network permission prompt; allow
it. Android release builds refuse plain HTTP; use a debug build for the demo.

Check the server from the app's own code (signs up a new demo account each run):

```bash
flutter test --run-skipped --tags live --dart-define-from-file=config/supabase_lan.json
```

## Start by hand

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

1. Create an account (no email confirmation locally) and the profile. With
   `sandbox/server.sh up`, add `--dart-define-from-file=config/supabase_emulator.json`
   (it also sets `BOX_SERVER_URL`, the address the box is given).
2. On the box page (`:8080`), press **Hold Stop 3 s** (the virtual box's
   stand-in for the real box's two outer buttons). "Connect a box" finds
   `Music Box MB-4F21`; press **Play** (or Stop) on the box page when the app
   asks you to press a button on the box.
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
  reset. `GET /state` returns everything the box holds. `STORAGE_TOTAL_BYTES`
  sets the virtual box's storage (default 8 GiB).
- **Logs:** `docker compose -f sandbox/compose.yaml logs -f box` · Edge
  Function: `docker logs -f supabase_edge_runtime_music-box`.
- **Start over:** factory reset on the box page, and in Studio delete the row
  in `devices` (the e2e script does both).
- **Test-only shortcuts** in `e2e.ts` (cleanup, moving a play time back 25 h)
  use `psql` in the `supabase_db_music-box` container: the service role has no
  direct table rights on this project.
- **Stop:** `sandbox/server.sh down` (or `docker compose -f sandbox/compose.yaml down` and `supabase stop`).

Which link carries what (Bluetooth for setup, Wi-Fi for the rest) and what a
real box and demo network still need: [docs/CONNECTIVITY.md](../docs/CONNECTIVITY.md).

## What it doesn't cover

Real radio and hardware: BLE pairing/bonding and MTU, Wi-Fi joins, audio
decoding, the ESP32's memory, flash wear, clock drift, NFC, power loss. Those
still need the physical box.
