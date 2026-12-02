// Hello! Daca ai cumva windows 11
// ai nevoie de driverul si db ESP32 Wrover Module
// CP210x Universal Windows Driver
// Acesta este linkul la 04/16/2026
// https://www.silabs.com/software-and-tools/usb-to-uart-bridge-vcp-drivers?tab=downloads
//
// =============================================================================
//  Music Box firmware (ESP32 Wrover) — "TEDS FINAL" circuit
// =============================================================================
//  The box has no screen. The older person uses three buttons and a dial; the
//  family uses the Music Box app (or the web page served here) to send
//  messages, set routines and change settings. Behaviour follows
//  docs/BOX_API.md: family message > routine, quiet hours, volume never above
//  max_volume, hold Stop 3 s for pairing, press Play to confirm.
//
//  Wiring: the Tinkercad schematic uses an Arduino UNO. Same parts, ESP32 pins:
//
//   Part (schematic)            UNO pin  ESP32 pin  Role on the box
//   --------------------------  -------  ---------  ---------------------------
//   S1 + R2 1k pull-down        D2       GPIO32     PLAY / pause / confirm pairing
//   S2 + R3 1k pull-down        D4       GPIO33     STOP (hold 3 s = pairing)
//   S3 + R4 1k pull-down        D7       GPIO35     DIAL BUTTON: choose / hold = back to start
//   RPOT1 250k (wiper)          A0       GPIO34     DIAL: 4 positions (Music, Messages, ...)
//   D1 red LED                  D3       GPIO26     STATUS (solid = ready, fast blink = pairing)
//   D2 red LED                  D5       GPIO27     PLAYING (solid = playing, blink = paused)
//   D3 red LED                  D6       GPIO14     FAMILY MESSAGE WAITING (blinks)
//   R1 1k (common LED cathode)  -        GND        shared LED resistor
//   Speaker / piezo             D9       GPIO25     melodies, hints, chimes
//   SERVO1 SIG                  D10      GPIO13     dancing figurine (sways while playing)
//
//  IMPORTANT, ESP32 is 3.3 V: buttons and the pot go to 3V3, NOT 5V like on
//  the UNO. Only the servo's PWR goes to 5V (VIN / USB 5V). All GNDs together.
//
//  Needs Arduino-ESP32 core 3.x (uses ledcAttachChannel / ledcWrite(pin, ...)).
// =============================================================================

#include <WiFi.h>
#include <WebServer.h>
#include <Preferences.h>
#include <time.h>
#include <sys/time.h>

#define FW_VERSION "1.0.0"

// -------------------- pini --------------------
const int BTN_PLAY_PIN   = 32;  // S1
const int BTN_STOP_PIN   = 33;  // S2
const int BTN_CHOOSE_PIN = 35;  // S3 (input-only pin, uses the external R4 pull-down)
const int DIAL_PIN       = 34;  // RPOT1 wiper, ADC1
const int LED_STATUS_PIN = 26;  // D1
const int LED_PLAY_PIN   = 27;  // D2
const int LED_MSG_PIN    = 14;  // D3
const int SPEAKER_PIN    = 25;  // speaker
const int SERVO_PIN      = 13;  // SERVO1 SIG

// LEDC: speaker and servo need different frequencies, so they use channels on
// different timers (ESP32 channel n uses timer (n/2)%4).
const uint8_t SPEAKER_CH  = 0;
const uint8_t SERVO_CH    = 2;
const uint8_t SPEAKER_RES = 10;  // duty 0..1023
const uint8_t SERVO_RES   = 14;  // duty 0..16383 over 20 ms

const char* AP_PASS = "12345678";

WebServer server(80);
Preferences prefs;

// =============================================================================
//  Categories, dial and settings (same names as the app / server)
// =============================================================================
enum Category : uint8_t { CAT_MUSIC, CAT_MESSAGES, CAT_RADIO, CAT_MEMORIES, CAT_WELLBEING, CAT_COUNT };
const char* const CAT_NAMES[CAT_COUNT] = {"music", "messages", "radio", "memories", "wellbeing"};

enum PlaybackOrder : uint8_t { ORDER_IN_ORDER, ORDER_SHUFFLE, ORDER_REPEAT };
const char* const ORDER_NAMES[] = {"in_order", "shuffle", "repeat"};

const int DIAL_POSITIONS = 4;

struct Settings {
  uint8_t  volume        = 60;    // the person's volume (capped by maxVolume)
  uint8_t  maxVolume     = 70;    // max_volume, 30..100
  bool     spokenHints   = true;  // jingle for the category as the dial turns
  bool     quietHours    = true;
  uint16_t quietFrom     = 22 * 60;
  uint16_t quietTo       = 8 * 60;
  uint8_t  order         = ORDER_IN_ORDER;
  bool     messagesFirst = true;  // routines wait for a family message to finish
  uint8_t  dial[DIAL_POSITIONS] = {CAT_MUSIC, CAT_MESSAGES, CAT_RADIO, CAT_WELLBEING};
  int16_t  tzOffsetMin   = 0;     // box local time = UTC + offset (set from the phone)
};
Settings S;

// =============================================================================
//  Melodies (a piezo can't play the family's MP3s, so the prototype carries
//  public-domain tunes for each category)
// =============================================================================
enum : uint16_t {
  N_REST = 0,
  N_B3 = 247,
  N_C4 = 262, N_D4 = 294, N_E4 = 330, N_F4 = 349, N_FS4 = 370, N_G4 = 392, N_GS4 = 415, N_A4 = 440, N_B4 = 494,
  N_C5 = 523, N_D5 = 587, N_DS5 = 622, N_E5 = 659, N_F5 = 698, N_FS5 = 740, N_G5 = 784, N_GS5 = 831, N_A5 = 880,
  N_B5 = 988, N_C6 = 1047, N_D6 = 1175, N_DS6 = 1245, N_E6 = 1319
};

// ticks: 1 = sixteenth, 2 = eighth, 4 = quarter, 6 = dotted quarter, 8 = half, 12 = dotted half
struct Note { uint16_t freq; uint8_t ticks; };
struct Tune { const Note* notes; uint16_t len; uint16_t tickMs; };
#define TUNE(arr, tick) Tune{arr, (uint16_t)(sizeof(arr) / sizeof(arr[0])), tick}

const Note ODE_TO_JOY[] = {
  {N_E5,4},{N_E5,4},{N_F5,4},{N_G5,4},{N_G5,4},{N_F5,4},{N_E5,4},{N_D5,4},
  {N_C5,4},{N_C5,4},{N_D5,4},{N_E5,4},{N_E5,6},{N_D5,2},{N_D5,8},
  {N_E5,4},{N_E5,4},{N_F5,4},{N_G5,4},{N_G5,4},{N_F5,4},{N_E5,4},{N_D5,4},
  {N_C5,4},{N_C5,4},{N_D5,4},{N_E5,4},{N_D5,6},{N_C5,2},{N_C5,8}};

const Note TWINKLE[] = {
  {N_C5,4},{N_C5,4},{N_G5,4},{N_G5,4},{N_A5,4},{N_A5,4},{N_G5,8},
  {N_F5,4},{N_F5,4},{N_E5,4},{N_E5,4},{N_D5,4},{N_D5,4},{N_C5,8},
  {N_G5,4},{N_G5,4},{N_F5,4},{N_F5,4},{N_E5,4},{N_E5,4},{N_D5,8},
  {N_G5,4},{N_G5,4},{N_F5,4},{N_F5,4},{N_E5,4},{N_E5,4},{N_D5,8},
  {N_C5,4},{N_C5,4},{N_G5,4},{N_G5,4},{N_A5,4},{N_A5,4},{N_G5,8},
  {N_F5,4},{N_F5,4},{N_E5,4},{N_E5,4},{N_D5,4},{N_D5,4},{N_C5,8}};

const Note FUR_ELISE[] = {
  {N_E6,1},{N_DS6,1},{N_E6,1},{N_DS6,1},{N_E6,1},{N_B5,1},{N_D6,1},{N_C6,1},{N_A5,2},{N_REST,1},
  {N_C5,1},{N_E5,1},{N_A5,1},{N_B5,2},{N_REST,1},{N_E5,1},{N_GS5,1},{N_B5,1},{N_C6,2},{N_REST,1},{N_E5,1},
  {N_E6,1},{N_DS6,1},{N_E6,1},{N_DS6,1},{N_E6,1},{N_B5,1},{N_D6,1},{N_C6,1},{N_A5,2},{N_REST,1},
  {N_C5,1},{N_E5,1},{N_A5,1},{N_B5,2},{N_REST,1},{N_E5,1},{N_C6,1},{N_B5,1},{N_A5,4}};

const Note GREENSLEEVES[] = {
  {N_A4,4},{N_C5,8},{N_D5,4},{N_E5,6},{N_F5,2},{N_E5,4},{N_D5,8},{N_B4,4},
  {N_G4,6},{N_A4,2},{N_B4,4},{N_C5,8},{N_A4,4},{N_A4,6},{N_GS4,2},{N_A4,4},
  {N_B4,8},{N_GS4,4},{N_E4,8},{N_A4,4},{N_C5,8},{N_D5,4},{N_E5,6},{N_F5,2},{N_E5,4},
  {N_D5,8},{N_B4,4},{N_G4,6},{N_A4,2},{N_B4,4},{N_C5,6},{N_B4,2},{N_A4,4},
  {N_GS4,6},{N_FS4,2},{N_GS4,4},{N_A4,12}};

