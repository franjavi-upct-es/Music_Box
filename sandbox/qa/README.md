# QA run: the app, both boxes and the server together

`sandbox/e2e.ts` walks one happy path on your everyday server. The suites here
go further. They claim, remove and break boxes on purpose, so they run on a
**separate QA server**: a second Supabase stack built from this repo's
`supabase/` folder, with its own name and ports. Your `music-box` stack and its
virtual box are not touched.

```sh
make qa                          # up, test, down (about 10 minutes)

sandbox/qa/run.sh up             # QA server + firmware simulator + Deno box in Docker
sandbox/qa/run.sh test           # all suites
sandbox/qa/run.sh test contract  # one suite: contract, boxes or app
sandbox/qa/run.sh down           # remove it all (logs stay in sandbox/qa/.state/logs)
```

`up` always starts from an empty database, so run it again after you change a
migration or an Edge Function.

Needs the Supabase CLI, Docker, Deno, Flutter, `g++` with libcurl, and
ArduinoJson 7 (`arduino-cli lib install ArduinoJson`, or set `ARDUINOJSON` to
its `src` folder). These are the same tools as `sandbox/firmware`.

## What runs where

| Piece | Address | Built from |
|---|---|---|
| QA server (project `music-box-qa`) | API `127.0.0.1:56321`, database `56322` | `supabase/` (migrations, functions, seed) |
| Deno virtual box in Docker, `MB-QA10` | `127.0.0.1:19080`, reaches the server at `supabase_kong_music-box-qa:8000` | `sandbox/box` (like `sandbox/compose.yaml`) |
| ESP32 firmware simulator | started by the suites on `19081`–`19094` | `arduino/ESP32MusicBox` core + `sandbox/firmware` host HAL, built into `.state/box-sim` |

Test boxes use serials `MB-QA01`… with the claim code `CLAIM-QA01`…. The
suites register them in `device_registry` themselves.

## The suites

- **`contract.ts`: the server as the box sees it.** Raw HTTP to `device-sync`:
  - errors and authentication;
  - signed URLs, which use the address the box called and carry `size_bytes`;
  - event ordering and ownership;
  - bad events, which are skipped and counted in `report.rejected` instead of
    failing the sync;
  - the NFC registration window;
  - claiming, re-linking and `remove_device`;
  - expiry, and `keep` (what the box may keep);
  - Storage rules;
  - realtime, including deletions, which reach the app unfiltered and carry
    only the id;
  - `send-invitation`.
- **`boxes.ts`: both box implementations against the server.**
  - Each box goes through the same journeys:
    - setup and its error codes (`0xE1`/`0xE2`/`0xE3`, and an immediate retry
      after `0xE3`);
    - settings, messages and the library;
    - deletions on the server reaching the box;
    - factory reset and re-linking, and "Pair again";
    - removal from the family, then setup by another family.
  - Extra checks run on the firmware only:
    - volume cap, auto-play and scheduled messages;
    - quiet hours;
    - offline play times;
    - power cuts.
  - Faults, on both boxes:
    - a song deleted while the box downloads it over slow Wi-Fi;
    - a 401 from the gateway instead of `device-sync`;
    - the ESP32's 1.9 MB of storage filling up.

  Run a single part with `ONLY=firmware,storage deno run -A sandbox/qa/boxes.ts`.
  The parts are `deno`, `firmware`, `extras`, `download`, `gateway` and
  `storage`.
- **`app`: the app's own code against the server and a box**
  ([test/app_box_server_test.dart](../../test/app_box_server_test.dart)).
  - The code under test:
    - `PairingController` with `SimBoxProvisioningService`;
    - `SupabaseBackend`;
    - `RemoteSync` and realtime;
    - the stores.
  - What it walks through: sign-up, "Connect a box", phone and browser
    recordings, deletions, library uploads, NFC cards, "Pair again", and
    "Remove this box from the family".
  - It runs once against the Deno box and once against the firmware simulator.

Every suite prints `✓`/`✗` per check and exits with the number of failures.
Box and server logs are in `sandbox/qa/.state/logs`.

## Not covered

- The real Bluetooth radio, ESP32 hardware and physical phones. The Bluetooth
  contract is exercised through the boxes' HTTP stand-in.
- HTTPS.
- Audio decoding on the ESP32. `make -C sandbox/firmware test` covers the
  `.m4a` reader.
