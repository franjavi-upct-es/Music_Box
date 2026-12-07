/* TEDS Music Box V15 - ESP32 classic (WROOM-32, not S3/C3), Arduino-ESP32 3.x
   One sketch, two alternative firmwares (they never run together; the heap fits only one):
     Wi-Fi     (TEDS_BLUETOOTH 0): LAN API + browser page; the phone uploads an MP3 and the box plays it.
               Extra library ESP8266Audio. Partition scheme "No OTA (2MB APP/2MB SPIFFS)".
     Bluetooth (TEDS_BLUETOOTH 1): A2DP speaker "TEDS Music Box"; the phone streams live. No Wi-Fi.
               Extra library ESP32-A2DP. Partition scheme "Huge APP (3MB No OTA/1MB SPIFFS)".
   Libraries: RTClib (Adafruit), MFRC522, ESP32Servo. WiFi, WebServer and HTTPClient are built in.
   DAC GPIO26 uses ESP-IDF continuous DMA; no dacWrite() on that pin.
   Any of three GPIO interrupts toggles audio START/STOP.
   NFC controls only the servo, independently of audio; uninterruptible RTC reminder at five-minute clock boundaries. */
#ifndef TEDS_BLUETOOTH
#define TEDS_BLUETOOTH 0 // 0 = Wi-Fi firmware, 1 = Bluetooth firmware
#endif
#define TEDS_WIFI (!TEDS_BLUETOOTH)
#include <Arduino.h>
#include <WiFi.h>
#include <WebServer.h>
#include <HTTPClient.h>
#include <Wire.h>
#include <RTClib.h>
#include <SPI.h>
#include <MFRC522.h>
#include <esp_system.h>
#include <ESP32Servo.h>
#if TEDS_WIFI
#include <LittleFS.h>
#include <AudioFileSourceFS.h>
#include <AudioGeneratorMP3.h>
#include <AudioOutput.h>
#include <freertos/semphr.h>
#include <new>
#include "box_command.h"
#else
#include <BluetoothA2DPSink.h>
#include <string.h>
#endif
#include "reminder_pcm.h"
#include <driver/dac_continuous.h>
#include <atomic>
#include <math.h>
#include <freertos/FreeRTOS.h>
#include <freertos/queue.h>
#include <freertos/task.h>

// ---------- Configuration ----------
// Wi-Fi credentials and the LAN key go in box_secrets.h (git-ignored; copy
// box_secrets.example.h). Without it the box runs offline. Bluetooth needs none.
#if __has_include("box_secrets.h")
#include "box_secrets.h"
#endif
#ifndef BOX_WIFI_SSID
#define BOX_WIFI_SSID ""
#endif
#ifndef BOX_WIFI_PASSWORD
#define BOX_WIFI_PASSWORD ""
#endif
#ifndef BOX_LAN_API_KEY
#define BOX_LAN_API_KEY ""
#endif
const char* WIFI_SSID = BOX_WIFI_SSID;
const char* WIFI_PASSWORD = BOX_WIFI_PASSWORD;
#if TEDS_WIFI
// Private demo key (at least 12 characters). Empty disables remote controls.
const char* BOX_API_KEY = BOX_LAN_API_KEY;
#ifndef TEDS_FORMAT_FS
#define TEDS_FORMAT_FS 0 // 1 only for a new/empty FS, once (make flash FORMAT_FS=1); erases it
#endif
const bool FORMAT_AUDIO_FS_ON_FAIL = TEDS_FORMAT_FS;
const size_t REMOTE_MAX_BYTES = 2UL * 1024 * 1024;
const size_t REMOTE_FS_RESERVE = 64UL * 1024;
const char* REMOTE_PATH = "/remote.mp3";
const char* UPLOAD_PATH = "/incoming.mp3";
const int REMOTE_SONG = 6;
#endif
const char* PUSH_URL = "";        // Optional: http://192.168.1.100:5000/mood
const int BUTTON_PINS[] = {13, 14, 16};
const size_t BUTTON_COUNT = sizeof(BUTTON_PINS)/sizeof(BUTTON_PINS[0]);
const int POT1 = 32, POT2 = 33;
const int SDA_PIN = 21, SCL_PIN = 22;
const int redPins[] = {17, 0, 2};
const int greenPins[] = {4, 12, 15};
const bool COMMON_ANODE = false;
const int MAX_DAC_AMPLITUDE = 25; // Peak DAC counts, retain tested maximum (0..127)
const int VOL_ADC_MIN = 0;          // Calibrate using Serial Monitor if needed
const int VOL_ADC_MAX = 4095;
const bool VOL_REVERSED = false;    // true if knob works backwards
const int VOL_DEAD_ZONE = 3;        // 0..3% = completely muted
const int SAMPLE_RATE = 32000;
const int ADC_MAX = 4095, HYST = 70;
const unsigned long DEBOUNCE_MS = 40;
const uint32_t REMINDER_PERIOD_SECONDS = 300; // RTC :00, :05, :10, ... :55
const int VOICE_VOLUME_PERCENT = 75;
const int VOICE_MAX_DAC_AMPLITUDE = 75; // conservative voice full-scale peak
const int VOICE_PCM_PEAK = 79; // measured peak |sample-128| of original PCM
const bool FORCE_SET_RTC_TIME = false; // true once to set RTC from compile date/time
// false accepts any 7-byte Ultralight-compatible tag; true accepts only the demo UID.
const bool NFC_REQUIRE_DEMO_UID = false;
const byte NFC_DEMO_UID[] = {0x04,0x85,0xA3,0xB2,0x31,0x24,0x91};
const unsigned long NFC_POLL_MS = 150UL; // only while motor is stopped
const uint8_t NFC_ABSENT_SCANS = 3; // clear reader before another cycle
const unsigned long NFC_MOTOR_RUN_MS = 60000UL; // 60 s; use 300000UL for 5 min
const int SERVO_PIN = 25, SERVO_NEUTRAL = 1500;
const int SERVO_FORWARD_COMMAND = 0;    // matches the first command in the standalone test
const int SERVO_REVERSE_COMMAND = 150;  // matches the second command in the standalone test
const unsigned long SERVO_TEST_MS = 3000UL; // also the app terminal's "motor cw" without seconds
// App terminal: which servo direction is "clockwise". 1 = forward write(0), -1 = reverse write(150).
// Flip it if "motor cw" turns the wrong way on your box.
const int MOTOR_CW_DIRECTION = 1;
const unsigned long SERVO_REFRESH_MS = 100UL;
// Diagnostic only: true disables DAC/audio (and Bluetooth in BT firmware).
const bool SERVO_DIAGNOSTIC_AUDIO_OFF = false;
unsigned long lastServoRefresh = 0;
const bool NFC_READ_PAGES = false; // UID is sufficient to trigger motor
const int NFC_SS = 5, NFC_RST = 27, NFC_SCK = 18, NFC_MISO = 19, NFC_MOSI = 23;

// ---------- State ----------
enum Mood { GOOD = 1, SLIGHT_GOOD = 2, NEUTRAL = 3, SLIGHT_BAD = 4, BAD = 5 };
// Explicit declarations avoid Arduino automatic-prototype issues with custom types.
void updateLEDs(Mood mood);
Mood classifyMood(int adc);
Mood classifyWithHysteresis(int adc, Mood previous);
void updatePots(bool first=false);
std::atomic<Mood> selectedMood{NEUTRAL};
int confirmedMood = 0, remoteMood = 0;
std::atomic<int> moodRaw{0}, volumeRaw{0};
std::atomic<int> volumePercent{0};
std::atomic<int> volumeGainQ8{0};
std::atomic<int> playingMood{0}; // 0=idle, 1..5=local, 6=MP3 (Wi-Fi) or Bluetooth audio
#if TEDS_WIFI
std::atomic<bool> remoteBusy{false};
std::atomic<bool> remoteDecodeError{false};
bool audioFSReady=false;
SemaphoreHandle_t audioControlMutex=nullptr;
#endif
std::atomic<bool> audioReady{false};
std::atomic<bool> reminderPlaying{false};
std::atomic<bool> manuallyStopped{false};
std::atomic<bool> voiceTestRequested{false};
std::atomic<bool> scheduledVoiceRequested{false};
std::atomic<uint32_t> rtcEpoch{0};
std::atomic<unsigned long> playbackEpoch{0};
std::atomic<unsigned long> reminderCount{0};
MFRC522 rfid(NFC_SS, NFC_RST);
Servo motor;
// Requests for the NFC/motor task (Serial M/F/B/G/R, app terminal). ms 0 = the code's default.
struct MotorCommand { char code; unsigned long ms; };
QueueHandle_t motorCommandQueue = nullptr;
// -1 = the LEDs show the mood knob; 0..7 = LED1..LED3 bits chosen in the app terminal.
std::atomic<int> ledOverride{-1};
std::atomic<int> currentServoPWM{SERVO_NEUTRAL};
std::atomic<bool> nfcAutoEnabled{true};
std::atomic<bool> emergencyStopRequested{false};
unsigned long motorRunDuration = NFC_MOTOR_RUN_MS;
String lastLoggedUID;
String lastRunUID; // last accepted UID; repeated presentations cannot restart it
unsigned long lastNfcPoll = 0, motorStartedAt = 0;
int lastDirection = 1;
std::atomic<int> motorDirection{0};
std::atomic<bool> nfcPresent{false}, motorInhibited{false};
std::atomic<unsigned long> motorRemainingMs{0};
bool waitForReaderClear = false;
uint8_t absentScans = 0;
bool nfcReady = false, servoReady = false;
RTC_DS3231 rtc;
bool rtcOK = false;
String confirmedAt = "";
unsigned long eventCount = 0;
WebServer server(80);
bool serverStarted = false, wifiWasConnected = false;
unsigned long lastWiFiTry = 0;
QueueHandle_t audioQueue = nullptr, pushQueue = nullptr;
struct ButtonEvent { int mood; int volume; uint32_t buttons; bool start; };
QueueHandle_t buttonEventQueue = nullptr;
TaskHandle_t inputTaskHandle = nullptr;
dac_continuous_handle_t dac = nullptr;
int16_t sineTable[256];

