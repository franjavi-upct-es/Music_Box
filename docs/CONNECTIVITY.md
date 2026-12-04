# How the app, the box and the server connect

Companion to [BOX_API.md](BOX_API.md) (the contract) and
[sandbox/README.md](../sandbox/README.md) (the laptop server). This page decides
**which link carries what** and lists what has to be true for it to work.

## 1. The three links

```
            Bluetooth LE (nearby, setup)
   Phone  ───────────────────────────────  Box (ESP32)
     │                                      │
     │ HTTPS/HTTP                           │ Wi-Fi → HTTP(S), every 60 s
     │ (Supabase: auth, data, uploads)      │ (device-sync: events up,
     ▼                                      ▼  settings + signed audio URLs down)
              Server (laptop: Supabase in Docker)
```

The phone and the box **never need to be on the same network**. After setup,
everything goes through the server: the phone writes, the box picks it up on its
next sync (≤ 60 s) and reports back (Delivered, Played, on the box).

## 2. Bluetooth + Wi-Fi: who does what

| Job                                                                           | Link                                    | Why                                                                                                                          |
| ----------------------------------------------------------------------------- | --------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| Find the box, prove you're next to it (a button press), read serial + claim code | **Bluetooth LE**                        | Works before the box has any network; physical confirmation stops strangers claiming it                                      |
| Give the box the Wi-Fi password, server address and its secret                | **Bluetooth LE** (encrypted link)       | Same moment, never travels over the Internet                                                                                 |
| Change Wi-Fi later / box moved house                                          | **Bluetooth LE**                        | Box has no screen; the phone must be next to it anyway                                                                       |
| Messages, music, routines, cards, settings, status                            | **Wi-Fi → server**                      | Works from anywhere; files are MB, far beyond Bluetooth's practical ~10–30 KB/s                                              |
| Setup when Bluetooth isn't available (web build, broken BLE)                  | **Wi-Fi hotspot of the box** (fallback) | The firmware already serves `/api/identity`, `/api/provision` on `192.168.4.1` with the same JSON as the BLE characteristics |
| Nearby control with no Internet at the house (optional, later)                | Bluetooth LE                            | Settings/routines are a few KB; audio stays on Wi-Fi                                                                         |

So "both Bluetooth and Wi-Fi" means: **Bluetooth for setup and recovery, Wi-Fi
for everything else**, with the box's own hotspot as the fallback for setup.
Keep Bluetooth advertising to pairing mode (hold Stop 3 s, 5 min): on the ESP32
both radios share one 2.4 GHz antenna and the BLE stack costs RAM (use NimBLE
rather than Bluedroid).

## 3. What was easy to forget

1. **The server address the box gets.** The app used to send the box _its own_
   server URL. From the Android emulator that is `10.0.2.2`, through an SSH
   tunnel `127.0.0.1`: both mean nothing to the box. Fixed: the app now sends
   `BOX_SERVER_URL` (the laptop's Wi-Fi address, written by
   `sandbox/server.sh up`); it falls back to `SUPABASE_URL`.
2. **The laptop's address changes.** DHCP gave this laptop a new address during
   one afternoon. The box stores the URL from setup, so it would lose the
   server. Use a fixed address (DHCP reservation on the router / hotspot), or a
   name (`<laptop>.local` via mDNS, which the ESP32 can resolve), or a stable
   public URL (hosted Supabase, or a tunnel). The contract also has **no way to
   change only the server address** of a linked box (a Wi-Fi change keeps the
   old cloud credentials): add `api_url` to the Wi-Fi-change write, or unlink
   and set up again.
3. **One network that lets devices talk to each other.** Box, laptop and phones
   must reach each other. University/office Wi-Fi usually blocks
   device-to-device traffic (client isolation), uses WPA2-Enterprise (eduroam:
   username + password, poorly supported on ESP32) or a captive portal. **The
   ESP32 only does 2.4 GHz.** For demos: a phone hotspot or a small travel
   router with a 2.4 GHz network, laptop + box + phones on it.
