// The Box terminal's command parser (box_command.h), checked on a PC:
//   make -C arduino/TEDS_MusicBox test
#include <cstdio>
#include <string>

#include "../box_command.h"

static int failures = 0, checks = 0;

static void expect(const char* line, BoxCmd kind, int value = 0) {
  ++checks;
  const BoxCommand c = parseBoxCommand(line);
  if (c.kind != kind || c.value != value) {
    ++failures;
    std::printf("FAIL \"%s\": got kind %d value %d (%s), want kind %d value %d\n", line, (int)c.kind, c.value,
                c.error, (int)kind, value);
  }
}

static void invalid(const char* line, const char* errorStart) {
  ++checks;
  const BoxCommand c = parseBoxCommand(line);
  if (c.kind != BoxCmd::Invalid || std::string(c.error).rfind(errorStart, 0) != 0) {
    ++failures;
    std::printf("FAIL \"%s\": got kind %d (%s), want Invalid starting \"%s\"\n", line, (int)c.kind, c.error, errorStart);
  }
}

int main() {
  // LEDs: the five mood pictures, and the others off.
  expect("led 1", BoxCmd::Leds, 0b001);
  expect("led 1 2", BoxCmd::Leds, 0b011);
  expect("led 2", BoxCmd::Leds, 0b010);
  expect("led 2 3", BoxCmd::Leds, 0b110);
  expect("led 3", BoxCmd::Leds, 0b100);
  expect("LED 1 2", BoxCmd::Leds, 0b011);
  expect("  led   2,3  ", BoxCmd::Leds, 0b110);
  expect("led 1+2", BoxCmd::Leds, 0b011);
  expect("led1 and led2", BoxCmd::Leds, 0b011);
  expect("leds 1 3", BoxCmd::Leds, 0b101);
  expect("led 1 2 3", BoxCmd::Leds, 0b111);
  expect("led off", BoxCmd::Leds, 0);
  expect("led auto", BoxCmd::LedsAuto);
  invalid("led", "Use: led");
  invalid("led 4", "Use: led");
  invalid("led 0", "Use: led");
  invalid("led 12", "Use: led");
  invalid("led 1 off", "Use: led");
  invalid("led auto 2", "Use: led");
  invalid("ledx", "Use: led");

  // Motor: clockwise / counterclockwise, optional seconds (1-300), stop.
  expect("motor cw", BoxCmd::MotorCw, 0);
  expect("motor ccw", BoxCmd::MotorCcw, 0);
  expect("motor cw 10", BoxCmd::MotorCw, 10);
  expect("motor ccw 5s", BoxCmd::MotorCcw, 5);
  expect("Motor Clockwise 300", BoxCmd::MotorCw, 300);
  expect("motor counterclockwise", BoxCmd::MotorCcw, 0);
  expect("motor anticlockwise 2", BoxCmd::MotorCcw, 2);
  expect("motor stop", BoxCmd::MotorStop);
  expect("stop motor", BoxCmd::MotorStop);
  invalid("motor", "Use: motor");
  invalid("motor up", "Use: motor");
  invalid("motor cw 0", "Use: motor");
  invalid("motor cw 301", "Use: motor");
  invalid("motor cw -3", "Use: motor");
  invalid("motor cw 10x", "Use: motor");
  invalid("motor cw 10 20", "Use: motor");
  invalid("motor stop 5", "Use: motor");

  // Sound.
  expect("play reminder", BoxCmd::PlayReminder);
  expect("play song 1", BoxCmd::PlaySong, 1);
  expect("play song 5", BoxCmd::PlaySong, 5);
  expect("play song2", BoxCmd::PlaySong, 2);
  expect("play 3", BoxCmd::PlaySong, 3);
  expect("play mp3", BoxCmd::PlayMp3);
  expect("stop", BoxCmd::StopMusic);
  expect("stop music", BoxCmd::StopMusic);
  invalid("play", "Use: play");
  invalid("play song", "Use: play");
  invalid("play song 6", "Use: play");
  invalid("play song 0", "Use: play");
  invalid("play song 12", "Use: play");
  invalid("play reminder now", "Use: play");
  invalid("stop everything", "Use: stop");

  // The rest.
  expect("status", BoxCmd::Status);
  expect("HELP", BoxCmd::Help);
  expect("nfc on", BoxCmd::NfcOn);
  invalid("nfc", "Use: nfc on");
  invalid("", "Type a command");
  invalid("   ", "Type a command");
  invalid("dance", "Unknown command");
  invalid("status now", "Unknown command");
  invalid("a b c d e f g h i", "Too many words");
  invalid(std::string(97, 'x').c_str(), "Too long");

  std::printf("%d/%d box command checks passed\n", checks - failures, checks);
  return failures ? 1 : 0;
}