// ---------- Public domain classical excerpts, monophonic adaptations ----------
struct Note { uint16_t hz; uint16_t ms; };
// Simplified monophonic themes from public-domain compositions.
// BAD: Greensleeves, traditional English melody (A minor).
const Note greensleeves[] = {
  {440,300},{523,600},{587,300},{659,450},{698,150},{659,300},
  {587,600},{494,300},{392,450},{440,150},{494,300},
  {523,600},{440,300},{440,450},{415,150},{440,300},
  {494,600},{415,300},{330,900},
  {440,300},{523,600},{587,300},{659,450},{698,150},{659,300},
  {587,600},{494,300},{392,450},{440,150},{494,300},
  {523,450},{494,150},{440,300},{415,450},{370,150},{415,300},
  {440,900},{0,450},
  {784,900},{784,450},{740,150},{659,300},
  {587,600},{494,300},{392,450},{440,150},{494,300},
  {523,600},{440,300},{440,450},{415,150},{440,300},
  {494,600},{415,300},{330,900},
  {784,900},{784,450},{740,150},{659,300},
  {587,600},{494,300},{392,450},{440,150},{494,300},
  {523,450},{494,150},{440,300},{415,450},{370,150},{415,300},
  {440,900},{0,600}
};
// NEUTRAL: Minuet in G major, BWV Anh. 114, Christian Petzold.
const Note minuet[] = {
  {587,400},{392,200},{440,200},{494,200},{523,200},
  {587,400},{392,400},{392,400},
  {659,400},{523,200},{587,200},{659,200},{740,200},
  {784,400},{392,400},{392,400},
  {523,400},{587,200},{523,200},{494,200},{440,200},
  {494,400},{523,200},{494,200},{440,200},{392,200},
  {370,400},{392,200},{440,200},{494,200},{392,200},
  {494,400},{440,800},{0,200},
  {587,400},{392,200},{440,200},{494,200},{523,200},
  {587,400},{392,400},{392,400},
  {659,400},{523,200},{587,200},{659,200},{740,200},
  {784,400},{392,400},{392,400},
  {523,400},{587,200},{523,200},{494,200},{440,200},
  {494,400},{523,200},{494,200},{440,200},{392,200},
  {440,400},{494,200},{440,200},{392,200},{370,200},
  {392,1200},{0,500}
};
// GOOD: Eine kleine Nachtmusik, K. 525, Mozart (opening theme).
const Note nacht[] = {
  {392,280},{587,280},{392,280},{587,280},
  {392,140},{587,140},{392,140},{494,140},{587,560},
  {523,280},{440,280},{523,280},{440,280},
  {523,140},{440,140},{370,140},{440,140},{587,560},
  {392,280},{587,280},{392,280},{587,280},
  {392,140},{587,140},{392,140},{494,140},{587,560},
  {523,280},{440,280},{523,280},{440,280},
  {523,140},{440,140},{370,140},{440,140},{587,560},
  {0,500}
};
const Note prelude[] = {
  {262,220},{330,220},{392,220},{523,220},{659,220},{392,220},{523,220},{659,220},
  {262,220},{330,220},{392,220},{523,220},{659,220},{392,220},{523,220},{659,220},
  {262,220},{294,220},{440,220},{587,220},{698,220},{440,220},{587,220},{698,220},
  {262,220},{294,220},{440,220},{587,220},{698,220},{440,220},{587,220},{698,220},
  {247,220},{294,220},{392,220},{587,220},{698,220},{392,220},{587,220},{698,220},
  {247,220},{294,220},{392,220},{587,220},{698,220},{392,220},{587,220},{698,220},
  {262,220},{330,220},{392,220},{523,220},{659,220},{392,220},{523,220},{659,440}
};
const Note ode[] = {
  {330,320},{330,320},{349,320},{392,320},{392,320},{349,320},{330,320},{294,320},
  {262,320},{262,320},{294,320},{330,320},{330,480},{294,160},{294,640},
  {330,320},{330,320},{349,320},{392,320},{392,320},{349,320},{330,320},{294,320},
  {262,320},{262,320},{294,320},{330,320},{294,480},{262,160},{262,640},
  {294,320},{294,320},{330,320},{262,320},{294,320},{330,160},{349,160},
  {330,320},{262,320},{294,320},{330,160},{349,160},{330,320},{294,320},{262,320},
  {294,320},{196,640},{330,320},{330,320},{349,320},{392,320},{392,320},{349,320},
  {330,320},{294,320},{262,320},{262,320},{294,320},{330,320},{294,480},{262,160},{262,640}
};
struct Song { const Note* notes; size_t count; const char* title; };
const Song songs[] = {
  {nullptr,0,"None"},
  {nacht,sizeof(nacht)/sizeof(nacht[0]),"Mozart - Eine kleine Nachtmusik"},
  {ode,sizeof(ode)/sizeof(ode[0]),"Beethoven - Ode to Joy"},
  {minuet,sizeof(minuet)/sizeof(minuet[0]),"Petzold - Minuet in G Major"},
  {prelude,sizeof(prelude)/sizeof(prelude[0]),"Bach - Prelude in C Major"},
  {greensleeves,sizeof(greensleeves)/sizeof(greensleeves[0]),"Traditional - Greensleeves"}
};
#if TEDS_WIFI
const char* songName(int id) {
  return id==REMOTE_SONG ? "Uploaded MP3" : (id>=0 && id<=5 ? songs[id].title : "None");
}
#endif
const char* moodName(int mood) {
  switch(mood) { case GOOD: return "GOOD"; case SLIGHT_GOOD: return "SLIGHTLY GOOD"; case SLIGHT_BAD: return "SLIGHTLY BAD"; case NEUTRAL: return "NEUTRAL"; case BAD: return "BAD"; default: return "NONE"; }
}

// ---------- LEDs ----------
void setLED(int index, bool red, bool green) {
  digitalWrite(redPins[index], COMMON_ANODE ? !red : red);
  digitalWrite(greenPins[index], COMMON_ANODE ? !green : green);
}
void updateLEDs(Mood mood) {
  // LED1 = green, LED2 = yellow (R+G), LED3 = red.
  const bool green = mood==GOOD || mood==SLIGHT_GOOD;
  const bool yellow = mood==SLIGHT_GOOD || mood==NEUTRAL || mood==SLIGHT_BAD;
  const bool red = mood==SLIGHT_BAD || mood==BAD;
  setLED(0,false,green);
  setLED(1,yellow,yellow);
  setLED(2,red,false);
}
// App terminal: exactly the LEDs in the mask, same colors as the mood display, the others off.
void showLedMask(int mask) {
  setLED(0,false,mask&1);
  setLED(1,mask&2,mask&2);
  setLED(2,mask&4,false);
}
// Called only by the LEDs' owner (input task, or loop() if that task is missing).
void applyLedOverride() {
  static int shown=-1;
  const int mask=ledOverride.load();
  if(mask==shown) return;
  shown=mask;
  if(mask<0) updateLEDs(selectedMood.load());
  else showLedMask(mask);
}

// ---------- Pots, ADC1 works while WiFi is enabled ----------
int readPot(int pin) {
  uint32_t sum=0;
  for(int i=0;i<16;i++) { sum+=analogRead(pin); delayMicroseconds(100); }
  return sum/16;
}
Mood classifyMood(int adc) {
  int band=constrain(adc*5/(ADC_MAX+1),0,4);
  return (Mood)(5-band);
}
Mood classifyWithHysteresis(int adc, Mood previous) {
  // Cross any number of boundaries if the knob moves quickly.
  int band=5-(int)previous;
  while(band<4 && adc >= ((band+1)*(ADC_MAX+1)+4)/5+HYST) band++;
  while(band>0 && adc < (band*(ADC_MAX+1)+4)/5-HYST) band--;
  return (Mood)(5-band);
}
void updatePots(bool first) {
  const int moodADC=readPot(POT1), volADC=readPot(POT2);
  moodRaw.store(moodADC); volumeRaw.store(volADC);
  int percent=constrain((volADC-VOL_ADC_MIN)*100/(VOL_ADC_MAX-VOL_ADC_MIN),0,100);
  if(VOL_REVERSED) percent=100-percent;
  if(percent<=VOL_DEAD_ZONE) percent=0;
  volumePercent.store(percent);
  // Square-law taper: 50% knob = 25% signal amplitude, not 50%.
  // Q8 retains fractional DAC steps until the final sample calculation.
  int gain=(int)((int32_t)MAX_DAC_AMPLITUDE*256*percent*percent/10000);
  volumeGainQ8.store(gain);
  const Mood previous=selectedMood.load();
  Mood next=first ? classifyMood(moodADC) : classifyWithHysteresis(moodADC,previous);
  if(first || next!=previous) {
    selectedMood.store(next);
    if(ledOverride.load()<0) updateLEDs(next); // the app terminal holds the LEDs until "led auto"
    Serial.printf("Selected: %s\n",moodName(next));
  }
}

