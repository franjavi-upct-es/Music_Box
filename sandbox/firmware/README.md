# ESP32 firmware in the sandbox

The ESP32 box's logic (`arduino/ESP32MusicBox/src/core`) is plain C++ behind a
hardware interface (`hal.h`). The real box runs it with `src/esp32` (GPIO,
DAC, RC522, DS3231, NimBLE, Wi-Fi). This folder runs the same code on the
laptop with a simulated board, against the local Supabase stack.

```sh
make -C sandbox/firmware          # simulator + unit tests + .m4a reader test
make -C sandbox/firmware test     # 151 unit checks, plus the .m4a check if ffmpeg is installed
make -C sandbox/firmware run      # simulator on http://localhost:8081 (control page)
make -C sandbox/firmware esp32    # compile the real firmware (arduino-cli)
```

## End-to-end, with the real backend

`supabase start` first. Then:

```sh
# The existing scenario (pairing, messages, memories, 24 h expiry), with the
# firmware instead of the Docker virtual box:
# AUTO_PLAY=0: e2e.ts presses Play to hear the message, like the Deno box
# (this box plays messages by itself the moment they arrive).
AUTO_PLAY=0 SERIAL=MB-FW01 CLAIM_CODE=CLAIM-FW01 make -C sandbox/firmware run &
BOX_URL=http://127.0.0.1:8081 deno run -A sandbox/e2e.ts

# What the ESP32 box adds (starts its own simulator on :8082, ~5 min):
# button pairing, RTC corrected by the server, a mood with the feeling knob,
# a message playing the moment it is delivered, a reminder routine at the
# box's local time, a power cut with play_late / skip, a press stopping the
# music / the same button resuming it / another changing to its mood's
# playlist, a disk on the reader (motor spins; lift = pause, back = carry on),
# the app's "add card".
deno run -A sandbox/e2e_firmware.ts
```

`e2e_firmware.ts` adds MB-FW01 / CLAIM-FW01 to `public.device_registry`. For
the `e2e.ts` line, add it once yourself (or let `e2e_firmware.ts` do it):

```sh
docker exec supabase_db_music-box psql -U postgres -c \
  "insert into public.device_registry (serial, claim_code_hash) values ('MB-FW01', public.hash_secret('CLAIM-FW01')) on conflict do nothing"
```

The app can also drive the simulator: build it with `BOX_SIM_URL` pointing at
the simulator, as with the Docker virtual box.

## The simulator's HTTP API

It has the same API as `sandbox/box/main.ts`, plus the new hardware:

| Route | What it does |
|---|---|
| `POST /buttons/mood/{1,2,3}` | press BT1 (sad), BT2 (neutral), BT3 (happy) |
| `POST /buttons/hold/{1,2,3}` | hold one button 1.7 s (any press length counts as one press) |
| `POST /buttons/stop` | stop what plays (no button does this on the box) |
| `POST /buttons/pair-combo` | hold BT1 + BT3 for 3 s (pairing) |
| `POST /knob {"value":0..100}` | POT1, volume (-1 = no knob: max_volume) |
| `POST /feeling {"value":0..100}` | POT2, how strong the mood is |
| `POST /nfc/tap {"uid":"04:A3:5B:1C"}` | a card or disk put on the RC522 (a disk with content: the motor spins) |
| `POST /nfc/lift` | take it off (its music pauses, the motor stops) |
| `POST /rtc {"shift_s":N}` or `{"lost_power":true}` | a wrong or reset RTC |
| `POST /wifi {"up":false}` | lose the Wi-Fi |

Environment variables: `PORT` (8081), `DATA_DIR`, `SERIAL`, `CLAIM_CODE`,
`CLOUD_URL`, `SYNC_INTERVAL_SECONDS` (10), `MESSAGE_LIFETIME_SECONDS` (120,
standing in for 24 h), `PLAYBACK_SPEED`, `BOX_TZ` (Spain), `AUTO_PLAY` (1),
`AUDIO_PLAYER` (e.g. `mpv --no-video` to hear the audio), `RTC_LOST`,
`STORAGE_TOTAL_BYTES` (8 GiB; `1966080` is the ESP32's LittleFS partition, to
see the box fill up). `CLOUD_URL` replaces the address of the `api_url` the app
sends; downloads go to that same address, as on the ESP32 (BOX_API §3.2).

## Files

- `host_hal.*`: the simulated board. Audio runs on a timer, or through
  `AUDIO_PLAYER`. HTTP goes through libcurl. The RTC is an offset kept in
  `DATA_DIR/rtc.txt`, so it survives restarts like the real coin cell.
- `main.cpp`, `page.h`: the HTTP server and the control page.
- `unit_tests.cpp`: BoxCore on a fake board and a fake device-sync server,
  with a simulated clock, so hours of routines take milliseconds.
- `m4a_test.cpp`, `m4a_check.sh`, `shims/`: the ESP32's `.m4a` reader, built
  for the laptop. Its output must match ffmpeg's ADTS byte for byte.
