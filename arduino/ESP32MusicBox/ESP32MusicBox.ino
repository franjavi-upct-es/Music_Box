// =============================================================================
//  Music Box firmware · ESP32 (WROOM-32, no PSRAM)
// =============================================================================
//  Successor of CodWifiSunet.ino (the hotspot prototype) and of the Nano
//  button/LED tests (Test2FinalBox, Test3FinalBox). This version talks to the
//  real app and server as docs/BOX_API.md describes:
//
//   * Setup over Bluetooth LE: hold BT1 + BT3 for 3 s -> pairing mode (red
//     chase) -> the app finds "Music Box <serial>" -> press any button to
//     confirm -> the app sends Wi-Fi + server credentials (green chase).
//   * device-sync with the server every 60 s: family messages, library audio,
//     routines, NFC cards and settings come down; delivered / played /
//     routine_ran / card_read / mood events go up. Works offline: everything
//     is stored on the box.
//   * Speaker (internal DAC -> analog amplifier): the family's voice messages
//     (.m4a AAC from the phone app, Opus from the web app), library audio
//     (MP3, AAC, WAV, FLAC, Opus) and short chimes.
//   * Real Time Clock (DS3231): routines/reminders run on time with no
//     Internet and after a power cut. NTP and the server keep it right.
//   * NFC reader (RC522): a card or a disk (with its tag on the back) set up
//     in the app plays its content. A disk makes the motor (GPIO25) turn it
//     while its music plays; lifting the disk pauses the music, putting it
//     back resumes it.
//   * Three MOOD buttons (BT1 sad, BT2 neutral, BT3 happy), a red/green LED by
//     each, and two knobs (POT1 volume, POT2 how strong the feeling is):
//       every press (any length) records that mood: the LED above it lights
//                          (sad red, neutral green then red, happy green) while
//                          you turn POT2. It is sent 2.5 s after the knob stops
//                          (or 8 s after the press, or at the next press)
//       press while something plays -> it stops; that button's LED blinks
//                          slowly. The same button resumes it; another button
//                          plays that mood's playlist (MOOD_PLAYLISTS, pins.h)
//       family messages play the moment they reach the box (the music steps
//                          aside and carries on after them). Box off: they wait
//                          on the server and play when it is turned on. In
//                          quiet hours they wait until the morning.
//       press while a message waits (all LEDs blink green) -> plays them
//       hold BT1 + BT3 3 s -> pairing mode (5 minutes)
//       hold all 10 s   -> factory reset
//
//  Pins: pins.h (three pins differ from the wiring list: read its header).
//  The box logic is in src/core (portable: the sandbox runs the same code on
//  a laptop against the real server, see sandbox/firmware/README.md).
//  The hardware drivers are in src/esp32.
//
//  Build (Arduino IDE or arduino-cli), ESP32 core 3.x:
//    Board: "ESP32 Dev Module" (esp32:esp32:esp32), PSRAM disabled
//    Partition scheme: "No OTA (2MB APP/2MB SPIFFS)" (LittleFS holds the audio)
//    Libraries: ArduinoJson 7, NimBLE-Arduino 2, ESP8266Audio 2, MFRC522
//    arduino-cli compile --fqbn esp32:esp32:esp32:PartitionScheme=no_ota arduino/ESP32MusicBox
//
//  Serial console (115200 baud): type "help".
// =============================================================================

#include <Preferences.h>

#include "pins.h"
#include "src/core/box_core.h"
#include "src/esp32/esp32_hal.h"

#define FW_VERSION "esp32-1.0.0"

mb::Esp32Hal hal(BOARD_PINS);
mb::BoxCore *box = nullptr;
String consoleLine;