#if TEDS_BLUETOOTH
// ---------- Bluetooth speaker: decoded stereo PCM -> mono 32 kHz ----------
// Only the existing DMA audio task writes DAC GPIO26. No second I2S/DAC owner.
const int BT_SONG = 6;
BluetoothA2DPSink a2dp;
static constexpr uint32_t BT_CAP = 8192; // 16 KiB, about 256 ms at 32 kHz
static int16_t btRing[BT_CAP];
static uint32_t btHead=0, btTail=0, btUsed=0;
static portMUX_TYPE btMux=portMUX_INITIALIZER_UNLOCKED;
static std::atomic<uint32_t> btRate{44100}, btGeneration{0}, btDropped{0};
static std::atomic<bool> btStreaming{false}, btMuted{false};
static std::atomic<bool> btPauseRequested{false};
static uint32_t btPhase=0, btLastRate=0; // accessed only by PCM callback
const char* songName(int song) {
  return song==BT_SONG ? "Bluetooth audio" : (song>=0 && song<=5 ? songs[song].title : "None");
}
void btClear() {
  portENTER_CRITICAL(&btMux); btHead=btTail=btUsed=0; portEXIT_CRITICAL(&btMux);
}
void btRateChanged(uint16_t rate) {
  if(rate>=8000 && rate<=48000) btRate.store(rate);
}
void btStateChanged(esp_a2d_audio_state_t state, void* arg) {
  const bool active=state==ESP_A2D_AUDIO_STATE_STARTED;
  if(active) {
    if(!btStreaming.exchange(true)) { btClear(); btMuted.store(false); btGeneration.fetch_add(1); }
  } else {
    btStreaming.store(false); btClear();
  }
}
void btData(const uint8_t* data, uint32_t len) {
  if(!btStreaming.load() || btMuted.load() || reminderPlaying.load()) return;
  const uint32_t rate=btRate.load();
  if(rate!=btLastRate) { btLastRate=rate; btPhase=0; }
  int16_t out[128]; size_t n=0;
  // Callback input is little-endian signed 16-bit stereo PCM, not compressed SBC.
  for(uint32_t i=0;i+3<len;i+=4) {
    int16_t l=(int16_t)((uint16_t)data[i] | ((uint16_t)data[i+1]<<8));
    int16_t r=(int16_t)((uint16_t)data[i+2] | ((uint16_t)data[i+3]<<8));
    int16_t mono=(int16_t)(((int32_t)l+r)/2);
    btPhase+=SAMPLE_RATE;
    while(btPhase>=rate) {
      btPhase-=rate; out[n++]=mono;
      if(n==128) {
        portENTER_CRITICAL(&btMux);
        if(btStreaming.load() && !btMuted.load() && !reminderPlaying.load()) {
          for(size_t j=0;j<n;j++) {
            if(btUsed==BT_CAP) { btHead=(btHead+1)%BT_CAP; --btUsed; btDropped.fetch_add(1); }
            btRing[btTail]=out[j]; btTail=(btTail+1)%BT_CAP; ++btUsed;
          }
        }
        portEXIT_CRITICAL(&btMux); n=0;
      }
    }
  }
  if(n) {
    portENTER_CRITICAL(&btMux);
    if(btStreaming.load() && !btMuted.load() && !reminderPlaying.load()) {
      for(size_t j=0;j<n;j++) {
        if(btUsed==BT_CAP) { btHead=(btHead+1)%BT_CAP; --btUsed; btDropped.fetch_add(1); }
        btRing[btTail]=out[j]; btTail=(btTail+1)%BT_CAP; ++btUsed;
      }
    }
    portEXIT_CRITICAL(&btMux);
  }
}
// Returns a block from RAM. Prefill after underrun; never blocks audio or reminders.
size_t btRead(int16_t* out,size_t count,bool& primed) {
  portENTER_CRITICAL(&btMux);
  if(!primed && btUsed>=1024) primed=true;
  size_t n=0;
  if(primed) {
    n=btUsed<count?btUsed:count;
    for(size_t i=0;i<n;i++) { out[i]=btRing[btHead]; btHead=(btHead+1)%BT_CAP; }
    btUsed-=n;
    if(n<count) primed=false;
  }
  portEXIT_CRITICAL(&btMux);
  return n;
}
void setupBluetooth() {
  if(!audioReady.load()) { Serial.println("Bluetooth not started: DAC unavailable"); return; }
  a2dp.set_stream_reader(btData,false); // callback only, no default I2S output
  a2dp.set_sample_rate_callback(btRateChanged);
  a2dp.set_on_audio_state_changed(btStateChanged);
  a2dp.start("TEDS Music Box");
  Serial.printf("Bluetooth speaker requested | free heap %u\n",(unsigned)ESP.getFreeHeap());
}
#endif

// ---------- Continuous audio engine ----------
// Audio task sends blocks to DMA while loop() handles inputs / web server.
// Attack/release envelope reduces clicks; volume updates each block.
#if TEDS_WIFI
// Single DAC owner. MP3 decoder writes a bounded mono PCM FIFO, not another DAC.
// Nearest-neighbor rational rate conversion to 32 kHz. No allocation per sample.
class RemotePcmOutput : public AudioOutput {
 public:
  static constexpr size_t CAP=2048;
  bool begin() override { reset(); return true; }
  bool SetRate(int hz) override {
    if(hz<8000 || hz>48000) return false;
    if(rate!=hz) { rate=hz; fraction=0; }
    return true;
  }
  bool SetChannels(int ch) override { channelCount=ch; return ch==1||ch==2; }
  bool ConsumeSample(int16_t sample[2]) override {
    uint32_t next=fraction+SAMPLE_RATE;
    size_t copies=next/rate;
    if(copies>CAP-used) return false; // decoder will retry identical input sample
    fraction=next%rate;
    int16_t mono=channelCount==2 ? (int16_t)(((int32_t)sample[0]+sample[1])/2) : sample[0];
    while(copies--) { pcm[tail]=mono; tail=(tail+1)%CAP; ++used; }
    return true;
  }
  bool stop() override { return true; } // retain final queued PCM until drained
  void reset() { head=tail=used=0; fraction=0; rate=44100; channelCount=2; }
  size_t available() const { return used; }
  int16_t pop() { if(!used) return 0; int16_t v=pcm[head]; head=(head+1)%CAP; --used; return v; }
 private:
  int16_t pcm[CAP]; size_t head=0,tail=0,used=0;
  uint32_t fraction=0,rate=44100; int channelCount=2;
};
static RemotePcmOutput mp3Output;
// Serialize mailbox publication and decoder ownership changes. All decoder calls
// remain in the audio task. HTTP never opens the file being decoded.
bool postAudioCommand(int cmd) {
  if(!audioReady.load() || !audioControlMutex) return false;
  xSemaphoreTake(audioControlMutex,portMAX_DELAY);
  if(cmd==REMOTE_SONG) {
    if(remoteBusy.load()) { xSemaphoreGive(audioControlMutex); return false; }
    remoteBusy.store(true); remoteDecodeError.store(false);
  }
  bool ok=xQueueOverwrite(audioQueue,&cmd)==pdPASS;
  if(!ok && cmd==REMOTE_SONG) remoteBusy.store(false);
  xSemaphoreGive(audioControlMutex);
  return ok;
}
#endif
void audioTask(void* arg) {
  uint8_t block[256];
#if !CONFIG_DAC_DMA_AUTO_16BIT_ALIGN
  uint16_t aligned[256];
#endif
  int song=0, command=0;
  size_t noteIndex=0;
  uint32_t pos=0, length=0, phase=0, phaseStep=0;
  const uint32_t ramp=SAMPLE_RATE/200; // 5 ms
  int gainQ8=0;
  size_t reminderPos=0;
  bool voice=false;
#if TEDS_WIFI
  AudioFileSourceFS* source=nullptr;
  AudioGeneratorMP3* decoder=nullptr;
  bool mp3EOF=false, mp3HadSamples=false;
  auto closeMp3=[&]() {
    if(decoder) { if(decoder->isRunning()) decoder->stop(); delete decoder; decoder=nullptr; }
    if(source) { source->close(); delete source; source=nullptr; }
    mp3Output.reset(); mp3EOF=false; mp3HadSamples=false;
  };
#else
  uint32_t seenBtGeneration=0;
  bool btPrimed=false;
  int16_t btBlock[256];
#endif
  for(;;) {
#if TEDS_WIFI
    xSemaphoreTake(audioControlMutex,portMAX_DELAY);
#else
    const uint32_t generation=btGeneration.load();
    if(generation!=seenBtGeneration) {
      seenBtGeneration=generation;
      if(btStreaming.load() && !btMuted.load()) {
        song=BT_SONG; noteIndex=0; pos=length=phase=phaseStep=0;
        playingMood.store(song); playbackEpoch.fetch_add(1);
        manuallyStopped.store(false); btPrimed=false;
        Serial.println("BT AUDIO START");
      }
    }
    if(song==BT_SONG && !btStreaming.load()) {
      song=0; playingMood.store(0); btPrimed=false;
      Serial.println("BT AUDIO STOP");
    }
#endif
    if(xQueueReceive(audioQueue,&command,0)==pdTRUE) {
      // Buttons operate only on music. Never reset voice or reminderPos.
      // A song started during a reminder begins after the voice ends.
#if TEDS_WIFI
      closeMp3();
      song=command; noteIndex=0; pos=0; length=0; phase=0; phaseStep=0;
      if(song==REMOTE_SONG) {
        source=new(std::nothrow) AudioFileSourceFS(LittleFS,REMOTE_PATH);
        decoder=new(std::nothrow) AudioGeneratorMP3();
        if(!source || !decoder || !source->isOpen() || !decoder->begin(source,&mp3Output)) {
          Serial.println("MP3 ERROR | open/decode initialization failed (check heap/format)");
          closeMp3(); song=0; remoteDecodeError.store(true);
        } else Serial.println("MP3 START | Wi-Fi file");
      }
      remoteBusy.store(song==REMOTE_SONG);
#else
      if(song==BT_SONG || btStreaming.load()) {
        btMuted.store(true); btClear(); btPrimed=false;
        btPauseRequested.store(true); // main loop sends AVRCP pause, not ISR or DAC task
      }
      song=command; noteIndex=0; pos=0; length=0; phase=0; phaseStep=0;
#endif
      manuallyStopped.store(song==0);
      if(song) playbackEpoch.fetch_add(1);
      playingMood.store(song);
    }
#if TEDS_WIFI
    xSemaphoreGive(audioControlMutex);
#endif
    // RTC deadlines are independent of music, manual STOP and volume knob.
    // Do not consume a pending deadline until any ongoing reminder finishes.
    if(!voice) {
      const bool scheduled=scheduledVoiceRequested.exchange(false);
      const bool test=voiceTestRequested.exchange(false);
      if(scheduled || test) {
        voice=true; reminderPos=0; reminderPlaying.store(true);
        reminderCount.fetch_add(1);
        Serial.printf("REMINDER START | %s | PCM samples: %u | Fixed volume: %d%%\n",
          scheduled?"RTC":"TEST",(unsigned)REMINDER_PCM_LEN,VOICE_VOLUME_PERCENT);
      }
    }
#if TEDS_WIFI
    // Pause decoder and FIFO consumption for the entire protected voice message.
    if(!voice && song==REMOTE_SONG) {
      if(!mp3EOF && mp3Output.available()<sizeof(block)) {
        if(!decoder->loop()) { mp3EOF=true; if(decoder->isRunning()) decoder->stop(); }
        if(mp3Output.available()>1) mp3HadSamples=true;
      }
      if(mp3EOF && !mp3Output.available()) {
        xSemaphoreTake(audioControlMutex,portMAX_DELAY);
        if(!mp3HadSamples) remoteDecodeError.store(true);
        closeMp3(); song=0; playingMood.store(0); remoteBusy.store(false);
        xSemaphoreGive(audioControlMutex);
        Serial.println("MP3 END");
      }
    }
#else
    if(voice) { btClear(); btPrimed=false; }
    size_t btCount=(!voice && song==BT_SONG) ? btRead(btBlock,256,btPrimed) : 0;
#endif
    const int targetGain=volumeGainQ8.load();
    const int voiceGain=VOICE_MAX_DAC_AMPLITUDE*256*VOICE_VOLUME_PERCENT/100;
    for(size_t i=0;i<sizeof(block);i++) {
      if(!voice && song>=1 && song<=5 && length==0) {
        if(noteIndex>=songs[song].count) {
          song=0; playingMood.store(0);
        } else {
          const Note &n=songs[song].notes[noteIndex++];
          length=(uint32_t)n.ms*SAMPLE_RATE/1000;
          phaseStep=(uint32_t)((uint64_t)n.hz*(1ULL<<32)/SAMPLE_RATE);
          pos=0; phase=0;
        }
      }
      const int desiredGain=voice ? voiceGain : targetGain;
      if(desiredGain==0) gainQ8=0; // True digital mute (DAC midpoint).
      if(gainQ8<desiredGain) gainQ8+=min(32,desiredGain-gainQ8);
      if(gainQ8>desiredGain) gainQ8-=min(32,gainQ8-desiredGain);
      int sample=128;
      if(voice) {
        // Play the original uploaded message, converted to unsigned 8-bit PCM.
        // Song position/phase are not advanced while the message plays.
        int pcm=(int)pgm_read_byte(&REMINDER_PCM[reminderPos++])-128;
        sample += (int)((int32_t)pcm*gainQ8/(VOICE_PCM_PEAK*256L));
        if(reminderPos>=REMINDER_PCM_LEN) {
          voice=false; reminderPlaying.store(false);
        }
#if TEDS_WIFI
      } else if(song==REMOTE_SONG) {
        // Same maximum digital amplitude and knob as the five local songs.
        sample += (int)((int32_t)mp3Output.pop()*min(gainQ8,targetGain)/(32768L*256L));
#else
      } else if(song==BT_SONG) {
        if(i<btCount) sample += (int)((int32_t)btBlock[i]*min(gainQ8,targetGain)/(32768L*256L));
#endif
      } else if(song>=1 && song<=5 && length) {
        uint32_t toneLength=length*9/10;
        if(pos<toneLength && phaseStep) {
          uint32_t env=min(ramp,min(pos,toneLength-1-pos));
          sample += (int)((int64_t)sineTable[phase>>24]*min(gainQ8,targetGain)*env/(127LL*256*ramp));
          phase+=phaseStep;
        }
        if(++pos>=length) length=0;
      }
      block[i]=(uint8_t)constrain(sample,0,255);
    }
    size_t written=0;
#if CONFIG_DAC_DMA_AUTO_16BIT_ALIGN
    esp_err_t err=dac_continuous_write(dac,block,sizeof(block),&written,1000);
#else
    for(size_t i=0;i<sizeof(block);i++) aligned[i]=(uint16_t)block[i]<<8;
    esp_err_t err=dac_continuous_write(dac,(uint8_t*)aligned,sizeof(aligned),&written,1000);
#endif
    if(err!=ESP_OK) { Serial.printf("DAC error: %s\n",esp_err_to_name(err)); vTaskDelay(pdMS_TO_TICKS(50)); }
  }
}
void setupAudio() {
  for(int i=0;i<256;i++) sineTable[i]=lround(127.0*sin(2.0*PI*i/256.0));
  audioQueue=xQueueCreate(1,sizeof(int));
#if TEDS_WIFI
  audioControlMutex=xSemaphoreCreateMutex();
  if(!audioQueue || !audioControlMutex) return;
#else
  if(!audioQueue) return;
#endif
  dac_continuous_config_t cfg={};
  cfg.chan_mask=DAC_CHANNEL_MASK_CH1; // GPIO26 on original ESP32
  cfg.desc_num=8; cfg.buf_size=512; cfg.freq_hz=SAMPLE_RATE; cfg.offset=0;
  cfg.clk_src=DAC_DIGI_CLK_SRC_DEFAULT; cfg.chan_mode=DAC_CHANNEL_MODE_SIMUL;
  esp_err_t err=dac_continuous_new_channels(&cfg,&dac);
  if(err==ESP_OK) err=dac_continuous_enable(dac);
  if(err!=ESP_OK) { Serial.printf("DAC init error: %s\n",esp_err_to_name(err)); return; }
  // The Wi-Fi build runs the MP3 decoder inside this task, so it needs the bigger stack.
  if(xTaskCreate(audioTask,"audio",TEDS_WIFI ? 12288 : 6144,nullptr,3,nullptr)==pdPASS) audioReady.store(true);
  else Serial.println("Audio task creation failed");
}