const Note WESTMINSTER[] = {
  {N_GS5,4},{N_FS5,4},{N_E5,4},{N_B4,8},{N_REST,4},
  {N_E5,4},{N_GS5,4},{N_FS5,4},{N_B4,8},{N_REST,4},
  {N_E5,4},{N_FS5,4},{N_GS5,4},{N_E5,8},{N_REST,4},
  {N_GS5,4},{N_E5,4},{N_FS5,4},{N_B4,8},{N_REST,4},
  {N_B4,4},{N_FS5,4},{N_GS5,4},{N_E5,8}};

const Note HAPPY_BIRTHDAY[] = {
  {N_G4,3},{N_G4,1},{N_A4,4},{N_G4,4},{N_C5,4},{N_B4,8},
  {N_G4,3},{N_G4,1},{N_A4,4},{N_G4,4},{N_D5,4},{N_C5,8},
  {N_G4,3},{N_G4,1},{N_G5,4},{N_E5,4},{N_C5,4},{N_B4,4},{N_A4,8},
  {N_F5,3},{N_F5,1},{N_E5,4},{N_C5,4},{N_D5,4},{N_C5,8}};

const Note AULD_LANG_SYNE[] = {
  {N_C5,4},{N_F5,6},{N_F5,2},{N_F5,4},{N_A5,4},{N_G5,6},{N_F5,2},{N_G5,4},{N_A5,4},
  {N_F5,6},{N_F5,2},{N_A5,4},{N_C6,4},{N_D6,12},
  {N_D6,4},{N_C6,6},{N_A5,2},{N_A5,4},{N_F5,4},{N_G5,6},{N_F5,2},{N_G5,4},{N_A5,4},
  {N_F5,6},{N_D5,2},{N_D5,4},{N_C5,4},{N_F5,12}};

const Note LULLABY[] = {
  {N_E5,2},{N_E5,2},{N_G5,8},{N_E5,2},{N_E5,2},{N_G5,8},
  {N_E5,2},{N_G5,2},{N_C6,4},{N_B5,6},{N_A5,2},{N_A5,4},{N_G5,4},
  {N_D5,2},{N_E5,2},{N_F5,4},{N_D5,4},{N_D5,2},{N_E5,2},{N_F5,8},
  {N_D5,2},{N_F5,2},{N_B5,2},{N_A5,2},{N_G5,4},{N_B5,4},{N_C6,8}};

const Note AMAZING_GRACE[] = {
  {N_D5,4},{N_G5,8},{N_B5,2},{N_G5,2},{N_B5,8},{N_A5,4},{N_G5,8},{N_E5,4},{N_D5,8},
  {N_D5,4},{N_G5,8},{N_B5,2},{N_G5,2},{N_B5,8},{N_A5,4},{N_D6,12},{N_REST,4},
  {N_B5,4},{N_D6,8},{N_B5,2},{N_G5,2},{N_D6,8},{N_B5,4},{N_G5,8},{N_D5,4},
  {N_E5,6},{N_G5,2},{N_E5,4},{N_D5,8},{N_D5,4},{N_G5,8},{N_B5,2},{N_G5,2},{N_B5,8},{N_A5,4},{N_G5,12}};

// Placeholder for a family voice message (the piezo can't play the recording).
const Note MESSAGE_CHIME[] = {
  {N_C5,2},{N_E5,2},{N_G5,2},{N_C6,6},{N_REST,4},{N_G5,2},{N_C6,8},{N_REST,6},
  {N_C5,2},{N_E5,2},{N_G5,2},{N_C6,6}};

// Short sounds
const Note J_BOOT[]      = {{N_G4,1},{N_C5,1},{N_E5,1},{N_G5,2}};
const Note J_NEUTRAL[]   = {{N_A4,3}};  // category with no content: neutral sound, no error
const Note J_NEW_MSG[]   = {{N_G5,2},{N_C6,4}};
const Note J_PAIRING[]   = {{N_C5,1},{N_G5,1},{N_C5,1},{N_G5,1}};
const Note J_CONFIRM[]   = {{N_C5,1},{N_E5,1},{N_G5,1},{N_C6,3}};
// "Spoken hints": each category has its own little motif
const Note H_MUSIC[]     = {{N_C5,1},{N_E5,1},{N_G5,2}};
const Note H_MESSAGES[]  = {{N_G5,2},{N_C6,3}};
const Note H_RADIO[]     = {{N_A5,1},{N_REST,1},{N_A5,1},{N_REST,1},{N_A5,1}};
const Note H_MEMORIES[]  = {{N_E5,1},{N_C5,1},{N_E5,2}};
const Note H_WELLBEING[] = {{N_G5,2},{N_E5,2},{N_C5,4}};
const Tune HINTS[CAT_COUNT] = {TUNE(H_MUSIC, 80), TUNE(H_MESSAGES, 80), TUNE(H_RADIO, 70),
                               TUNE(H_MEMORIES, 80), TUNE(H_WELLBEING, 90)};

struct Track { const char* title; uint8_t cat; Tune tune; };
const Track TRACKS[] = {
  {"Ode to Joy",         CAT_MUSIC,     TUNE(ODE_TO_JOY, 110)},
  {"Twinkle, Twinkle",   CAT_MUSIC,     TUNE(TWINKLE, 100)},
  {"Für Elise",          CAT_MUSIC,     TUNE(FUR_ELISE, 120)},
  {"Greensleeves",       CAT_RADIO,     TUNE(GREENSLEEVES, 95)},
  {"Westminster Chimes", CAT_RADIO,     TUNE(WESTMINSTER, 140)},
  {"Happy Birthday",     CAT_MEMORIES,  TUNE(HAPPY_BIRTHDAY, 110)},
  {"Auld Lang Syne",     CAT_MEMORIES,  TUNE(AULD_LANG_SYNE, 100)},
  {"Brahms' Lullaby",    CAT_WELLBEING, TUNE(LULLABY, 120)},
  {"Amazing Grace",      CAT_WELLBEING, TUNE(AMAZING_GRACE, 110)},
};
const int TRACK_COUNT = sizeof(TRACKS) / sizeof(TRACKS[0]);

// =============================================================================
//  Family messages, routines, activity log
// =============================================================================
const int MAX_MESSAGES = 8;
struct Message {
  bool     used;
  uint16_t id;
  uint32_t seq;          // arrival order
  bool     played;       // "Delivered" until played, then "Played"
  uint32_t playedAtMs;   // millis() when first played
  char     title[40];
  char     sender[24];
};
Message messages[MAX_MESSAGES];
uint32_t messageSeq = 0;
uint16_t nextMessageId = 1;

// Voice messages expire 24 h after they're first played, to free the box's
// memory (docs/BOX_API.md §4). Memories are library content and stay.
// Lower it (e.g. to 60000UL) to try the rule out.
const uint32_t MESSAGE_LIFETIME_MS = 24UL * 60UL * 60UL * 1000UL;

const int MAX_ROUTINES = 6;
struct Routine {         // stored in NVS as a blob: plain data only
  bool     used;
  bool     active;
  bool     playLate;     // missed_policy: false = skip, true = play_late (within 30 min)
  uint16_t id;
  uint16_t minuteOfDay;
  uint8_t  weekdays;     // bit 0 = Monday ... bit 6 = Sunday (app: 1..7)
  uint8_t  cat;
  uint8_t  durationMin;
  char     name[24];
};
Routine routines[MAX_ROUTINES];
int32_t routineLastRunDay[MAX_ROUTINES];  // RAM only

const int MAX_EVENTS = 12;
struct Event { char type[20]; char detail[48]; uint32_t ms; };
Event events[MAX_EVENTS];
int eventHead = 0, eventCount = 0;

// The Arduino IDE adds function prototypes just before the first function in
// the file, so every type used in a function signature must be defined above.
enum SeqKind : uint8_t { SEQ_NONE, SEQ_JINGLE, SEQ_TRACK, SEQ_MESSAGE };
enum PlayState : uint8_t { STOPPED, PLAYING, PAUSED };
enum BtnEvent : uint8_t { BTN_NONE, BTN_SHORT, BTN_LONG };
struct Button {
  uint8_t  pin;
  uint32_t longMs;  // 0 = no long press
  bool     raw = false, down = false, longFired = false;
  uint32_t changedAt = 0, pressedAt = 0;
};

int categoryFromName(const String& s) {
  for (int i = 0; i < CAT_COUNT; i++) if (s == CAT_NAMES[i]) return i;
  return -1;
}

void logEvent(const char* type, const char* detail) {
  Event& e = events[eventHead];
  strlcpy(e.type, type, sizeof(e.type));
  strlcpy(e.detail, detail, sizeof(e.detail));
  e.ms = millis();
  eventHead = (eventHead + 1) % MAX_EVENTS;
  if (eventCount < MAX_EVENTS) eventCount++;
  Serial.printf("[event] %s %s\n", type, detail);
}