void handleCommand(String line)
{
  line.trim();
  int space = line.indexOf(' ');
  String cmd = space < 0 ? line : line.substring(0, space);
  String arg = space < 0 ? String() : line.substring(space + 1);
  arg.trim();

  if (cmd == "state")
  {
    Serial.println(box->stateJson().c_str());
  }
  else if (cmd == "press" && arg.toInt() >= 1 && arg.toInt() <= 3)
  {
    box->onShort(arg.toInt() - 1);
  }
  else if (cmd == "stop")
  {
    box->onLong(0); // stop what plays; idle: play every message again
  }
  else if (cmd == "card" && arg.length())
  {
    box->onCard(arg.c_str()); // as if that card touched the reader
  }
  else if (cmd == "lift" && arg.length())
  {
    box->onCardLifted(arg.c_str()); // as if it was taken off
  }
  else if (cmd == "pair")
  {
    box->startPairing();
  }
  else if (cmd == "sync")
  {
    box->requestSync();
  }
  else if (cmd == "tz" && arg.length())
  {
    box->setTimezone(arg.c_str());
    Serial.printf("time zone: %s\n", arg.c_str());
  }
  else if (cmd == "time")
  {
    if (arg.length())
    {
      int64_t t = mb::BoxCore::parseIso(arg.c_str());
      if (t > 1700000000)
        hal.setUtc(t);
      else
        Serial.println("usage: time 2026-12-04T09:30:00Z");
    }
    time_t now = time(nullptr);
    struct tm lt;
    localtime_r(&now, &lt);
    Serial.printf("UTC %s · local %02d:%02d · RTC %s\n", mb::BoxCore::formatIso(now).c_str(), lt.tm_hour, lt.tm_min,
                  hal.rtcPresent() ? "present" : "missing");
  }
  else if (cmd == "factory")
  {
    int sp = arg.indexOf(' ');
    if (sp < 0)
    {
      Serial.println("usage: factory MB-XXXX CLAIMCODE   (then the box restarts)");
      return;
    }
    Preferences prefs;
    prefs.begin("factory", false);
    prefs.putString("serial", arg.substring(0, sp));
    prefs.putString("claim", arg.substring(sp + 1));
    prefs.end();
    Serial.println("factory identity saved, restarting");
    delay(200);
    ESP.restart();
  }
  else if (cmd == "reset")
  {
    box->factoryReset();
  }
  else if (cmd == "restart")
  {
    ESP.restart();
  }
  else
  {
    Serial.println(
        "commands: state | press 1-3 | stop | card 04:A3:5B:1C | lift 04:A3:5B:1C | pair | sync | time [ISO-UTC] | tz <POSIX TZ> | "
        "factory <serial> <claim code> | reset | restart");
  }
}

void setup()
{
  Serial.begin(115200);
  delay(200);

  Preferences prefs;
  prefs.begin("factory", true);
  String serial = prefs.getString("serial", FACTORY_SERIAL);
  String claim = prefs.getString("claim", FACTORY_CLAIM_CODE);
  prefs.end();

  hal.begin((String("Music Box ") + serial).c_str());

  mb::CoreConfig cfg;
  cfg.firmware = FW_VERSION;
  const char *moods[3] = MOOD_NAMES;
  const char *playlists[3] = MOOD_PLAYLISTS;
  for (int i = 0; i < 3; i++)
  {
    cfg.moodNames[i] = moods[i];
    cfg.moodPlaylists[i] = playlists[i];
  }
  box = new mb::BoxCore(hal, cfg, serial.c_str(), claim.c_str());
  box->begin();
  Serial.printf("Music Box %s ready (RTC %s, NFC %s). Type \"help\".\n", serial.c_str(),
                hal.rtcPresent() ? "ok" : "missing", hal.nfcPresent() ? "ok" : "missing");
}

void loop()
{
  hal.loop();
  box->update();

  while (Serial.available())
  {
    char c = (char)Serial.read();
    if (c == '\n' || c == '\r')
    {
      if (consoleLine.length())
        handleCommand(consoleLine);
      consoleLine = "";
    }
    else if (consoleLine.length() < 200)
    {
      consoleLine += c;
    }
  }
  delay(2); // the audio and network run on their own tasks
}