// ---------- NFC + continuous rotation servo ----------
// Use the standalone sketch's angle commands during rotation.
// On a continuous servo these commands select direction/speed, not position.
int servoCommandForDirection(int direction) {
  return direction > 0 ? SERVO_FORWARD_COMMAND : SERVO_REVERSE_COMMAND;
}
bool writeServoDirection(int direction, bool logCommand) {
  if(!motor.attached()) {
    Serial.println("SERVO ERROR | not attached"); return false;
  }
  if(direction == 0) {
    // Neutral is specified in microseconds because default attach ranges vary.
    motor.writeMicroseconds(SERVO_NEUTRAL);
  } else {
    motor.write(servoCommandForDirection(direction));
  }
  currentServoPWM.store(motor.readMicroseconds());
  if(logCommand) {
    if(direction == 0) Serial.printf("SERVO STOP | neutral %d us\n", SERVO_NEUTRAL);
    else Serial.printf("SERVO WRITE | GPIO %d | command %d | PWM %d us\n",
       SERVO_PIN, servoCommandForDirection(direction), currentServoPWM.load());
  }
  return true; // software acknowledgement only, not a physical motion measurement
}
void stopMotor() {
  if(servoReady && !writeServoDirection(0,true)) {
    motorInhibited.store(true);
    Serial.println("ERROR: neutral PWM failed; switch off servo power");
  }
  motorDirection.store(0);
  motorRemainingMs.store(0);
}
bool startMotor(int direction, unsigned long duration) {
  if(!servoReady || motorInhibited.load()) {
    Serial.println("SERVO BLOCKED | not attached or inhibited"); return false;
  }
  if(!writeServoDirection(direction,true)) {
    stopMotor(); motorInhibited.store(true); return false;
  }
  motorStartedAt=millis();
  lastServoRefresh=motorStartedAt;
  motorRunDuration=duration;
  motorRemainingMs.store(duration);
  motorDirection.store(direction);
  return true;
}
void setupNFCServo() {
  // Same attach() API as the user's standalone test; retain project GPIO25.
  // GPIO16 is a button input in the full Music Box firmware.
  pinMode(SERVO_PIN,OUTPUT);
  motor.attach(SERVO_PIN);
  servoReady=motor.attached();
  if(servoReady) stopMotor();
  else Serial.println("ERROR: ESP32Servo attach failed on GPIO25");
  SPI.begin(NFC_SCK,NFC_MISO,NFC_MOSI,NFC_SS);
  rfid.PCD_Init(); delay(100);
  rfid.PCD_DumpVersionToSerial();
  byte version=rfid.PCD_ReadRegister(MFRC522::VersionReg);
  nfcReady=(version!=0x00 && version!=0xFF);
  Serial.printf("NFC version: 0x%02X | Servo: %s\n",version,servoReady?"OK":"missing");
}
// A successful poll selects the tag. Only an accepted new cycle reads its pages.
String pollUID() {
  if(!nfcReady) return "";
  // First use the exact REQA/select sequence from Test_02_TEDS_RFID.
  // WUPA is a fallback for tags previously put into HALT.
  if(!rfid.PICC_IsNewCardPresent()) {
    byte atqa[2]; byte len=sizeof(atqa);
    MFRC522::StatusCode st=rfid.PICC_WakeupA(atqa,&len);
    if(st!=MFRC522::STATUS_OK && st!=MFRC522::STATUS_COLLISION) return "";
  }
  if(!rfid.PICC_ReadCardSerial()) return "";
  String uid;
  for(byte i=0;i<rfid.uid.size;i++) {
    char hex[4]; snprintf(hex,sizeof(hex),i?":%02X":"%02X",(unsigned)rfid.uid.uidByte[i]);
    uid+=hex;
  }
  return uid;
}
bool isAllowedNfc() {
  if(rfid.PICC_GetType(rfid.uid.sak)!=MFRC522::PICC_TYPE_MIFARE_UL ||
     rfid.uid.size!=7) return false;
  if(!NFC_REQUIRE_DEMO_UID) return true;
  for(byte i=0;i<sizeof(NFC_DEMO_UID);i++) {
    if(rfid.uid.uidByte[i]!=NFC_DEMO_UID[i]) return false;
  }
  return true;
}
void readUltralightPages(const String& uid) {
  MFRC522::PICC_Type type=rfid.PICC_GetType(rfid.uid.sak);
  Serial.printf("NFC scan: %s | UID bytes: %u | Type: ",uid.c_str(),(unsigned)rfid.uid.size);
  Serial.println(rfid.PICC_GetTypeName(type));
  if(type!=MFRC522::PICC_TYPE_MIFARE_UL) return;
  for(byte page=4; page<=12; page+=4) {
    byte buffer[18]; byte size=sizeof(buffer);
    MFRC522::StatusCode status=rfid.MIFARE_Read(page,buffer,&size);
    if(status!=MFRC522::STATUS_OK || size<16) {
      Serial.print("Ultralight read failed: "); Serial.println(rfid.GetStatusCodeName(status));
      continue;
    }
    for(byte p=0;p<4;p++) {
      Serial.printf("Page %02u:",(unsigned)(page+p));
      for(byte j=0;j<4;j++) Serial.printf(" %02X",(unsigned)buffer[p*4+j]);
      Serial.println();
    }
  }
}
// All servo decisions belong to this task; no audio state is consulted.
void updateNFCServo() {
  // One owner for all servo commands, including Serial diagnostics.
  if(emergencyStopRequested.exchange(false)) {
    if(motorCommandQueue) xQueueReset(motorCommandQueue);
    motorInhibited.store(true); nfcAutoEnabled.store(false);
    stopMotor(); waitForReaderClear=true; absentScans=0;
    Serial.println("SERVO STOP | inhibited; R enables NFC again");
    return;
  }
  MotorCommand command;
  while(motorCommandQueue && xQueueReceive(motorCommandQueue,&command,0)==pdTRUE) {
    if(command.code=='R') {
      if(motorDirection.load()!=0) Serial.println("SERVO active; send S before R");
      else {
        lastRunUID=""; lastLoggedUID=""; waitForReaderClear=true; absentScans=0;
        motorInhibited.store(false); nfcAutoEnabled.store(true);
        Serial.println("NFC rearmed | remove tag, then present it again");
      }
    } else if(command.code=='M' || command.code=='F' || command.code=='B' || command.code=='G') {
      // Diagnostic test replaces any current cycle and disables NFC auto-trigger.
      // The test is bounded, and NFC remains off until the explicit R command.
      if(!servoReady) { Serial.println("MANUAL TEST FAILED | servo not attached"); continue; }
      nfcAutoEnabled.store(false); motorInhibited.store(false);
      if(motorDirection.load()!=0) {
        stopMotor();
        // Neutral pause before a possible direction reversal. S remains queued.
        vTaskDelay(pdMS_TO_TICKS(250));
      }
      waitForReaderClear=true; absentScans=0;
      if(emergencyStopRequested.load()) return;
      const unsigned long duration = command.ms ? command.ms : command.code=='G' ? NFC_MOTOR_RUN_MS : SERVO_TEST_MS;
      if(startMotor(command.code=='B'?-1:1,duration))
        Serial.printf("MANUAL TEST | %lu ms | NFC disabled until R\n",duration);
    }
  }
  const unsigned long now=millis();
  if(motorInhibited.load()) {
    if(motorDirection.load()!=0) stopMotor();
    return;
  }
  if(motorDirection.load()!=0) {
    const unsigned long elapsed=now-motorStartedAt;
    if(elapsed>=motorRunDuration) {
      stopMotor(); waitForReaderClear=true; absentScans=0;
      Serial.println("SERVO STOP | timed cycle complete");
    } else {
      motorRemainingMs.store(motorRunDuration-elapsed);
      // LEDC already repeats the pulse automatically; refresh the command as a diagnostic safeguard.
      // Do not change motorStartedAt. No NFC reads and no audio-dependent stop.
      if(now-lastServoRefresh>=SERVO_REFRESH_MS) {
        lastServoRefresh=now;
        if(!motor.attached()) {
          Serial.println("SERVO ERROR | PWM detached; stopping cycle");
          stopMotor(); motorInhibited.store(true); nfcAutoEnabled.store(false);
        } else {
          if(!writeServoDirection(motorDirection.load(),false)) {
            stopMotor(); motorInhibited.store(true); nfcAutoEnabled.store(false);
          }
        }
      }
    }
    return; // NFC is not polled during a rotation cycle.
  }
  if(!nfcAutoEnabled.load()) return;
  if(now-lastNfcPoll<NFC_POLL_MS) return;
  lastNfcPoll=now;
  String uid=pollUID();
  if(!uid.length()) {
    if(absentScans<NFC_ABSENT_SCANS) absentScans++;
    if(absentScans>=NFC_ABSENT_SCANS) {
      nfcPresent.store(false);
      lastLoggedUID="";
      waitForReaderClear=false;
    }
    return;
  }
  absentScans=0;
  nfcPresent.store(true);
  const bool allowed=isAllowedNfc();
  if(uid!=lastLoggedUID) {
    lastLoggedUID=uid;
    Serial.printf("NFC | UID %s | length %u | type ",uid.c_str(),(unsigned)rfid.uid.size);
    Serial.println(rfid.PICC_GetTypeName(rfid.PICC_GetType(rfid.uid.sak)));
    Serial.printf("NFC decision | allowed=%d | sameUID=%d | clearRequired=%d | servoReady=%d | inhibited=%d\n",
      (int)allowed,(int)(uid==lastRunUID),(int)waitForReaderClear,(int)servoReady,(int)motorInhibited.load());
  }
  if(allowed && !waitForReaderClear && uid!=lastRunUID && servoReady && !motorInhibited.load()) {
    const int direction=lastRunUID.length() ? -lastDirection : lastDirection;
    if(NFC_READ_PAGES) readUltralightPages(uid);
    rfid.PICC_HaltA(); rfid.PCD_StopCrypto1();
    if(startMotor(direction,NFC_MOTOR_RUN_MS)) {
      lastRunUID=uid; lastDirection=direction;
      Serial.printf("SERVO START | UID: %s | Direction: %d | Duration: %lu ms\n",uid.c_str(),direction,NFC_MOTOR_RUN_MS);
      nfcPresent.store(false);
    }
    return;
  }
  rfid.PICC_HaltA(); rfid.PCD_StopCrypto1();
}
void nfcMotorTask(void* arg) {
  for(;;) {
    updateNFCServo();
    const TickType_t waitTicks=pdMS_TO_TICKS(10);
    vTaskDelay(waitTicks ? waitTicks : 1);
  }
}
void updateMotorSerial() {
  while(Serial.available()) {
    char c=Serial.read();
    if(c>='a' && c<='z') c-=('a'-'A');
    if(c=='S'||c=='R'||c=='M'||c=='F'||c=='B'||c=='G') {
      // Emergency stop flag is visible even if the command queue is full.
      if(c=='S') { motorInhibited.store(true); emergencyStopRequested.store(true); continue; }
      const MotorCommand request={c,0};
      if(!motorCommandQueue || xQueueSend(motorCommandQueue,&request,0)!=pdTRUE)
        Serial.println("SERVO command queue unavailable/full");
    }
    if(c=='v'||c=='V') {
      if(!audioReady.load()) Serial.println("Audio unavailable");
      else if(reminderPlaying.load()) Serial.println("Reminder already playing - not interrupted");
      else voiceTestRequested.store(true);
    }
    if(c=='t'||c=='T') {
      uint32_t stamp=rtcEpoch.load();
      if(!stamp) Serial.println("RTC unavailable");
      else {
        DateTime current(stamp), next((stamp/REMINDER_PERIOD_SECONDS+1)*REMINDER_PERIOD_SECONDS);
        Serial.printf("RTC %02u:%02u:%02u | Next reminder %02u:%02u:%02u\n",current.hour(),current.minute(),current.second(),next.hour(),next.minute(),next.second());
      }
    }
  }
}