// =============================================================================
//  Device identity, pairing, Wi-Fi
// =============================================================================
char serialNo[12];      // "MB-4F21"
char apSSID[32];        // "Music Box MB-4F21" (same name the app looks for)
char claimCode[12];

uint32_t pairingUntil = 0;
bool pairingConfirmed = false;
const uint32_t PAIRING_MS = 5UL * 60UL * 1000UL;

// Station (home Wi-Fi) status, same codes as BOX_API.md §2.4
const uint8_t PROV_NONE = 0, PROV_RECEIVING = 1, PROV_JOINING = 2, PROV_READY = 5,
              PROV_BAD_PASSWORD = 0xE1;
uint8_t provStatus = PROV_NONE;
uint32_t provStartedAt = 0;
String staSSID, staPass;

bool inPairing() { return pairingUntil != 0 && (int32_t)(pairingUntil - millis()) > 0; }

// =============================================================================
//  Time (set from the phone's clock, or NTP once on home Wi-Fi)
// =============================================================================
bool timeKnown() { return time(nullptr) > 1700000000; }

time_t localNow() { return time(nullptr) + (time_t)S.tzOffsetMin * 60; }

int localMinuteOfDay() {
  time_t t = localNow();
  struct tm tmv;
  gmtime_r(&t, &tmv);
  return tmv.tm_hour * 60 + tmv.tm_min;
}

int localWeekdayMon1() {  // 1 = Monday ... 7 = Sunday, like the app
  time_t t = localNow();
  struct tm tmv;
  gmtime_r(&t, &tmv);
  return tmv.tm_wday == 0 ? 7 : tmv.tm_wday;
}

int32_t localDayNumber() { return (int32_t)(localNow() / 86400); }

bool inQuietHours() {
  if (!S.quietHours || !timeKnown() || S.quietFrom == S.quietTo) return false;
  int m = localMinuteOfDay();
  return S.quietFrom < S.quietTo ? (m >= S.quietFrom && m < S.quietTo)
                                 : (m >= S.quietFrom || m < S.quietTo);
}

// =============================================================================
//  Speaker + sequencer (non-blocking)
// =============================================================================
uint32_t volumeDuty() {
  uint32_t v = min(S.volume, S.maxVolume);          // never above max_volume
  return v * v * ((1u << SPEAKER_RES) / 2) / 10000;  // up to 50 % duty, gentle curve
}

void toneOn(uint16_t freq) {
  ledcChangeFrequency(SPEAKER_PIN, freq, SPEAKER_RES);
  ledcWrite(SPEAKER_PIN, volumeDuty());
}

void toneOff() { ledcWrite(SPEAKER_PIN, 0); }

struct Sequencer {
  Tune     tune{};
  SeqKind  kind = SEQ_NONE;
  uint16_t idx = 0;
  bool     inGap = false;     // short silence between notes (music-box articulation)
  uint32_t phaseEndsAt = 0;
  uint32_t gapMs = 0;
  uint32_t pausedRemaining = 0;
} seq;

PlayState playState = STOPPED;
uint8_t  curCat = CAT_MUSIC;
int      curTrack = -1;
int      tracksPlayedThisSession = 0;
char     nowTitle[96] = "";

int msgPlaylist[MAX_MESSAGES];
int msgPlaylistLen = 0, msgPlaylistPos = 0;

int8_t   routineActive = -1;   // index of the routine that is playing
uint32_t routineEndsAt = 0;
int8_t   routinePending = -1;  // waiting for a family message to finish

void dancerStep(uint16_t freq);
void dancerRest();
void onSequenceFinished();

void seqStartNote() {
  const Note& n = seq.tune.notes[seq.idx];
  uint32_t dur = (uint32_t)n.ticks * seq.tune.tickMs;
  seq.inGap = false;
  if (n.freq) {
    uint32_t sounding = dur * 85 / 100;
    toneOn(n.freq);
    seq.phaseEndsAt = millis() + sounding;
    seq.gapMs = dur - sounding;
    if (seq.kind != SEQ_JINGLE) dancerStep(n.freq);
  } else {
    toneOff();
    seq.phaseEndsAt = millis() + dur;
    seq.gapMs = 0;
  }
}

void seqStart(const Tune& t, SeqKind kind) {
  seq.tune = t;
  seq.kind = kind;
  seq.idx = 0;
  seqStartNote();
}

void seqUpdate() {
  if (seq.kind == SEQ_NONE) return;
  if (seq.kind != SEQ_JINGLE && playState == PAUSED) return;
  uint32_t now = millis();
  if ((int32_t)(now - seq.phaseEndsAt) < 0) return;
  if (!seq.inGap && seq.gapMs > 0) {
    toneOff();
    seq.inGap = true;
    seq.phaseEndsAt = now + seq.gapMs;
    return;
  }
  if (++seq.idx >= seq.tune.len) {
    toneOff();
    onSequenceFinished();
    return;
  }
  seqStartNote();
}

// Short sounds only play when nothing else is playing, and never in quiet hours.
void playJingle(const Tune& t) {
  if (playState != STOPPED || inQuietHours()) return;
  seqStart(t, SEQ_JINGLE);
}

// =============================================================================
//  Servo: a little dancer, like the figurine in a classic music box
// =============================================================================
int servoAngle = 90;
bool danceLeft = false;
uint32_t lastDanceMs = 0;
uint32_t servoRestSince = 0;
bool servoPulsing = false;

void servoWrite(int angle) {
  servoAngle = constrain(angle, 0, 180);
  uint32_t us = map(servoAngle, 0, 180, 500, 2400);
  ledcWrite(SERVO_PIN, us * (1u << SERVO_RES) / 20000);
  servoPulsing = true;
}

void dancerStep(uint16_t freq) {
  if (millis() - lastDanceMs < 180) return;  // let the servo keep up
  lastDanceMs = millis();
  danceLeft = !danceLeft;
  int swing = map(constrain(freq, 400, 1400), 400, 1400, 20, 45);  // higher notes, bigger steps
  servoWrite(90 + (danceLeft ? -swing : swing));
  servoRestSince = 0;
}

void dancerRest() {
  servoWrite(90);
  servoRestSince = millis();
}

void servoUpdate() {
  // Stop pulsing shortly after resting so cheap servos don't hum.
  if (servoPulsing && servoRestSince && millis() - servoRestSince > 800) {
    ledcWrite(SERVO_PIN, 0);
    servoPulsing = false;
  }
}

// =============================================================================
//  Playback
// =============================================================================
int tracksIn(uint8_t cat, int* out) {
  int n = 0;
  for (int i = 0; i < TRACK_COUNT; i++) if (TRACKS[i].cat == cat) out[n++] = i;
  return n;
}

int indexIn(const int* list, int n, int value) {
  for (int i = 0; i < n; i++) if (list[i] == value) return i;
  return -1;
}

int unplayedMessageCount() {
  int n = 0;
  for (auto& m : messages) if (m.used && !m.played) n++;
  return n;
}

void stopPlayback() {
  seq.kind = SEQ_NONE;
  toneOff();
  playState = STOPPED;
  curTrack = -1;
  msgPlaylistLen = 0;
  routineActive = -1;
  nowTitle[0] = 0;
  dancerRest();
}

void playTrack(int idx) {
  curTrack = idx;
  curCat = TRACKS[idx].cat;
  strlcpy(nowTitle, TRACKS[idx].title, sizeof(nowTitle));
  playState = PLAYING;
  seqStart(TRACKS[idx].tune, SEQ_TRACK);
  tracksPlayedThisSession++;
}

void playMessageAt(int pos) {
  msgPlaylistPos = pos;
  Message& m = messages[msgPlaylist[pos]];
  snprintf(nowTitle, sizeof(nowTitle), "%s — from %s", m.title, m.sender[0] ? m.sender : "family");
  curCat = CAT_MESSAGES;
  curTrack = -1;
  playState = PLAYING;
  seqStart(TUNE(MESSAGE_CHIME, 70), SEQ_MESSAGE);
}

// unplayedOnly: Play button with messages waiting (oldest first).
// Otherwise the "Family messages" dial position: all messages, newest first.
bool startMessages(bool unplayedOnly) {
  msgPlaylistLen = 0;
  for (int i = 0; i < MAX_MESSAGES; i++)
    if (messages[i].used && (!unplayedOnly || !messages[i].played)) msgPlaylist[msgPlaylistLen++] = i;
  for (int i = 1; i < msgPlaylistLen; i++) {  // insertion sort by arrival
    int v = msgPlaylist[i], j = i - 1;
    while (j >= 0 && (unplayedOnly ? messages[msgPlaylist[j]].seq > messages[v].seq
                                   : messages[msgPlaylist[j]].seq < messages[v].seq)) {
      msgPlaylist[j + 1] = msgPlaylist[j];
      j--;
    }
    msgPlaylist[j + 1] = v;
  }
  if (msgPlaylistLen == 0) return false;
  playMessageAt(0);
  return true;
}

