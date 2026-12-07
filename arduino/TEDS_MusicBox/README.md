# TEDS Music Box V15 firmware

One sketch for the original ESP32-WROOM-32 (classic, not S3/C3), Arduino-ESP32 core 3.x.
It builds one of two firmwares. They can't run together, because the heap only fits one.

| `MODE` / `TEDS_BLUETOOTH` | What the phone does | Partition scheme |
|---|---|---|
| `wifi` / `0` (default) | The app uploads an MP3 over the local Wi-Fi and the box plays it | No OTA (2MB APP/2MB SPIFFS) |
| `bluetooth` / `1` | Pairs with "TEDS Music Box" and streams live audio, with no app needed | Huge APP (3MB No OTA/1MB SPIFFS) |

Both builds keep the 5 mood songs, the LEDs, the 3 buttons, the volume knob, the RTC voice reminder every 5 minutes, and the NFC servo cycle.

## Once per laptop

```sh
make -C arduino/TEDS_MusicBox libs   # ESP32 core 3.3.12, ESP32Servo, MFRC522, RTClib, ESP8266Audio, ESP32-A2DP
```

For Wi-Fi, fill in `box_secrets.h` in this folder. Git ignores it, and `box_secrets.example.h` is the template:
- the name and password of a 2.4 GHz network that both the phone and the box will join, without client isolation
- `BOX_LAN_API_KEY`: a key of at least 12 characters (e.g. `openssl rand -hex 8`)

## Real-time test: Wi-Fi + app

1. Flash the box over USB and watch the serial log:
   ```sh
   make -C arduino/TEDS_MusicBox flash FORMAT_FS=1   # first time on this board (formats the MP3 storage)
   make -C arduino/TEDS_MusicBox flash               # every time after that
   make -C arduino/TEDS_MusicBox monitor
   ```
   Look for `BOOT V15 WIFI`, then `Audio FS: … bytes free`, then `Music Box URL: http://192.168.x.y`.
   If it says `Audio FS unavailable`, flash once more with `FORMAT_FS=1`.
2. Test the box on its own first. Open the printed URL in the phone's browser, enter the key, and use **Upload & play** with a short MP3. A 64 kbps mono file works well: `ffmpeg -i in.wav -ac 1 -ar 32000 -b:a 64k demo.mp3`.
3. Install the native app on the phone. The web app can't reach the box.
   - iPhone (USB): `tool/install_ios.sh`. This uses the live server, so tracks come from the cloud library. Allow **Local Network** when iOS asks.
   - Android (USB, debug build): `flutter run -d <device> --dart-define-from-file=config/supabase_live.json`. Leave out the define to use the phone's own library instead.
4. In the app, open Library, then an MP3 track, then **Play on Music Box (Wi-Fi)**. Enter the box IP and the key (the app keeps them until it is closed). The serial log shows `MP3 START | Wi-Fi file`, and later `MP3 END`. **Stop Music Box** stops it.

5. **Box terminal:** in the app, go to More → Device → **Box terminal**. Type a command, or tap one in the list under the log, then press Send. The box runs it straight away, replacing whatever that part of the box was doing, and its answer appears in the log. The serial log shows each one as `APP COMMAND | …`.

   | Type | The box |
   |---|---|
   | `led 1` · `led 1 2` · `led 2` · `led 2 3` · `led 3` | Lights exactly those LEDs (1 green, 2 yellow, 3 red) and turns the others off |
   | `led off` · `led auto` | All off · back to showing the mood knob (until then the knob doesn't change the LEDs) |
   | `motor cw` · `motor ccw` | Clockwise · counterclockwise for 3 s; add seconds, 1 to 300 (`motor cw 10`) |
   | `motor stop` · `nfc on` | Stop now · let NFC cards start the motor again (any motor command pauses them) |
   | `play reminder` · `play song 1` … `play song 5` · `play mp3` · `stop` | The voice reminder · a mood song · the uploaded MP3 · stop the music |
   | `status` · `help` | What the box is doing · the list |

   Upper or lower case both work, and `led 1+2` or `led1 and led2` are accepted too. If `motor cw` turns the wrong way, set `MOTOR_CW_DIRECTION` to `-1` in the sketch. To try it without the phone: `curl -H "X-Box-Key: YOUR_KEY" --data-urlencode "cmd=led 1 2" http://192.168.x.y/api/command`. `make -C arduino/TEDS_MusicBox test` checks the command parser on this laptop.

`make run BOX=real` doesn't apply here. That path is for the Bluetooth-setup firmware described in `docs/BOX_API.md`.

## Real-time test: Bluetooth

```sh
make -C arduino/TEDS_MusicBox flash MODE=bluetooth
```
In the phone's Bluetooth settings, pair with **TEDS Music Box** and play anything. Start with the phone volume low: both the phone volume and knob 2 change the output. A box button stops the stream and asks the phone to pause. To bring the stream back, press play on the phone.

## Serial commands (115200)

`M`/`F` servo forward 3 s · `B` reverse 3 s · `G` forward 60 s · `S` stop · `R` re-arm NFC · `V` play the voice now · `T` show the RTC time.
Test `M` and `B` with the servo unloaded before running a full NFC cycle.

## When something is off

- **The app gets HTTP 401:** the key in the app doesn't match `BOX_LAN_API_KEY`.
- **HTTP 409:** an MP3 is still playing. The app normally stops it and retries for you.
- **202 but no sound:** check the volume knob, the `decode_error` field at `/api/music/status`, and the serial log.
- **The phone can't reach the box:** both must be on the same network, guest Wi-Fi often isolates clients, and on iPhone Local Network must be allowed for the app.
- Arduino IDE instead of make: set `TEDS_BLUETOOTH` at the top of `TEDS_MusicBox.ino` and choose the partition scheme from the table above.