// ---------- RTC ----------
String rtcTime() {
  uint32_t stamp=rtcEpoch.load();
  if(!stamp) return "";
  DateTime t(stamp);
  char s[24];
  snprintf(s,sizeof(s),"%04u-%02u-%02uT%02u:%02u:%02u",(unsigned)t.year(),(unsigned)t.month(),(unsigned)t.day(),(unsigned)t.hour(),(unsigned)t.minute(),(unsigned)t.second());
  return String(s);
}
void setupRTC() {
  Wire.begin(SDA_PIN,SCL_PIN);
  Wire.setTimeOut(50);
  rtcOK=rtc.begin();
  if(rtcOK && (rtc.lostPower() || FORCE_SET_RTC_TIME)) {
    rtc.adjust(DateTime(F(__DATE__),F(__TIME__)));
    Serial.println("RTC set from build time; verify local clock with T");
  }
  if(rtcOK) {
    DateTime t=rtc.now();
    if(t.isValid()) rtcEpoch.store(t.unixtime());
    Serial.printf("RTC ready | %s\n",rtcTime().c_str());
  } else Serial.println("RTC missing - scheduled reminders disabled; V still works");
}
// RTC task exclusively reads DS3231 after setup. Cached timestamp for web/button task.
void rtcReminderTask(void* arg) {
  uint32_t lastSlot=0;
  bool initialized=false;
  for(;;) {
    DateTime t=rtc.now();
    if(t.isValid()) {
      const uint32_t stamp=t.unixtime();
      rtcEpoch.store(stamp);
      const uint32_t slot=stamp/REMINDER_PERIOD_SECONDS;
      const uint32_t secondsIntoSlot=stamp%REMINDER_PERIOD_SECONDS;
      if(!initialized) {
        lastSlot=slot; initialized=true;
        // Boot at an exact boundary: play only within the first two seconds.
        if(secondsIntoSlot<2 && audioReady.load()) scheduledVoiceRequested.store(true);
      } else if(slot!=lastSlot) {
        // No backlog on RTC corrections or long outages. Only a fresh boundary.
        if(slot>lastSlot && secondsIntoSlot<2 && audioReady.load()) {
          scheduledVoiceRequested.store(true);
          Serial.printf("RTC REMINDER DUE | %02u:%02u:%02u\n",t.hour(),t.minute(),t.second());
        }
        lastSlot=slot;
      }
    } else rtcEpoch.store(0);
    vTaskDelay(pdMS_TO_TICKS(100));
  }
}

