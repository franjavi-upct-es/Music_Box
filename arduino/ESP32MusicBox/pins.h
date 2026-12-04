// =============================================================================
//  Music Box (ESP32) · every connection of the box, in one place
// =============================================================================
//  Board: ESP32-WROOM-32 DevKit (no PSRAM). Nothing else in the firmware refers
//  to pin numbers. -1 = not fitted.
//
//  THREE PINS DIFFER FROM THE WIRING LIST, because those pins can't work:
//    BT2    19 -> 34   GPIO19 is the RC522's MISO line: the button would
//                      corrupt every NFC read (and the reader would "press" it)
//    LED1G   9 -> 4    GPIO9 is wired to the module's internal flash chip:
//                      using it crashes the ESP32
//    LED2G   0 -> 14   GPIO0 is the BOOT pin: an LED pulling it low at power-on
//                      can put the board in download mode instead of starting
//  Rewire those three (or pick other free pins: 25, 35, 36, 39 for buttons;
//  25 for an LED) and change the numbers here if you choose differently.
//
//  Also good to know:
//    * GPIO34 is input-only with no internal pull-up/down: BT2 needs its
//      external resistor (the TEDS circuit has a 1k pull-down to GND).
//    * 2, 12 and 15 (LED2R, LED3R, LED3G) are boot strapping pins. An LED with
//      its resistor to GND is fine there, but nothing that pulls them HIGH at
//      power-on (GPIO12 high = flash at 1.8 V = no boot).
//    * Potentiometers must be on ADC1 (32-39): ADC2 stops working with Wi-Fi.
//      Ends to 3V3 and GND, wiper to the pin.
//    * The ESP32 is 3.3 V: buttons close to 3V3, never 5 V.
// =============================================================================
#pragma once

#include "src/esp32/esp32_hal.h"

const mb::BoardPins BOARD_PINS = {
    // Mood buttons BT1, BT2, BT3: sad, neutral, happy (see MOOD_NAMES below).
    // Each has a pull-down to GND and closes to 3V3: pressed = HIGH.
    /* moodButton */ {13, 34 /* wiring list: 19 */, 16},

    // Two-colour LED above each button: red or green, one at a time.
    /* ledRed */ {17, 12, 2},
    /* ledGreen */ {4 /* wiring list: 9 */, 14 /* wiring list: 0 */, 15},
    /* buttonsActiveHigh */ true,  // false: buttons to GND with INPUT_PULLUP (not on 34-39)

    // Speaker: internal DAC on GPIO26 -> amplifier RIN (amplifier GND to GND).
    /* dacOut */ 26,

    // Real Time Clock: DS3231 module on I2C (keep its coin cell fitted).
    /* i2cSda */ 21,
    /* i2cScl */ 22,

    // RC522 NFC reader on SPI, powered from 3V3.
    /* rfidSs */ 5,
    /* rfidSck */ 18,
    /* rfidMiso */ 19,
    /* rfidMosi */ 23,
    /* rfidRst */ 27,

    // POT1: volume (never above the max_volume set in the app).
    // POT2: how strong the feeling is after pressing a mood button.
    /* volumeKnob */ 32,
    /* feelingKnob */ 33,

    // The disk's motor: it spins while a disk (an NFC tag on its back) lies on
    // the reader and its music plays. GPIO25 gives a 20 kHz PWM signal: it
    // can't power a motor itself (12 mA max), so it goes to a driver: the gate
    // of a logic-level MOSFET (e.g. IRLZ44N, 100 ohm in series, 10k to GND)
    // or the input of a driver board (L298N / DRV8833 / TB6612). Motor powered
    // from its own supply (common GND with the ESP32) and a flyback diode
    // (1N4007) across a bare DC motor.
    /* motor */ 25,
    /* motorSpeed */ 70,  // % of full power while it spins (lower = slower disk)
};

// What each button means, sent with the mood event. BT1, BT2, BT3.
#define MOOD_NAMES {"sad", "neutral", "happy"}

// What each mood plays when its button is pressed while the music is stopped
// by another button: a category of the library on the box ("music", "radio",
// "memories", "wellbeing"; "" = everything). BT1, BT2, BT3.
#define MOOD_PLAYLISTS {"wellbeing", "radio", "music"}

// Factory identity: the server must know this serial + claim code
// (public.device_registry). These match supabase/seed.sql for local testing.
// Per-box values can be written over the serial console, without reflashing:
//   factory MB-XXXX CLAIMCODE
#define FACTORY_SERIAL "MB-4F21"
#define FACTORY_CLAIM_CODE "CLAIM-1234"