void startCategory(uint8_t cat, bool fromStart) {
  stopPlayback();
  tracksPlayedThisSession = 0;
  curCat = cat;
  if (cat == CAT_MESSAGES) {
    if (!startMessages(false)) seqStart(TUNE(J_NEUTRAL, 60), SEQ_JINGLE);
    return;
  }
  int list[TRACK_COUNT];
  int n = tracksIn(cat, list);
  if (n == 0) { seqStart(TUNE(J_NEUTRAL, 60), SEQ_JINGLE); return; }
  playTrack(S.order == ORDER_SHUFFLE && !fromStart ? list[random(n)] : list[0]);
}

void startRoutine(int i) {
  Routine& r = routines[i];
  routinePending = -1;
  startCategory(r.cat, true);
  routineActive = i;
  routineEndsAt = millis() + (uint32_t)r.durationMin * 60000UL;
  char d[48];
  snprintf(d, sizeof(d), "%s (id %u)", r.name, r.id);
  logEvent("routine_ran", d);
}

void skipTrack(int dir) {
  if (playState == STOPPED) return;
  if (seq.kind == SEQ_MESSAGE) {
    int next = msgPlaylistPos + dir;
    if (next >= 0 && next < msgPlaylistLen) playMessageAt(next);
    return;
  }
  int list[TRACK_COUNT];
  int n = tracksIn(curCat, list);
  if (n == 0) return;
  int pos = indexIn(list, n, curTrack);
  playTrack(list[(pos + dir + n) % n]);
}

void onTrackFinished() {
  bool keepGoing = routineActive >= 0 || S.order == ORDER_REPEAT;
  int list[TRACK_COUNT];
  int n = tracksIn(curCat, list);
  if (S.order == ORDER_SHUFFLE) {
    if (!keepGoing && tracksPlayedThisSession >= n) { stopPlayback(); return; }
    int pick = list[random(n)];
    if (n > 1) while (pick == curTrack) pick = list[random(n)];
    playTrack(pick);
    return;
  }
  int pos = indexIn(list, n, curTrack);
  if (pos + 1 < n) playTrack(list[pos + 1]);
  else if (keepGoing) playTrack(list[0]);
  else stopPlayback();
}

void onMessageFinished() {
  Message& m = messages[msgPlaylist[msgPlaylistPos]];
  if (!m.played) {
    m.played = true;
    m.playedAtMs = millis();
    char d[48];
    snprintf(d, sizeof(d), "%s (id %u)", m.title, m.id);
    logEvent("message_played", d);
  }
  if (msgPlaylistPos + 1 < msgPlaylistLen) { playMessageAt(msgPlaylistPos + 1); return; }
  stopPlayback();
  if (routinePending >= 0) startRoutine(routinePending);  // messages_first: the routine waited
}

void onSequenceFinished() {
  SeqKind k = seq.kind;
  seq.kind = SEQ_NONE;
  if (k == SEQ_TRACK) onTrackFinished();
  else if (k == SEQ_MESSAGE) onMessageFinished();
}

void pausePlayback() {
  if (playState != PLAYING) return;
  playState = PAUSED;
  int32_t remaining = (int32_t)(seq.phaseEndsAt - millis());
  seq.pausedRemaining = remaining > 0 ? remaining : 0;
  toneOff();
}

void resumePlayback() {
  if (playState != PAUSED) return;
  playState = PLAYING;
  seq.phaseEndsAt = millis() + seq.pausedRemaining;
  const Note& n = seq.tune.notes[seq.idx];
  if (!seq.inGap && n.freq) toneOn(n.freq);
}

// =============================================================================
//  Dial (RPOT1): 4 positions with hysteresis so it doesn't flicker on an edge
// =============================================================================
int dialPos = 0;
float dialFiltered = -1;
uint32_t lastDialReadMs = 0;

int readDialPosition() {
  int raw = analogRead(DIAL_PIN);
  dialFiltered = dialFiltered < 0 ? raw : dialFiltered + (raw - dialFiltered) * 0.2f;
  const float band = 4096.0f / DIAL_POSITIONS;
  const float hyst = 90.0f;
  int candidate = constrain((int)(dialFiltered / band), 0, DIAL_POSITIONS - 1);
  if (candidate == dialPos) return dialPos;
  float lo = dialPos * band - hyst, hi = (dialPos + 1) * band + hyst;
  return (dialFiltered < lo || dialFiltered > hi) ? candidate : dialPos;
}

void dialUpdate() {
  if (millis() - lastDialReadMs < 20) return;
  lastDialReadMs = millis();
  int p = readDialPosition();
  if (p == dialPos) return;
  dialPos = p;
  Serial.printf("[dial] position %d -> %s\n", dialPos, CAT_NAMES[S.dial[dialPos]]);
  if (S.spokenHints) playJingle(HINTS[S.dial[dialPos]]);  // "says" the category
}

// =============================================================================
//  Buttons (external 1k pull-downs, pressed = HIGH)
// =============================================================================
Button btnPlay{BTN_PLAY_PIN, 0};
Button btnStop{BTN_STOP_PIN, 3000};      // hold 3 s = pairing mode
Button btnChoose{BTN_CHOOSE_PIN, 1000};  // hold = back to start

BtnEvent pollButton(Button& b) {
  uint32_t now = millis();
  bool r = digitalRead(b.pin) == HIGH;
  if (r != b.raw) { b.raw = r; b.changedAt = now; }
  if (now - b.changedAt >= 30 && r != b.down) {
    b.down = r;
    if (r) { b.pressedAt = now; b.longFired = false; }
    else if (!b.longFired) return BTN_SHORT;
  }
  if (b.down && b.longMs && !b.longFired && now - b.pressedAt >= b.longMs) {
    b.longFired = true;
    return BTN_LONG;
  }
  return BTN_NONE;
}

void startPairing() {
  stopPlayback();
  pairingUntil = millis() + PAIRING_MS;
  pairingConfirmed = false;
  seqStart(TUNE(J_PAIRING, 90), SEQ_JINGLE);
  logEvent("pairing_started", "5 minutes, press Play to confirm");
}

// onBox: the real button. Pairing can only be confirmed on the box itself.
void pressPlay(bool onBox) {
  if (onBox && inPairing() && !pairingConfirmed) {  // BOX_API §2.2 "confirm"
    pairingConfirmed = true;
    seqStart(TUNE(J_CONFIRM, 80), SEQ_JINGLE);
    logEvent("pairing_confirmed", serialNo);
    return;
  }
  if (playState == PLAYING) { pausePlayback(); return; }
  if (playState == PAUSED) { resumePlayback(); return; }
  if (unplayedMessageCount() > 0) {  // family messages go first
    stopPlayback();
    startMessages(true);
    return;
  }
  startCategory(S.dial[dialPos], false);
}

void buttonsUpdate() {
  if (pollButton(btnPlay) == BTN_SHORT) pressPlay(true);
  switch (pollButton(btnStop)) {
    case BTN_SHORT: stopPlayback(); routinePending = -1; break;
    case BTN_LONG:  startPairing(); break;
    default: break;
  }
  switch (pollButton(btnChoose)) {
    case BTN_SHORT: startCategory(S.dial[dialPos], false); break;  // choose
    case BTN_LONG:  startCategory(S.dial[dialPos], true); break;   // back to start (never deletes)
    default: break;
  }
}

// =============================================================================
//  LEDs
// =============================================================================
bool ledStatus = false, ledPlay = false, ledMsg = false;

void ledsUpdate() {
  uint32_t t = millis();
  if (inPairing())                     ledStatus = (t / 125) % 2;  // fast blink
  else if (provStatus == PROV_JOINING) ledStatus = (t / 500) % 2;
  else                                 ledStatus = true;           // ready
  ledPlay = playState == PLAYING || (playState == PAUSED && (t / 600) % 2);
  ledMsg = unplayedMessageCount() > 0 && (t / 1000) % 2;
  digitalWrite(LED_STATUS_PIN, ledStatus);
  digitalWrite(LED_PLAY_PIN, ledPlay);
  digitalWrite(LED_MSG_PIN, ledMsg);
}

// =============================================================================
//  Routines + Wi-Fi housekeeping
// =============================================================================
uint32_t lastRoutineCheck = 0;

void routinesUpdate() {
  uint32_t now = millis();
  if (routineActive >= 0 && (int32_t)(now - routineEndsAt) >= 0) stopPlayback();
  if (now - lastRoutineCheck < 1000 || !timeKnown()) return;
  lastRoutineCheck = now;
  int m = localMinuteOfDay();
  int wd = localWeekdayMon1();
  int32_t today = localDayNumber();
  for (int i = 0; i < MAX_ROUTINES; i++) {
    Routine& r = routines[i];
    if (!r.used || !r.active || routineLastRunDay[i] == today) continue;
    if (!(r.weekdays & (1 << (wd - 1)))) continue;
    int late = (m - r.minuteOfDay + 1440) % 1440;
    if (late >= (r.playLate ? 30 : 1)) continue;
    routineLastRunDay[i] = today;
    if (inQuietHours()) { logEvent("routine_skipped", r.name); continue; }
    if (seq.kind == SEQ_MESSAGE && S.messagesFirst) { routinePending = i; continue; }
    startRoutine(i);
  }
}