// ---------- Optional outgoing HTTP POST ----------
struct MoodEvent { int mood; int volume; unsigned long id; char timestamp[24]; };
void pushTask(void* arg) {
  MoodEvent e;
  for(;;) if(xQueueReceive(pushQueue,&e,portMAX_DELAY)==pdTRUE) {
    if(WiFi.status()!=WL_CONNECTED) { Serial.println("Mood push skipped: offline"); continue; }
    WiFiClient client;
    HTTPClient http;
    http.setConnectTimeout(1500); http.setTimeout(1500);
    if(http.begin(client,PUSH_URL)) {
      char json[180];
      snprintf(json,sizeof(json),"{\"event\":%lu,\"mood_id\":%d,\"mood\":\"%s\",\"volume\":%d,\"timestamp\":\"%s\"}",e.id,e.mood,moodName(e.mood),e.volume,e.timestamp);
      http.addHeader("Content-Type","application/json");
      int status=http.POST(String(json));
      Serial.printf("Mood push HTTP result: %d\n",status);
      http.end();
    }
  }
}
// ---------- Three interrupt-driven buttons ----------
// The ISR only wakes the input task. No ADC, Serial, WiFi, delay or audio in ISR.
void IRAM_ATTR buttonISR(void* arg) {
  const uint32_t bit=1UL << (uintptr_t)arg;
  BaseType_t higherPriorityTaskWoken=pdFALSE;
  xTaskNotifyFromISR(inputTaskHandle,bit,eSetBits,&higherPriorityTaskWoken);
  if(higherPriorityTaskWoken==pdTRUE) portYIELD_FROM_ISR();
}
struct ButtonDebounce {
  bool raw;
  bool stable;
  bool fallingEdge;
  unsigned long changedAt;
};
// Independent input task: a slow HTTP request does not delay a song change.
// This task owns all ADC reads and LEDs after setup; atomics publish live status.
void inputTask(void* arg) {
  ButtonDebounce buttons[BUTTON_COUNT];
  for(size_t i=0;i<BUTTON_COUNT;i++) {
    const bool level=digitalRead(BUTTON_PINS[i]);
    buttons[i]={level,level,false,millis()};
  }
  unsigned long lastPot=millis();
  for(;;) {
    uint32_t edges=0;
    const TickType_t waitTicks=pdMS_TO_TICKS(5);
    xTaskNotifyWait(0,0xFFFFFFFFUL,&edges,waitTicks ? waitTicks : 1);
    const unsigned long now=millis();
    uint32_t pressed=0;
    for(size_t i=0;i<BUTTON_COUNT;i++) {
      ButtonDebounce& b=buttons[i];
      const uint32_t bit=1UL<<i;
      if(edges & bit) b.fallingEdge=true;
      const bool level=digitalRead(BUTTON_PINS[i]);
      if(level!=b.raw) { b.raw=level; b.changedAt=now; }
      if(now-b.changedAt>=DEBOUNCE_MS) {
        if(b.stable!=level) {
          b.stable=level;
          if(level==LOW && b.fallingEdge) pressed|=bit;
          b.fallingEdge=false;
        } else if(level==HIGH) b.fallingEdge=false;
      }
    }
    if(pressed || now-lastPot>=50) {
      updatePots(); // refresh mood and volume, including immediately on a press
      lastPot=now;
    }
    applyLedOverride();
    if(pressed) {
      const int mood=(int)selectedMood.load();
      const bool start=!playingMood.load(); // voice has priority and is never toggled
      const int command=start ? mood : 0;
      // Direct latest-wins mailbox to audio task; no wait for the main loop.
#if TEDS_WIFI
      if(audioReady.load()) postAudioCommand(command);
#else
      if(audioReady.load()) xQueueOverwrite(audioQueue,&command);
#endif
      const ButtonEvent e={mood,volumePercent.load(),pressed,start};
      if(xQueueSend(buttonEventQueue,&e,0)!=pdTRUE)
        Serial.println("Button status queue full; audio command still sent");
    }
  }
}
void setupButtons() {
  buttonEventQueue=xQueueCreate(8,sizeof(ButtonEvent));
  if(!buttonEventQueue) { Serial.println("Button event queue allocation failed"); return; }
  if(xTaskCreate(inputTask,"buttons",4096,nullptr,2,&inputTaskHandle)!=pdPASS) {
    vQueueDelete(buttonEventQueue); buttonEventQueue=nullptr;
    inputTaskHandle=nullptr;
    Serial.println("Button task creation failed"); return;
  }
  for(size_t i=0;i<BUTTON_COUNT;i++)
    attachInterruptArg(BUTTON_PINS[i],buttonISR,(void*)(uintptr_t)i,FALLING);
}
// RTC, HTTP and event history stay on the main loop, not in an ISR.
void processButtonEvents() {
  if(!buttonEventQueue) return;
  ButtonEvent event;
  while(xQueueReceive(buttonEventQueue,&event,0)==pdTRUE) {
    const int command=event.mood;
    if(!event.start) { Serial.println("BUTTON | STOP - waiting for next action"); continue; }
    confirmedMood=command; confirmedAt=rtcTime(); eventCount++;
    Serial.print("BUTTON:");
    for(size_t i=0;i<BUTTON_COUNT;i++) if(event.buttons & (1UL<<i))
      Serial.printf(" %u (GPIO %d)",(unsigned)i+1,BUTTON_PINS[i]);
    Serial.printf(" | START | %s | %s | Volume %d%%\n",moodName(command),songs[command].title,event.volume);
    if(pushQueue) {
      MoodEvent e={command,event.volume,eventCount,{0}};
      confirmedAt.toCharArray(e.timestamp,sizeof(e.timestamp));
      if(xQueueSend(pushQueue,&e,0)!=pdTRUE) Serial.println("Mood push queue full");
    }
  }
}