4. **"Send messages from anywhere" needs a public server.** A laptop server is
   only reachable on its own network. Relatives away from home need the hosted
   Supabase project (HTTPS) or a tunnel (Tailscale, Cloudflare Tunnel). The box
   then needs **TLS** (`WiFiClientSecure` + the CA certificate).
5. **The firmware doesn't have the cloud side yet.** `arduino/CodWifiSunet.ino`
   is a hotspot with a local web page: no BLE GATT service, no `device-sync`, no
   NFC reader, and sound is a piezo (no MP3/AAC decoding, no I2S amplifier, no
   SD card for 50 MB files). The virtual box in `sandbox/box` is the reference
   implementation of the contract until then.
6. **Security of the fallback hotspot.** Its password is fixed (`12345678`) and
   its HTTP API has no login: anyone in range can control the box. Generate a
   per-box password (printed on the label) and require the button-press
   confirmation before `/api/provision`, as BLE does.
7. **Clock and time zone.** Routines and quiet hours use the box's local time.
   NTP needs Internet (fine on a hotspot); the time zone is still a pending
   field on `devices` (BOX_API.md §3.2).
8. **Testing Bluetooth needs real phones.** Emulators have no Bluetooth: the
   sandbox swaps BLE for HTTP (`BOX_SIM_URL`). Real BLE: the iPhone 13 and a
   physical Android phone against the real box.
9. **Firewall vs. virtual box.** `sandbox/lan-firewall.sh` blocks port 8080 by
   default, so a _real phone_ can't reach the virtual box's BLE stand-in over
   Wi-Fi. Use `BLOCK_PORTS="54320:54329"` while testing the virtual box from a
   phone.

10. **A box that loses its secret couldn't be linked again.** Fixed: after
    a factory reset (or a re-flash) the box advertises that it has no
    credentials; "Pair again" (or "Connect a box") then claims it again, and
    the server accepts it from an administrator of **the family that owns
    it**, with the same proof as the first time (claim code after a button
    press on the box). The box keeps its id, name, settings, routines and cards, gets a
    new secret, and is sent again what it lost: unplayed messages go back to
    *Pending* and library audio is downloaded again
    (`supabase/migrations/…_relink_device.sql`). Another family still gets
    "belongs to another family": a box changes hands only after its family
    removes it.

## 4. Found while running the sandbox (3 Dec 2026)

Full run on the Pixel emulator against the laptop server and the virtual box:
create account → profile → Connect a box (scan, a button press to confirm, Wi-Fi) → box
online in the app → record and send a voice message → Delivered → Play on the
box → Played.

- **Fixed: no voice message from the app ever reached the server.** New messages
  get their id on the phone, but `SupabaseBackend.sendMessage` took any UUID to
  mean "already saved" and sent an update, which the database refuses
  (`permission denied for table messages`); the message fell back to _Draft_.
  The audio uploaded fine, so only the gateway log showed it. Tests didn't catch
  it: `sandbox/e2e.ts` uses supabase-js directly and the Flutter tests use a
  fake backend. Now: insert new messages; for a draft already on the server,
  update only the columns the app may change.
- **Fixed: the box got the phone's server address** (point 1 above). The virtual
  box now shows what it received in `/state` (`cloud.from_app`) and its log.
- Open: when a send fails, the message stays as a draft **only on the phone**
  (it was never saved on the server), so it disappears when the app restarts.
  Keep unsent drafts on the device or retry automatically.
- Not covered by an automated test yet: sending a message through the app's real
  backend needs a claimable box; a second test box in `seed.sql` would let
  `test/live_server_test.dart` cover it.

## 5. Demo setup that works today

- Laptop runs `sandbox/server.sh up` (server + virtual box).
- Android emulator:
  `--dart-define-from-file=config/supabase_emulator.json --dart-define=BOX_SIM_URL=http://10.0.2.2:8080`.
- Real phone on the same network: `config/supabase_lan.json` and
  `BOX_SIM_URL=http://<laptop IP>:8080`.