// Deletes voice messages played more than MESSAGE_LIFETIME_MS ago. Waits while
// messages are playing or paused: the playlist points at their slots.
void messagesUpdate() {
  if (seq.kind == SEQ_MESSAGE) return;
  uint32_t now = millis();
  for (auto& m : messages) {
    if (!m.used || !m.played || now - m.playedAtMs < MESSAGE_LIFETIME_MS) continue;  // wrap-safe
    m.used = false;
    char d[48];
    snprintf(d, sizeof(d), "%s (id %u)", m.title, m.id);
    logEvent("message_expired", d);
  }
}

void startStation() {
  WiFi.mode(WIFI_AP_STA);
  WiFi.begin(staSSID.c_str(), staPass.c_str());
  provStatus = PROV_JOINING;
  provStartedAt = millis();
}

void wifiUpdate() {
  if (staSSID.isEmpty()) return;
  bool connected = WiFi.status() == WL_CONNECTED;
  if (provStatus == PROV_JOINING) {
    if (connected) {
      provStatus = PROV_READY;
      configTime(0, 0, "pool.ntp.org", "time.google.com");  // UTC; offset applied by us
      logEvent("wifi_joined", staSSID.c_str());
    } else if (WiFi.status() == WL_CONNECT_FAILED || millis() - provStartedAt > 20000) {
      provStatus = PROV_BAD_PASSWORD;
      provStartedAt = millis();
      WiFi.disconnect(false);
      logEvent("wifi_failed", staSSID.c_str());
    }
  } else if (provStatus == PROV_READY && !connected) {
    provStatus = PROV_JOINING;  // lost: keep playing local content, auto-reconnect
    provStartedAt = millis();
  } else if (provStatus == PROV_BAD_PASSWORD && millis() - provStartedAt > 60000) {
    startStation();             // retry every 60 s
  }
}

// =============================================================================
//  Persistence (NVS)
// =============================================================================
void saveSettings() { prefs.putBytes("settings", &S, sizeof(S)); }
void saveRoutines() { prefs.putBytes("routines", routines, sizeof(routines)); }

void loadPersisted() {
  if (prefs.getBytesLength("settings") == sizeof(S)) prefs.getBytes("settings", &S, sizeof(S));
  if (prefs.getBytesLength("routines") == sizeof(routines)) prefs.getBytes("routines", routines, sizeof(routines));
  staSSID = prefs.getString("ssid", "");
  staPass = prefs.getString("pass", "");
  String code = prefs.getString("claim", "");
  if (code.isEmpty()) {
    const char* alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    for (int i = 0; i < 8; i++) code += alphabet[esp_random() % 32];
    prefs.putString("claim", code);
  }
  strlcpy(claimCode, code.c_str(), sizeof(claimCode));
  for (int i = 0; i < MAX_ROUTINES; i++) routineLastRunDay[i] = -1;
}

// =============================================================================
//  JSON helpers
// =============================================================================
String jsonStr(const char* s) {
  String o;
  o.reserve(strlen(s) + 2);
  o += '"';
  for (const char* p = s; *p; ++p) {
    char c = *p;
    switch (c) {
      case '"':  o += "\\\""; break;
      case '\\': o += "\\\\"; break;
      case '\n': o += "\\n"; break;
      case '\r': o += "\\r"; break;
      case '\t': o += "\\t"; break;
      default:
        if ((uint8_t)c < 0x20) { char b[8]; snprintf(b, sizeof(b), "\\u%04x", c); o += b; }
        else o += c;
    }
  }
  o += '"';
  return o;
}

const char* jb(bool v) { return v ? "true" : "false"; }

void sendJson(int code, const String& body) { server.send(code, "application/json; charset=utf-8", body); }
void sendOk() { sendJson(200, "{\"ok\":true}"); }
void sendError(int code, const char* err) { sendJson(code, String("{\"error\":") + jsonStr(err) + "}"); }
bool argBool(const char* k) { String v = server.arg(k); return v == "1" || v == "true" || v == "on"; }

String statusJson() {
  uint32_t now = millis();
  bool tk = timeKnown();
  String j;
  j.reserve(6144);
  j += "{\"serial\":"; j += jsonStr(serialNo);
  j += ",\"name\":\"Music Box\",\"fw\":\"" FW_VERSION "\"";
  j += ",\"time_known\":"; j += jb(tk);
  j += ",\"local_minute\":"; j += tk ? localMinuteOfDay() : -1;
  j += ",\"quiet_now\":"; j += jb(inQuietHours());

  const char* state = playState == PLAYING ? "playing" : playState == PAUSED ? "paused" : "stopped";
  const char* kind = seq.kind == SEQ_MESSAGE ? "message" : curTrack >= 0 ? "track" : "none";
  j += ",\"player\":{\"state\":\""; j += state;
  j += "\",\"kind\":\""; j += kind;
  j += "\",\"title\":"; j += jsonStr(nowTitle);
  j += ",\"category\":\""; j += CAT_NAMES[curCat];
  j += "\",\"routine\":";
  if (routineActive >= 0) j += jsonStr(routines[routineActive].name); else j += "null";
  j += "}";

  j += ",\"dial\":{\"position\":"; j += dialPos; j += ",\"positions\":[";
  for (int i = 0; i < DIAL_POSITIONS; i++) { if (i) j += ','; j += '"'; j += CAT_NAMES[S.dial[i]]; j += '"'; }
  j += "]}";

  j += ",\"settings\":{\"volume\":"; j += S.volume;
  j += ",\"max_volume\":"; j += S.maxVolume;
  j += ",\"spoken_hints\":"; j += jb(S.spokenHints);
  j += ",\"quiet_hours\":"; j += jb(S.quietHours);
  j += ",\"quiet_from\":"; j += S.quietFrom;
  j += ",\"quiet_to\":"; j += S.quietTo;
  j += ",\"playback_order\":\""; j += ORDER_NAMES[S.order];
  j += "\",\"messages_first\":"; j += jb(S.messagesFirst);
  j += "}";

  // messages, newest first
  int order[MAX_MESSAGES], n = 0;
  for (int i = 0; i < MAX_MESSAGES; i++) if (messages[i].used) order[n++] = i;
  for (int a = 1; a < n; a++) {
    int v = order[a], b = a - 1;
    while (b >= 0 && messages[order[b]].seq < messages[v].seq) { order[b + 1] = order[b]; b--; }
    order[b + 1] = v;
  }
  j += ",\"messages\":[";
  for (int i = 0; i < n; i++) {
    Message& m = messages[order[i]];
    if (i) j += ',';
    j += "{\"id\":"; j += m.id;
    j += ",\"title\":"; j += jsonStr(m.title);
    j += ",\"sender_name\":"; j += jsonStr(m.sender);
    j += ",\"status\":\""; j += m.played ? "played" : "delivered";
    j += "\"}";
  }
  j += "]";

  j += ",\"routines\":[";
  bool first = true;
  for (int i = 0; i < MAX_ROUTINES; i++) {
    Routine& r = routines[i];
    if (!r.used) continue;
    if (!first) j += ',';
    first = false;
    j += "{\"id\":"; j += r.id;
    j += ",\"name\":"; j += jsonStr(r.name);
    j += ",\"minute_of_day\":"; j += r.minuteOfDay;
    j += ",\"weekdays\":[";
    bool fd = true;
    for (int d = 0; d < 7; d++) if (r.weekdays & (1 << d)) { if (!fd) j += ','; fd = false; j += d + 1; }
    j += "],\"category\":\""; j += CAT_NAMES[r.cat];
    j += "\",\"duration_min\":"; j += r.durationMin;
    j += ",\"active\":"; j += jb(r.active);
    j += ",\"missed_policy\":\""; j += r.playLate ? "play_late" : "skip";
    j += "\",\"playing\":"; j += jb(routineActive == i);
    j += "}";
  }
  j += "]";

  j += ",\"wifi\":{\"ap_ssid\":"; j += jsonStr(apSSID);
  j += ",\"ap_ip\":\""; j += WiFi.softAPIP().toString();
  j += "\",\"clients\":"; j += WiFi.softAPgetStationNum();
  j += ",\"station_ssid\":"; j += jsonStr(staSSID.c_str());
  j += ",\"station_status\":"; j += provStatus;
  j += ",\"station_ip\":\""; j += provStatus == PROV_READY ? WiFi.localIP().toString() : String("");
  j += "\"}";

  j += ",\"pairing\":{\"active\":"; j += jb(inPairing());
  j += ",\"confirmed\":"; j += jb(pairingConfirmed);
  j += ",\"seconds_left\":"; j += inPairing() ? (int)((pairingUntil - now) / 1000) : 0;
  j += "}";

  j += ",\"leds\":{\"status\":"; j += jb(ledStatus);
  j += ",\"play\":"; j += jb(ledPlay);
  j += ",\"message\":"; j += jb(ledMsg);
  j += "},\"servo\":"; j += servoAngle;

  j += ",\"events\":[";
  for (int i = 0; i < eventCount; i++) {
    Event& e = events[(eventHead - 1 - i + MAX_EVENTS) % MAX_EVENTS];
    if (i) j += ',';
    j += "{\"type\":"; j += jsonStr(e.type);
    j += ",\"detail\":"; j += jsonStr(e.detail);
    j += ",\"age_s\":"; j += (int)((now - e.ms) / 1000);
    j += "}";
  }
  j += "]}";
  return j;
}