// ---------- Local web interface ----------
const char PAGE[] PROGMEM=R"HTML(<!doctype html>
<html><head><meta name="viewport" content="width=device-width, initial-scale=1"><title>TEDS Music Box</title>
<style>body{font:16px system-ui;max-width:620px;margin:40px auto;padding:0 16px}pre{white-space:pre-wrap;background:#eee;padding:16px;border-radius:8px}button{padding:10px;margin:4px}</style></head>
<body><h1>TEDS Music Box</h1><p>Live status (local Wi-Fi)</p><pre id="status">Connecting...</pre>
<p>Send a recommendation (does not start music):</p>
<button onclick="sendMood(5)">BAD</button><button onclick="sendMood(4)">SLIGHTLY BAD</button><button onclick="sendMood(3)">NEUTRAL</button><button onclick="sendMood(2)">SLIGHTLY GOOD</button><button onclick="sendMood(1)">GOOD</button><button onclick="sendMood(0)">Clear</button>
)HTML"
// Directives cannot sit inside a raw string: the page is split into adjacent literals.
#if TEDS_WIFI
R"HTML(<p id="reply"></p><hr><h2>Play on Music Box</h2>
<p>Local demo: MP3 only, up to 2 MiB subject to available flash.</p>
<label>Box key <input id="key" type="password" autocomplete="off"></label><br>
<input id="mp3" type="file" accept=".mp3,audio/mpeg">
<button onclick="uploadMusic()">Upload &amp; play</button><button onclick="music('/api/music/play')">Replay saved MP3</button><button onclick="music('/api/music/stop')">Stop music</button>
<p><button onclick="localSong(1)">Good</button><button onclick="localSong(2)">Slightly good</button><button onclick="localSong(3)">Neutral</button><button onclick="localSong(4)">Slightly bad</button><button onclick="localSong(5)">Bad</button></p>
<p id="musicReply"></p><script>
const auth=()=>({'X-Box-Key':document.getElementById('key').value});
async function music(path,body){const r=await fetch(path,{method:'POST',headers:auth(),body});const msg=await r.text();document.getElementById('musicReply').textContent=msg;if(!r.ok)throw Error(msg);return msg;}
async function uploadMusic(){try{const f=document.getElementById('mp3').files[0];if(!f)throw Error('Choose an MP3 first');const status=await fetch('/api/music/status',{headers:auth()});if(!status.ok)throw Error(await status.text());let info=await status.json();if(!info.fs_ready||!info.audio_ready)throw Error('Audio storage or engine unavailable');if(f.size>info.max_upload_bytes||f.size+65536>info.free_bytes)throw Error('MP3 too large for available storage');if(info.remote_busy){await music('/api/music/stop');for(let i=0;i<30&&info.remote_busy;i++){await new Promise(r=>setTimeout(r,100));const r=await fetch('/api/music/status',{headers:auth()});if(!r.ok)throw Error(await r.text());info=await r.json();}if(info.remote_busy)throw Error('Music still busy');}const form=new FormData();form.append('file',f);await music('/api/music/upload',form);}catch(e){document.getElementById('musicReply').textContent=e.message;}}
function localSong(n){music('/api/music/local',new URLSearchParams({mood:n})).catch(()=>{});}

)HTML"
#else
R"HTML(<p id="reply"></p><script>
)HTML"
#endif
R"HTML(async function refresh(){try{const r=await fetch('/api/status',{cache:'no-store'});if(!r.ok)throw Error(r.status);document.getElementById('status').textContent=JSON.stringify(await r.json(),null,2);}catch(e){document.getElementById('status').textContent='Connection lost';}}
async function sendMood(m){try{const r=await fetch('/api/recommendation',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:'mood='+m});document.getElementById('reply').textContent=await r.text();refresh();}catch(e){document.getElementById('reply').textContent='Send failed';}}
refresh();setInterval(refresh,1000);</script></body></html>)HTML";
void handleStatus() {
  int playing=playingMood.load();
  char json[1400];
  snprintf(json,sizeof(json),"{\"selected_mood\":\"%s\",\"selected_id\":%d,\"pot1_adc\":%d,\"pot2_adc\":%d,\"volume\":%d,\"dac_gain_q8\":%d,\"confirmed_mood\":\"%s\",\"confirmed_id\":%d,\"confirmed_at\":\"%s\",\"event\":%lu,\"playing\":%s,\"song\":\"%s\",\"remote_mood\":\"%s\",\"audio_ready\":%s,\"reminder_playing\":%s,\"nfc_recent\":%s,\"manually_stopped\":%s,\"reminder_count\":%lu,\"motor_direction\":%d,\"motor_remaining_ms\":%lu,\"nfc_scan_paused\":%s,\"motor_inhibited\":%s,\"nfc_ready\":%s,\"servo_ready\":%s,\"voice_volume\":%d,\"rtc_time\":\"%s\"}",moodName(selectedMood.load()),(int)selectedMood.load(),moodRaw.load(),volumeRaw.load(),volumePercent.load(),volumeGainQ8.load(),moodName(confirmedMood),confirmedMood,confirmedAt.c_str(),eventCount,(playing && !reminderPlaying.load())?"true":"false",songName(playing),moodName(remoteMood),audioReady.load()?"true":"false",reminderPlaying.load()?"true":"false",
    nfcPresent.load()?"true":"false",
    manuallyStopped.load()?"true":"false",reminderCount.load(),
    motorDirection.load(),motorRemainingMs.load(),(motorDirection.load()!=0 || !nfcAutoEnabled.load())?"true":"false",motorInhibited.load()?"true":"false",nfcReady?"true":"false",servoReady?"true":"false",VOICE_VOLUME_PERCENT,rtcTime().c_str());
  server.sendHeader("Cache-Control","no-store");
  server.send(200,"application/json",json);
}
void handleRecommendation() {
  String value=server.arg("mood");
  if(value!="0" && value!="1" && value!="2" && value!="3" && value!="4" && value!="5") {
    server.send(400,"text/plain","mood must be 0, 1, 2, 3, 4 or 5"); return;
  }
  remoteMood=value.toInt();
  Serial.printf("WiFi recommendation received: %s\n",moodName(remoteMood));
  server.send(200,"text/plain",String("Received: ")+moodName(remoteMood));
}
#if TEDS_WIFI
// LAN demo endpoint; deliberately separate from the colleague's cloud API.
// Only fixed filenames; incoming uploads cannot overwrite a file in use.
File incomingFile;
size_t incomingBytes=0;
int uploadError=0;
bool uploadComplete=false;
const char* keyHeaders[]={"X-Box-Key"};
bool hasBoxKey() {
  return strlen(BOX_API_KEY)>=12 && server.header("X-Box-Key")==BOX_API_KEY;
}
bool requireBoxKey() {
  if(hasBoxKey()) return true;
  server.send(401,"text/plain","Set/check X-Box-Key in firmware (minimum 12 characters)");
  return false;
}
void handleRemoteUploadData() {
  HTTPUpload &u=server.upload();
  if(u.status==UPLOAD_FILE_START) {
    if(incomingFile) incomingFile.close();
    incomingBytes=0; uploadError=0; uploadComplete=false;
    if(!hasBoxKey()) { uploadError=401; return; }
    if(!audioFSReady || !audioReady.load()) { uploadError=503; return; }
    if(remoteBusy.load()) { uploadError=409; return; }
    String name=u.filename; name.toLowerCase();
    if(!name.endsWith(".mp3")) { uploadError=415; return; }
    LittleFS.remove(UPLOAD_PATH);
    incomingFile=LittleFS.open(UPLOAD_PATH,"w");
    if(!incomingFile) uploadError=507;
  } else if(u.status==UPLOAD_FILE_WRITE) {
    if(uploadError || !incomingFile) return;
    if(incomingBytes+u.currentSize>REMOTE_MAX_BYTES ||
       LittleFS.totalBytes()-LittleFS.usedBytes()<u.currentSize+REMOTE_FS_RESERVE) {
      uploadError=507; incomingFile.close(); LittleFS.remove(UPLOAD_PATH); return;
    }
    if(incomingFile.write(u.buf,u.currentSize)!=u.currentSize) { uploadError=507; return; }
    incomingBytes+=u.currentSize;
  } else if(u.status==UPLOAD_FILE_END) {
    if(incomingFile) incomingFile.close();
    uploadComplete=!uploadError && incomingBytes>0 && incomingBytes==u.totalSize;
    if(!uploadComplete && !uploadError) uploadError=400;
  } else if(u.status==UPLOAD_FILE_ABORTED) {
    if(incomingFile) incomingFile.close();
    if(hasBoxKey() && audioFSReady) LittleFS.remove(UPLOAD_PATH);
    uploadError=400; uploadComplete=false;
  }
}
void handleRemoteUploadFinish() {
  if(!requireBoxKey()) return;
  if(incomingFile) incomingFile.close();
  int err=uploadError; bool complete=uploadComplete; uploadComplete=false;
  if(err || !complete) {
    if(audioFSReady) LittleFS.remove(UPLOAD_PATH);
    server.send(err?err:400,"text/plain",err==409?"Stop the current MP3 first":err==507?"Not enough flash space / file too large":err==415?"MP3 only":"Upload incomplete or audio unavailable");
    return;
  }
  // Preserve previous file until a complete replacement is received.
  LittleFS.remove(REMOTE_PATH);
  if(!LittleFS.rename(UPLOAD_PATH,REMOTE_PATH)) { server.send(507,"text/plain","Could not save MP3"); return; }
  if(!postAudioCommand(REMOTE_SONG)) { server.send(503,"text/plain","Saved but playback could not be queued"); return; }
  server.send(202,"text/plain","MP3 saved; playback queued");
}
void handleRemotePlay() {
  if(!requireBoxKey()) return;
  if(!audioFSReady || !LittleFS.exists(REMOTE_PATH)) { server.send(404,"text/plain","Upload an MP3 first"); return; }
  if(!postAudioCommand(REMOTE_SONG)) { server.send(409,"text/plain","Stop the current MP3 first, or audio unavailable"); return; }
  server.send(202,"text/plain","Playback queued");
}
void handleRemoteStop() {
  if(!requireBoxKey()) return;
  if(!postAudioCommand(0)) { server.send(503,"text/plain","Audio unavailable"); return; }
  server.send(202,"text/plain","Music stop queued; voice reminder unaffected");
}
void handleRemoteLocal() {
  if(!requireBoxKey()) return;
  String id=server.arg("mood");
  if(id.length()!=1 || id[0]<'1' || id[0]>'5') { server.send(400,"text/plain","Mood must be 1..5"); return; }
  if(!postAudioCommand(id.toInt())) { server.send(503,"text/plain","Audio unavailable"); return; }
  server.send(202,"text/plain","Local song queued");
}
void handleRemoteStatus() {
  if(!requireBoxKey()) return;
  size_t freeBytes=audioFSReady?LittleFS.totalBytes()-LittleFS.usedBytes():0;
  char json[360];
  snprintf(json,sizeof(json),"{\"remote_busy\":%s,\"playing_id\":%d,\"voice_active\":%s,\"decode_error\":%s,\"fs_ready\":%s,\"audio_ready\":%s,\"free_bytes\":%u,\"max_upload_bytes\":%u}",remoteBusy.load()?"true":"false",playingMood.load(),reminderPlaying.load()?"true":"false",remoteDecodeError.load()?"true":"false",audioFSReady?"true":"false",audioReady.load()?"true":"false",(unsigned)freeBytes,(unsigned)REMOTE_MAX_BYTES);
  server.sendHeader("Cache-Control","no-store"); server.send(200,"application/json",json);
}
// ---------- App terminal: POST /api/command, form cmd=<one line> (box_command.h) ----------
// Each command goes to the same owner the buttons and Serial use (audio mailbox,
// motor task queue, LED mask drawn by the input task), so it replaces whatever
// that part of the box is doing. The reply is plain text for the app's log.
const char* BOX_COMMAND_HELP =
  "led 1 | led 1 2 | led 2 | led 2 3 | led 3 | led off | led auto\n"
  "motor cw [seconds] | motor ccw [seconds] | motor stop | nfc on\n"
  "play reminder | play song 1-5 | play mp3 | stop\n"
  "status | help";
void describeLeds(int mask,char* out,size_t size) {
  String on, off;
  for(int i=0;i<3;i++) {
    String& list=(mask&(1<<i)) ? on : off;
    if(list.length()) list+=" + ";
    list+="LED"; list+=(char)('1'+i);
  }
  if(!on.length()) snprintf(out,size,"All LEDs off");
  else if(!off.length()) snprintf(out,size,"%s on",on.c_str());
  else snprintf(out,size,"%s on, %s off",on.c_str(),off.c_str());
}
int runBoxCommand(const BoxCommand& c,char* reply,size_t size) {
  switch(c.kind) {
    case BoxCmd::Invalid: snprintf(reply,size,"%s",c.error); return 400;
    case BoxCmd::Help: snprintf(reply,size,"%s",BOX_COMMAND_HELP); return 200;
    case BoxCmd::Leds: {
      ledOverride.store(c.value);
      char leds[48]; describeLeds(c.value,leds,sizeof(leds));
      snprintf(reply,size,"%s (the mood knob waits until: led auto)",leds); return 200;
    }
    case BoxCmd::LedsAuto:
      ledOverride.store(-1);
      snprintf(reply,size,"LEDs follow the mood knob again (%s)",moodName(selectedMood.load())); return 200;
    case BoxCmd::MotorCw: case BoxCmd::MotorCcw: {
      if(!servoReady) { snprintf(reply,size,"Servo not attached (check GPIO %d and its power)",SERVO_PIN); return 503; }
      const bool cw=c.kind==BoxCmd::MotorCw;
      const int direction=(cw ? 1 : -1)*MOTOR_CW_DIRECTION;
      const MotorCommand m={direction>0 ? 'F' : 'B', c.value ? c.value*1000UL : SERVO_TEST_MS};
      if(!motorCommandQueue || xQueueSend(motorCommandQueue,&m,0)!=pdTRUE) { snprintf(reply,size,"Motor busy, try again"); return 503; }
      snprintf(reply,size,"Motor %s for %lu s (NFC cards wait until: nfc on)",cw?"clockwise":"counterclockwise",m.ms/1000UL); return 200;
    }
    case BoxCmd::MotorStop:
      motorInhibited.store(true); emergencyStopRequested.store(true); // same as Serial S
      snprintf(reply,size,"Motor stopped (NFC cards wait until: nfc on)"); return 200;
    case BoxCmd::NfcOn: {
      if(motorDirection.load()!=0) { snprintf(reply,size,"The motor is turning: send motor stop first"); return 409; }
      const MotorCommand m={'R',0};
      if(!motorCommandQueue || xQueueSend(motorCommandQueue,&m,0)!=pdTRUE) { snprintf(reply,size,"Motor busy, try again"); return 503; }
      snprintf(reply,size,"NFC cards start the motor again (lift the tag, then present it)"); return 200;
    }
    case BoxCmd::PlaySong:
      if(!postAudioCommand(c.value)) { snprintf(reply,size,"Audio unavailable"); return 503; }
      snprintf(reply,size,"Playing song %d: %s%s",c.value,songs[c.value].title,reminderPlaying.load()?" (after the reminder)":"");
      return 200;
    case BoxCmd::PlayReminder:
      if(!audioReady.load()) { snprintf(reply,size,"Audio unavailable"); return 503; }
      if(reminderPlaying.load()) { snprintf(reply,size,"The reminder is already playing"); return 200; }
      voiceTestRequested.store(true);
      snprintf(reply,size,"Playing the reminder (music carries on after it)"); return 200;
    case BoxCmd::PlayMp3:
      if(!audioFSReady || !LittleFS.exists(REMOTE_PATH)) { snprintf(reply,size,"No MP3 on the box yet: upload one first"); return 409; }
      if(!postAudioCommand(REMOTE_SONG)) { snprintf(reply,size,"The MP3 is already playing (or audio is unavailable)"); return 409; }
      snprintf(reply,size,"Playing the uploaded MP3"); return 200;
    case BoxCmd::StopMusic:
      if(!postAudioCommand(0)) { snprintf(reply,size,"Audio unavailable"); return 503; }
      snprintf(reply,size,"Music stopped"); return 200;
    case BoxCmd::Status: {
      const int direction=motorDirection.load();
      char motorText[48], leds[48];
      if(!direction) snprintf(motorText,sizeof(motorText),"stopped");
      else snprintf(motorText,sizeof(motorText),"%s, %lu s left",direction*MOTOR_CW_DIRECTION>0?"clockwise":"counterclockwise",
        (motorRemainingMs.load()+999UL)/1000UL);
      const int mask=ledOverride.load();
      if(mask<0) snprintf(leds,sizeof(leds),"mood knob");
      else describeLeds(mask,leds,sizeof(leds));
      snprintf(reply,size,"Song: %s | Reminder: %s\nMotor: %s | NFC cards: %s\nLEDs: %s | Mood: %s | Volume: %d%%",
        songName(playingMood.load()),reminderPlaying.load()?"playing":"no",motorText,nfcAutoEnabled.load()?"on":"off",
        leds,moodName(selectedMood.load()),volumePercent.load());
      return 200;
    }
  }
  snprintf(reply,size,"Unknown command"); return 400;
}
void handleBoxCommand() {
  if(!requireBoxKey()) return;
  const String line=server.arg("cmd");
  char reply[320];
  const int code=runBoxCommand(parseBoxCommand(line.c_str()),reply,sizeof(reply));
  Serial.printf("APP COMMAND | %s | %d | %s\n",line.c_str(),code,reply);
  server.sendHeader("Cache-Control","no-store");
  server.send(code,"text/plain",reply);
}
#endif
void setupWiFi() {
#if TEDS_WIFI
  server.collectHeaders(keyHeaders,1);
  server.on("/api/music/upload",HTTP_POST,handleRemoteUploadFinish,handleRemoteUploadData);
  server.on("/api/music/play",HTTP_POST,handleRemotePlay);
  server.on("/api/music/stop",HTTP_POST,handleRemoteStop);
  server.on("/api/music/local",HTTP_POST,handleRemoteLocal);
  server.on("/api/music/status",HTTP_GET,handleRemoteStatus);
  server.on("/api/command",HTTP_POST,handleBoxCommand);
#endif
  server.on("/",HTTP_GET,[]{server.send_P(200,"text/html",PAGE);});
  server.on("/api/status",HTTP_GET,handleStatus);
  server.on("/api/recommendation",HTTP_POST,handleRecommendation);
  if(!WIFI_SSID[0]) { Serial.println("WiFi credentials empty - offline mode"); return; }
  WiFi.mode(WIFI_STA); WiFi.setAutoReconnect(true);
  WiFi.begin(WIFI_SSID,WIFI_PASSWORD); lastWiFiTry=millis();
}
void updateWiFi() {
  if(!WIFI_SSID[0]) return;
  bool connected=WiFi.status()==WL_CONNECTED;
  if(connected && !wifiWasConnected) {
    if(!serverStarted) { server.begin(); serverStarted=true; }
    Serial.print("Music Box URL: http://"); Serial.println(WiFi.localIP());
  }
  if(!connected && wifiWasConnected) Serial.println("WiFi disconnected - local mode remains active");
  wifiWasConnected=connected;
  if(connected && serverStarted) server.handleClient();
  else if(millis()-lastWiFiTry>=15000) { lastWiFiTry=millis(); WiFi.reconnect(); }
}

// ---------- Arduino setup / loop ----------
void setup() {
  Serial.begin(115200);
  delay(1000);
#if TEDS_WIFI
  Serial.printf("\nBOOT V15 WIFI | reset reason: %d (brownout=%d)\n",(int)esp_reset_reason(),(int)ESP_RST_BROWNOUT);
#else
  Serial.printf("\nBOOT V15 BLUETOOTH | reset reason: %d (brownout=%d)\n",(int)esp_reset_reason(),(int)ESP_RST_BROWNOUT);
#endif
  for(size_t i=0;i<BUTTON_COUNT;i++) pinMode(BUTTON_PINS[i],INPUT_PULLUP);
  pinMode(POT1,INPUT); pinMode(POT2,INPUT);
  analogReadResolution(12);
  analogSetPinAttenuation(POT1,ADC_11db); analogSetPinAttenuation(POT2,ADC_11db);
  for(int i=0;i<3;i++) { pinMode(redPins[i],OUTPUT); pinMode(greenPins[i],OUTPUT); setLED(i,false,false); }
  updatePots(true);
  setupRTC();
  if(!SERVO_DIAGNOSTIC_AUDIO_OFF) setupAudio();
  else Serial.println("DIAGNOSTIC: DAC/audio disabled");
  // Attach servo after audio has claimed its DAC pin (GPIO26). GPIO25 stays PWM.
  setupNFCServo();
  if(rtcOK && xTaskCreate(rtcReminderTask,"rtcReminder",4096,nullptr,2,nullptr)!=pdPASS)
    Serial.println("RTC scheduler task failed - scheduled reminders unavailable");
  setupButtons(); // physical buttons alone request music playback
  // Dedicated motor task: Wi-Fi requests cannot delay normal stop checks.
  motorCommandQueue=xQueueCreate(8,sizeof(MotorCommand));
  if(!motorCommandQueue || xTaskCreate(nfcMotorTask,"nfcMotor",4096,nullptr,2,nullptr)!=pdPASS) {
    stopMotor(); motorInhibited.store(true);
    Serial.println("NFC/motor task allocation failed - motor disabled");
  }
#if TEDS_WIFI
  if(PUSH_URL[0]) {
    pushQueue=xQueueCreate(4,sizeof(MoodEvent));
    if(pushQueue && xTaskCreate(pushTask,"moodPush",6144,nullptr,1,nullptr)!=pdPASS) { vQueueDelete(pushQueue); pushQueue=nullptr; }
  }
  audioFSReady=LittleFS.begin(FORMAT_AUDIO_FS_ON_FAIL);
  if(audioFSReady) { LittleFS.remove(UPLOAD_PATH); Serial.printf("Audio FS: %u bytes free\n",(unsigned)(LittleFS.totalBytes()-LittleFS.usedBytes())); }
  else Serial.println("Audio FS unavailable; local songs and reminders remain available");
  setupWiFi();
#else
  // Portable mode: no Wi-Fi or MP3 decoder to conserve heap. Use Wi-Fi build for LAN API.
  if(!SERVO_DIAGNOSTIC_AUDIO_OFF) setupBluetooth();
#endif
  Serial.println("TEDS Music Box ready. Press ANY BUTTON for music START/STOP. NFC starts a fixed 60-second servo cycle only. Serial M/F tests write(0) for 3 seconds, B tests write(150); G tests write(0) for 60 seconds; S stops, R rearms NFC; V tests voice; T shows RTC.");
}
void loop() {
  static unsigned long lastLog=0;
  static bool wasVoice=false;
  static int wasSong=0;
  unsigned long now=millis();
  // Keep the pots usable if the independent task could not be allocated.
  if(!inputTaskHandle) { updatePots(); applyLedOverride(); }
  processButtonEvents(); updateMotorSerial();
  bool voiceNow=reminderPlaying.load(); int songNow=playingMood.load();
  if(wasVoice && !voiceNow) Serial.println("REMINDER END");
  if(wasSong && !songNow && !manuallyStopped.load()) Serial.println("SONG FINISHED");
  wasVoice=voiceNow; wasSong=songNow;
  processButtonEvents();
#if TEDS_WIFI
  updateWiFi();
#else
  if(btPauseRequested.exchange(false) && btStreaming.load() && btMuted.load()) a2dp.pause();
#endif
  if(now-lastLog>=500) {
    lastLog=now;
#if TEDS_BLUETOOTH
    Serial.printf("BT streaming:%d | rate:%lu | dropped:%lu | heap:%u\n",(int)btStreaming.load(),(unsigned long)btRate.load(),(unsigned long)btDropped.load(),(unsigned)ESP.getFreeHeap());
#endif
    Serial.printf("Mood: %s | POT1: %d | POT2: %d | Volume: %d%% | DAC peak: %.2f | Song: %s | Reminder: %d | Motor: %d | PWM: %d us | Remaining: %lu ms | NFC auto: %d | Uptime: %lu s\n",moodName(selectedMood.load()),moodRaw.load(),volumeRaw.load(),volumePercent.load(),volumeGainQ8.load()/256.0,songName(playingMood.load()),(int)reminderPlaying.load(),motorDirection.load(),currentServoPWM.load(),motorRemainingMs.load(),(int)nfcAutoEnabled.load(),now/1000UL);
  }
  delay(2);
}