// =============================================================================
//  HTML (family control page, served at http://192.168.4.1)
// =============================================================================
const char INDEX_HTML[] PROGMEM = R"rawliteral(
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Music Box</title>
<style>
:root{--bg:#f6f1ea;--card:#fff;--ink:#2b2420;--muted:#7a6f66;--accent:#b4532a;--soft:#efe6dc;--ok:#3f7d4e}
*{box-sizing:border-box}
body{margin:0;font-family:system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;background:var(--bg);color:var(--ink)}
main{max-width:440px;margin:auto;padding:16px 16px 40px}
h1{font-family:Georgia,serif;font-size:24px;margin:6px 0 2px}
h2{font-size:12px;text-transform:uppercase;letter-spacing:.07em;color:var(--muted);margin:22px 4px 8px}
.card{background:var(--card);border-radius:16px;padding:14px;box-shadow:0 1px 2px #0001}
.row{display:flex;align-items:center;gap:8px}.between{justify-content:space-between}.wrap{flex-wrap:wrap}
button{min-height:44px;border:0;border-radius:12px;padding:0 14px;font:600 15px system-ui,sans-serif;background:var(--soft);color:var(--ink);cursor:pointer}
button.primary{background:var(--accent);color:#fff}button.big{flex:1;min-height:56px;font-size:17px}button.full{width:100%;margin-top:10px}
button.small{min-height:36px;font-size:13px;padding:0 10px}
input,select{min-height:44px;font:15px system-ui,sans-serif;border:1px solid #d9cfc4;border-radius:10px;padding:0 10px;background:#fff;width:100%;color:var(--ink)}
input[type=range]{padding:0;border:0;min-height:32px}input[type=checkbox]{width:22px;min-height:22px;accent-color:var(--accent);flex:none}
label{display:block;font-size:13px;color:var(--muted);margin:12px 0 4px}
.chip{font:600 12px system-ui,sans-serif;padding:4px 10px;border-radius:99px;background:var(--soft);color:var(--muted)}
.chip.on{background:#e3efe5;color:var(--ok)}.chip.warn{background:#f7e3d6;color:var(--accent)}
.muted{color:var(--muted);font-size:13px}.title{font-size:19px;font-weight:700;margin:2px 0;overflow-wrap:anywhere}
.dial{display:grid;grid-template-columns:1fr 1fr;gap:8px}
.pos{border:2px solid transparent;border-radius:12px;background:var(--soft);padding:8px}
.pos.sel{border-color:var(--accent);background:#fbefe7}.pos b{display:block;font-size:12px;color:var(--muted);margin-bottom:4px}
.pos button{width:100%;margin-top:6px}
.list>div{padding:10px 0;border-bottom:1px solid #eee5db}.list>div:last-child{border:0}.list:empty::before{content:attr(data-empty);color:var(--muted);font-size:13px}
.leds span{display:inline-block;width:14px;height:14px;border-radius:50%;background:#e2d9cf;margin-left:6px}
.leds span.on{background:#e53935;box-shadow:0 0 8px #e53935}
.toggle{display:flex;justify-content:space-between;align-items:center;gap:12px;min-height:44px;margin-top:8px}
.days{display:flex;flex-wrap:wrap;gap:6px}.days label{display:flex;gap:4px;align-items:center;margin:0;color:var(--ink);font-size:14px}
summary{cursor:pointer;font-weight:600;min-height:44px;display:flex;align-items:center}
</style>
</head>
<body>
<main>
  <div class="row between">
    <div><h1 id="name">Music Box</h1><div class="muted" id="serial"></div></div>
    <div class="leds" title="LEDs on the box: status, playing, message"><span id="ledS"></span><span id="ledP"></span><span id="ledM"></span></div>
  </div>
  <div class="row wrap" id="chips" style="margin-top:10px"></div>

  <h2>Now playing</h2>
  <div class="card">
    <div class="muted" id="npCat">Stopped</div>
    <div class="title" id="npTitle">Nothing playing</div>
    <div class="row" style="margin-top:12px">
      <button onclick="cmd('prev')" aria-label="Previous">&#9198;</button>
      <button class="big primary" id="playBtn" onclick="cmd('toggle')">Play</button>
      <button onclick="cmd('stop')">Stop</button>
      <button onclick="cmd('next')" aria-label="Next">&#9197;</button>
    </div>
    <label>Volume <b id="volVal"></b> <span id="volCap"></span></label>
    <input type="range" min="0" max="100" id="vol" oninput="$('volVal').textContent=this.value+'%'" onchange="set({volume:this.value})">
  </div>

  <h2>Dial</h2>
  <div class="card">
    <div class="dial" id="dial"></div>
    <p class="muted">The knob on the box picks a position. The dial button (or Play) starts it; holding the dial button goes back to the start.</p>
  </div>

  <h2>Family messages</h2>
  <div class="card">
    <div class="list" id="msgs" data-empty="No messages on the box yet."></div>
    <label>Send a test message</label>
    <div class="row">
      <input id="mTitle" placeholder="Title, e.g. Hi Mum" maxlength="39">
      <input id="mSender" placeholder="From" maxlength="23" style="max-width:120px">
    </div>
    <button class="full" onclick="sendMsg()">Deliver to the box</button>
  </div>

  <h2>Daily routines</h2>
  <div class="card">
    <div class="list" id="routines" data-empty="No routines yet."></div>
    <details>
      <summary>Add a routine</summary>
      <label>Name</label><input id="rName" placeholder="Morning music" maxlength="23">
      <div class="row">
        <div style="flex:1"><label>Time</label><input id="rTime" type="time" value="09:00"></div>
        <div style="flex:1"><label>Minutes</label><input id="rDur" type="number" min="1" max="180" value="30"></div>
      </div>
      <label>Plays</label><select id="rCat"></select>
      <label>Days</label><div class="days" id="rDays"></div>
      <div class="toggle"><span>If missed, play within 30 min</span><input type="checkbox" id="rLate"></div>
      <button class="full primary" onclick="addRoutine()">Save routine</button>
    </details>
  </div>

  <h2>Box settings</h2>
  <div class="card">
    <label>Maximum volume <b id="maxVal"></b></label>
    <input type="range" min="30" max="100" id="maxVol" oninput="$('maxVal').textContent=this.value+'%'" onchange="set({max_volume:this.value})">
    <div class="muted">The volume on the box can't go beyond this.</div>
    <div class="toggle"><span>Spoken hints<br><span class="muted">A little tune for each category as the dial turns</span></span><input type="checkbox" id="hints" onchange="set({spoken_hints:+this.checked})"></div>
    <div class="toggle"><span>Quiet hours<br><span class="muted">No routines or sounds. Messages wait until morning.</span></span><input type="checkbox" id="quiet" onchange="set({quiet_hours:+this.checked})"></div>
    <div class="row">
      <div style="flex:1"><label>From</label><input type="time" id="qFrom" onchange="set({quiet_from:mins(this.value)})"></div>
      <div style="flex:1"><label>To</label><input type="time" id="qTo" onchange="set({quiet_to:mins(this.value)})"></div>
    </div>
    <label>Playback order</label>
    <select id="order" onchange="set({playback_order:this.value})">
      <option value="in_order">In order</option><option value="shuffle">Shuffle</option><option value="repeat">Repeat</option>
    </select>
    <div class="toggle"><span>Family messages go first<br><span class="muted">Routines wait for a message to finish</span></span><input type="checkbox" id="msgFirst" onchange="set({messages_first:+this.checked})"></div>
  </div>

  <h2>Connection</h2>
  <div class="card">
    <div class="muted" id="wifiInfo"></div>
    <label>Home Wi-Fi (optional, for the clock and future sync)</label>
    <input id="ssid" placeholder="Network name" autocomplete="off">
    <input id="pass" type="password" placeholder="Password" style="margin-top:8px">
    <button class="full" onclick="provision()">Join this Wi-Fi</button>
    <div class="row between" style="margin-top:12px">
      <span class="muted" id="pairInfo"></span>
      <button class="small" onclick="api('pairing',{do:'start'})">Start pairing</button>
    </div>
  </div>

  <h2>Activity</h2>
  <div class="card list" id="events" data-empty="Nothing yet."></div>
</main>
<script>
const CATS={music:'Music',messages:'Family messages',radio:'Radio & Recordings',memories:'Memories',wellbeing:'Well-being'};
const DAYS=['Mon','Tue','Wed','Thu','Fri','Sat','Sun'];
const PROV={0:'Not set up',1:'Receiving Wi-Fi details…',2:'Joining the Wi-Fi…',5:'Connected',225:'Wrong password or network not found (retrying every minute)'};
const $=id=>document.getElementById(id);
let formsFilled=false,busy=false;const sig={};
const q=o=>Object.entries(o).map(([k,v])=>k+'='+encodeURIComponent(v)).join('&');
function api(path,o){return fetch('/api/'+path+(o?'?'+q(o):'')).then(r=>r.json()).then(j=>{if(j.error)alert(j.error);refresh();return j}).catch(console.error)}
const cmd=(d,x)=>api('cmd',Object.assign({do:d},x||{}));
const set=o=>{formsFilled=false;return api('settings',o)};
const hhmm=m=>String(m/60|0).padStart(2,'0')+':'+String(m%60).padStart(2,'0');
const mins=v=>{const [h,m]=v.split(':');return h*60+ +m};
const ago=s=>s<60?'just now':s<3600?(s/60|0)+' min ago':(s/3600|0)+' h ago';
function el(tag,cls,text){const e=document.createElement(tag);if(cls)e.className=cls;if(text!=null)e.textContent=text;return e}
function catSelect(value){const s=el('select');for(const k in CATS){const o=el('option',null,CATS[k]);o.value=k;s.append(o)}s.value=value;return s}
function changed(key,data){const v=JSON.stringify(data);if(sig[key]===v)return false;sig[key]=v;return true}

function render(s){
  $('name').textContent=s.name;$('serial').textContent=s.serial+' · firmware '+s.fw;
  $('ledS').className=s.leds.status?'on':'';$('ledP').className=s.leds.play?'on':'';$('ledM').className=s.leds.message?'on':'';
  const chips=$('chips');chips.replaceChildren();const chip=(t,c)=>chips.append(el('span','chip '+(c||''),t));
  chip(s.wifi.station_status==5?'Online · '+s.wifi.station_ssid:'Box Wi-Fi only',s.wifi.station_status==5?'on':'');
  if(s.pairing.active)chip(s.pairing.confirmed?'Pairing confirmed':'Pairing: press Play on the box','warn');
  if(s.quiet_now)chip('Quiet hours now','warn');
  chip(s.time_known?'Box time '+hhmm(s.local_minute):'Clock not set',s.time_known?'':'warn');
  const p=s.player,dialCat=s.dial.positions[s.dial.position];
  $('npCat').textContent=p.state=='stopped'?'Stopped · dial on '+CATS[dialCat]:(p.state=='paused'?'Paused':'Playing')+' · '+CATS[p.category]+(p.routine?' · routine "'+p.routine+'"':'');
  $('npTitle').textContent=p.state=='stopped'?'Nothing playing':p.title;
  $('playBtn').textContent=p.state=='playing'?'Pause':'Play';
  const st=s.settings,vol=$('vol');
  vol.max=st.max_volume;$('volCap').textContent='(max '+st.max_volume+'%)';
  if(document.activeElement!==vol){vol.value=Math.min(st.volume,st.max_volume);$('volVal').textContent=vol.value+'%'}
  if(!formsFilled){
    $('maxVol').value=st.max_volume;$('maxVal').textContent=st.max_volume+'%';
    $('hints').checked=st.spoken_hints;$('quiet').checked=st.quiet_hours;$('msgFirst').checked=st.messages_first;
    $('qFrom').value=hhmm(st.quiet_from);$('qTo').value=hhmm(st.quiet_to);$('order').value=st.playback_order;
    formsFilled=true;
  }
  if(changed('dial',s.dial.positions)){
    const d=$('dial');d.replaceChildren();
    s.dial.positions.forEach((c,i)=>{const box=el('div','pos');box.append(el('b',null,'Position '+(i+1)));
      const sel=catSelect(c);sel.onchange=()=>api('dial',{position:i,category:sel.value});
      const b=el('button','small','Play');b.onclick=()=>cmd('start',{position:i});box.append(sel,b);d.append(box)});
  }
  [...$('dial').children].forEach((c,i)=>c.classList.toggle('sel',i==s.dial.position));
  if(changed('msgs',s.messages)){
    const l=$('msgs');l.replaceChildren();
    for(const m of s.messages){const r=el('div','row between');const t=el('div');t.append(el('div',null,m.title),el('div','muted','From '+(m.sender_name||'family')));
      r.append(t,el('span','chip '+(m.status=='played'?'on':'warn'),m.status=='played'?'Played':'Delivered'));l.append(r)}
  }
  if(changed('routines',s.routines)){
    const l=$('routines');l.replaceChildren();
    for(const r of s.routines){const row=el('div','row between');const t=el('div');
      t.append(el('div',null,hhmm(r.minute_of_day)+' · '+r.name+(r.playing?' ♪':'')),el('div','muted',CATS[r.category]+' · '+r.duration_min+' min · '+(r.weekdays.length==7?'Every day':r.weekdays.map(d=>DAYS[d-1]).join(' '))));
      const a=el('div','row');const tg=el('button','small',r.active?'Pause':'Resume');tg.onclick=()=>api('routine/toggle',{id:r.id});
      const del=el('button','small','Delete');del.onclick=()=>{if(confirm('Delete "'+r.name+'"?'))api('routine/delete',{id:r.id})};
      a.append(tg,del);row.append(t,a);if(!r.active)row.style.opacity=.55;l.append(row)}
  }
  $('wifiInfo').textContent='Box Wi-Fi "'+s.wifi.ap_ssid+'" at '+s.wifi.ap_ip+' · '+s.wifi.clients+' phone(s) connected. Home Wi-Fi: '+(s.wifi.station_ssid?s.wifi.station_ssid+' · '+(PROV[s.wifi.station_status]||s.wifi.station_status)+(s.wifi.station_ip?' · '+s.wifi.station_ip:''):'not set up')+'.';
  $('pairInfo').textContent=s.pairing.active?(s.pairing.confirmed?'Confirmed on the box':'Waiting for Play on the box')+' · '+Math.ceil(s.pairing.seconds_left/60)+' min left':'Or hold Stop on the box for 3 seconds.';
  if(changed('events',s.events.map(e=>e.type+e.detail+(e.age_s/60|0)))){
    const l=$('events');l.replaceChildren();
    for(const e of s.events){const r=el('div','row between');r.append(el('div',null,e.type.replace(/_/g,' ')+(e.detail?' · '+e.detail:'')),el('span','muted',ago(e.age_s)));l.append(r)}
  }
}
function refresh(){if(busy)return;busy=true;fetch('/api/status').then(r=>r.json()).then(render).catch(console.error).finally(()=>busy=false)}
function sendMsg(){const t=$('mTitle').value.trim();if(!t){alert('Give the message a title');return}
  api('message',{title:t,sender:$('mSender').value.trim()}).then(()=>{$('mTitle').value=''})}
function addRoutine(){const days=[...document.querySelectorAll('#rDays input:checked')].map(c=>c.value);
  if(!days.length){alert('Pick at least one day');return}
  api('routine',{name:$('rName').value.trim()||'Routine',minute:mins($('rTime').value||'09:00'),duration:$('rDur').value||30,category:$('rCat').value,days:days.join(','),late:$('rLate').checked?1:0})}
function provision(){const s=$('ssid').value.trim();if(!s){alert('Type the network name');return}
  api('provision',{ssid:s,password:$('pass').value}).then(()=>{$('pass').value=''})}

const rc=$('rCat');for(const k in CATS){const o=el('option',null,CATS[k]);o.value=k;rc.append(o)}
DAYS.forEach((d,i)=>{const l=el('label');const c=el('input');c.type='checkbox';c.value=i+1;c.checked=true;l.append(c,d);$('rDays').append(l)});
api('time',{epoch:Math.floor(Date.now()/1000),offset:-new Date().getTimezoneOffset()});
setInterval(refresh,700);
</script>
</body>
</html>
)rawliteral";

// =============================================================================
//  HTTP API (/api/...). GET with query parameters, like the old sketch.
// =============================================================================
void handleRoot() { server.send_P(200, "text/html; charset=utf-8", INDEX_HTML); }

void handleStatus() { sendJson(200, statusJson()); }

void handleCmd() {
  String c = server.arg("do");
  if (c == "play")        { if (playState == PAUSED) resumePlayback(); else if (playState == STOPPED) pressPlay(false); }
  else if (c == "pause")  pausePlayback();
  else if (c == "toggle") pressPlay(false);
  else if (c == "stop")   { stopPlayback(); routinePending = -1; }
  else if (c == "next")   skipTrack(+1);
  else if (c == "prev")   skipTrack(-1);
  else if (c == "start") {
    int p = server.hasArg("position") ? server.arg("position").toInt() : dialPos;
    if (p < 0 || p >= DIAL_POSITIONS) { sendError(400, "position must be 0-3"); return; }
    startCategory(S.dial[p], false);
  } else { sendError(400, "unknown command"); return; }
  sendOk();
}

void handleSettings() {
  if (server.hasArg("max_volume"))     S.maxVolume = constrain(server.arg("max_volume").toInt(), 30, 100);
  if (server.hasArg("volume"))         S.volume = constrain(server.arg("volume").toInt(), 0, 100);
  if (S.volume > S.maxVolume)          S.volume = S.maxVolume;
  if (server.hasArg("spoken_hints"))   S.spokenHints = argBool("spoken_hints");
  if (server.hasArg("quiet_hours"))    S.quietHours = argBool("quiet_hours");
  if (server.hasArg("quiet_from"))     S.quietFrom = constrain(server.arg("quiet_from").toInt(), 0, 1439);
  if (server.hasArg("quiet_to"))       S.quietTo = constrain(server.arg("quiet_to").toInt(), 0, 1439);
  if (server.hasArg("messages_first")) S.messagesFirst = argBool("messages_first");
  if (server.hasArg("playback_order")) {
    String o = server.arg("playback_order");
    S.order = o == "shuffle" ? ORDER_SHUFFLE : o == "repeat" ? ORDER_REPEAT : ORDER_IN_ORDER;
  }
  saveSettings();
  sendOk();
}

void handleDial() {
  int p = server.arg("position").toInt();
  int c = categoryFromName(server.arg("category"));
  if (!server.hasArg("position") || p < 0 || p >= DIAL_POSITIONS || c < 0) {
    sendError(400, "need position 0-3 and a category");
    return;
  }
  S.dial[p] = c;
  saveSettings();
  sendOk();
}

void handleMessage() {
  String title = server.arg("title");
  title.trim();
  if (title.isEmpty()) { sendError(400, "title is required"); return; }
  // Free slot, else the oldest played one, else the oldest.
  int slot = -1;
  for (int i = 0; i < MAX_MESSAGES && slot < 0; i++) if (!messages[i].used) slot = i;
  for (int pass = 0; pass < 2 && slot < 0; pass++) {
    uint32_t best = UINT32_MAX;
    for (int i = 0; i < MAX_MESSAGES; i++)
      if ((pass == 1 || messages[i].played) && messages[i].seq < best) { best = messages[i].seq; slot = i; }
  }
  if (seq.kind == SEQ_MESSAGE) stopPlayback();  // the playlist points at slots
  Message& m = messages[slot];
  m.used = true;
  m.played = false;
  m.playedAtMs = 0;
  m.id = nextMessageId++;
  m.seq = ++messageSeq;
  strlcpy(m.title, title.c_str(), sizeof(m.title));
  strlcpy(m.sender, server.arg("sender").c_str(), sizeof(m.sender));
  char d[48];
  snprintf(d, sizeof(d), "%s (id %u)", m.title, m.id);
  logEvent("message_delivered", d);
  playJingle(TUNE(J_NEW_MSG, 80));  // gentle "ding-dong"; the LED keeps blinking until played
  sendJson(200, String("{\"ok\":true,\"id\":") + m.id + "}");
}

int findRoutine(int id) {
  for (int i = 0; i < MAX_ROUTINES; i++) if (routines[i].used && routines[i].id == id) return i;
  return -1;
}

void handleRoutineAdd() {
  int cat = categoryFromName(server.arg("category"));
  int minute = server.arg("minute").toInt();
  if (cat < 0 || !server.hasArg("minute") || minute < 0 || minute > 1439) {
    sendError(400, "need minute (0-1439) and a category");
    return;
  }
  int slot = -1;
  for (int i = 0; i < MAX_ROUTINES && slot < 0; i++) if (!routines[i].used) slot = i;
  if (slot < 0) { sendError(409, "the box holds 6 routines; delete one first"); return; }
  uint8_t days = 0;
  String list = server.arg("days");
  int start = 0;
  while (start <= (int)list.length()) {
    int comma = list.indexOf(',', start);
    if (comma < 0) comma = list.length();
    int d = list.substring(start, comma).toInt();
    if (d >= 1 && d <= 7) days |= 1 << (d - 1);
    start = comma + 1;
  }
  if (!days) days = 0x7F;
  int id = 1;
  while (findRoutine(id) >= 0) id++;
  Routine& r = routines[slot];
  r = Routine{};
  r.used = true;
  r.active = true;
  r.playLate = argBool("late");
  r.id = id;
  r.minuteOfDay = minute;
  r.weekdays = days;
  r.cat = cat;
  r.durationMin = constrain(server.hasArg("duration") ? server.arg("duration").toInt() : 30, 1, 180);
  String name = server.hasArg("name") ? server.arg("name") : String("Routine");
  strlcpy(r.name, name.c_str(), sizeof(r.name));
  routineLastRunDay[slot] = -1;
  saveRoutines();
  sendJson(200, String("{\"ok\":true,\"id\":") + id + "}");
}

void handleRoutineDelete() {
  int i = findRoutine(server.arg("id").toInt());
  if (i < 0) { sendError(404, "no such routine"); return; }
  if (routineActive == i) stopPlayback();
  if (routinePending == i) routinePending = -1;
  routines[i].used = false;
  saveRoutines();
  sendOk();
}

void handleRoutineToggle() {
  int i = findRoutine(server.arg("id").toInt());
  if (i < 0) { sendError(404, "no such routine"); return; }
  routines[i].active = !routines[i].active;
  saveRoutines();
  sendOk();
}

void handleTime() {
  long long epoch = atoll(server.arg("epoch").c_str());
  if (epoch < 1700000000LL) { sendError(400, "epoch looks wrong"); return; }
  if (server.hasArg("offset")) {
    S.tzOffsetMin = constrain(server.arg("offset").toInt(), -12 * 60, 14 * 60);
    saveSettings();
  }
  if (provStatus != PROV_READY || !timeKnown()) {  // NTP wins when online
    struct timeval tv = {(time_t)epoch, 0};
    settimeofday(&tv, nullptr);
  }
  sendOk();
}

void handleProvision() {  // HTTP version of the BLE "provision" write (ssid + password)
  String ssid = server.arg("ssid");
  if (ssid.isEmpty()) { sendError(400, "ssid is required"); return; }
  provStatus = PROV_RECEIVING;
  staSSID = ssid;
  staPass = server.arg("password");
  prefs.putString("ssid", staSSID);
  prefs.putString("pass", staPass);
  sendOk();  // answer first: joining may move the box's own Wi-Fi channel
  delay(50);
  startStation();
}

void handlePairing() {
  if (server.arg("do") == "stop") pairingUntil = 0;
  else startPairing();
  sendOk();
}

void handleIdentity() {  // like the BLE "identity" read: only after Play is pressed on the box
  if (!inPairing() || !pairingConfirmed) { sendError(403, "press Play on the box to confirm"); return; }
  String j = String("{\"serial\":") + jsonStr(serialNo) + ",\"claim_code\":" + jsonStr(claimCode) +
             ",\"fw\":\"" FW_VERSION "\"}";
  sendJson(200, j);
}

void handleNotFound() { sendError(404, "not found"); }

// =============================================================================
//  setup / loop
// =============================================================================
void setup() {
  Serial.begin(115200);
  randomSeed(esp_random());

  pinMode(BTN_PLAY_PIN, INPUT);
  pinMode(BTN_STOP_PIN, INPUT);
  pinMode(BTN_CHOOSE_PIN, INPUT);
  pinMode(LED_STATUS_PIN, OUTPUT);
  pinMode(LED_PLAY_PIN, OUTPUT);
  pinMode(LED_MSG_PIN, OUTPUT);

  analogReadResolution(12);
  analogSetPinAttenuation(DIAL_PIN, ADC_11db);  // full 0..3.3 V range

  ledcAttachChannel(SPEAKER_PIN, 1000, SPEAKER_RES, SPEAKER_CH);
  ledcAttachChannel(SERVO_PIN, 50, SERVO_RES, SERVO_CH);
  toneOff();
  dancerRest();

  prefs.begin("musicbox", false);
  loadPersisted();

  uint64_t mac = ESP.getEfuseMac();
  snprintf(serialNo, sizeof(serialNo), "MB-%02X%02X", (uint8_t)(mac >> 32), (uint8_t)(mac >> 40));
  snprintf(apSSID, sizeof(apSSID), "Music Box %s", serialNo);

  WiFi.mode(staSSID.isEmpty() ? WIFI_AP : WIFI_AP_STA);
  WiFi.softAP(apSSID, AP_PASS);
  if (!staSSID.isEmpty()) startStation();

  // Start the dial where the knob actually is (no hint at boot).
  dialFiltered = analogRead(DIAL_PIN);
  dialPos = constrain((int)(dialFiltered / (4096.0f / DIAL_POSITIONS)), 0, DIAL_POSITIONS - 1);

  server.enableCORS(true);
  server.on("/", handleRoot);
  server.on("/api/status", handleStatus);
  server.on("/api/cmd", handleCmd);
  server.on("/api/settings", handleSettings);
  server.on("/api/dial", handleDial);
  server.on("/api/message", handleMessage);
  server.on("/api/routine", handleRoutineAdd);
  server.on("/api/routine/delete", handleRoutineDelete);
  server.on("/api/routine/toggle", handleRoutineToggle);
  server.on("/api/time", handleTime);
  server.on("/api/provision", handleProvision);
  server.on("/api/pairing", handlePairing);
  server.on("/api/identity", handleIdentity);
  server.onNotFound(handleNotFound);
  server.begin();

  Serial.println();
  Serial.printf("Music Box %s (fw %s)\n", serialNo, FW_VERSION);
  Serial.printf("Connect to Wi-Fi \"%s\" (password %s) and open http://%s\n",
                apSSID, AP_PASS, WiFi.softAPIP().toString().c_str());
  logEvent("boot", serialNo);
  seqStart(TUNE(J_BOOT, 80), SEQ_JINGLE);
}

void loop() {
  server.handleClient();
  buttonsUpdate();
  dialUpdate();
  seqUpdate();
  routinesUpdate();
  messagesUpdate();
  wifiUpdate();
  servoUpdate();
  ledsUpdate();
}
