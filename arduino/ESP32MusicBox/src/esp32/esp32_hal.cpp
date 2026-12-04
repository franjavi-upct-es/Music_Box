// Music Box · ESP32 drivers. See esp32_hal.h.
#if defined(ARDUINO_ARCH_ESP32)

#include "esp32_hal.h"

#include <Arduino.h>
#include <algorithm>
#include <AudioFileSourceFS.h>
#include <AudioGeneratorAAC.h>
#include <AudioGeneratorFLAC.h>
#include <AudioGeneratorMP3.h>
#include <AudioGeneratorOpus.h>
#include <AudioGeneratorWAV.h>
#include <FS.h>
#include <LittleFS.h>
#include <MFRC522.h>
#include <NetworkClientSecure.h>
#include <NimBLEDevice.h>
#include <SPI.h>
#include <WiFi.h>

#include "dac_output.h"
#include "ds3231.h"
#include "m4a_source.h"
#include <esp_sntp.h>
#include <sys/time.h>

#include <cmath>
#include <functional>
#include <mutex>
#include <vector>

namespace mb
{

  namespace
  {

    // BOX_API §2.2
    const char *const SERVICE_UUID = "6d750001-6d62-4f78-8000-00805f9b34fb";
    const char *const IDENTITY_UUID = "6d750002-6d62-4f78-8000-00805f9b34fb";
    const char *const CONFIRM_UUID = "6d750003-6d62-4f78-8000-00805f9b34fb";
    const char *const WIFI_SCAN_UUID = "6d750004-6d62-4f78-8000-00805f9b34fb";
    const char *const PROVISION_UUID = "6d750005-6d62-4f78-8000-00805f9b34fb";
    const char *const STATUS_UUID = "6d750006-6d62-4f78-8000-00805f9b34fb";
    const uint16_t MANUFACTURER_ID = 0xFFFF; // provisional (BOX_API §2.1)
    const uint8_t END_OF_MESSAGE = 0x04;
    const size_t MAX_PROVISION_BYTES = 2048;
    const char *const NOT_CONFIRMED = "{\"error\":\"press a button on the box to confirm\"}";

    const char *const STATE_FILE = "/state.json";
    const char *const STATE_TMP = "/state.tmp";
    const char *const SOUND_DIR = "/snd1"; // bump the number to re-render the sounds

    // Audio: one decoder at a time, run by its own task.
    SemaphoreHandle_t audioLock = nullptr;
    DacOutput *dac = nullptr;
    AudioGenerator *decoder = nullptr;
    AudioFileSource *source = nullptr;
    bool audioPaused = false;

    Ds3231 rtc;
    MFRC522 *rfid = nullptr;
    fs::FS &media = LittleFS; // the RC522 has the SPI bus: audio lives in the internal flash
    std::atomic<bool> ntpSynced{false};

    std::mutex provisionMutex;
    std::string provisionRx, provisionDone;
    bool provisionReady = false;

    NimBLECharacteristic *identityChar = nullptr;
    NimBLECharacteristic *confirmChar = nullptr;
    NimBLECharacteristic *wifiScanChar = nullptr;
    NimBLECharacteristic *statusChar = nullptr;

    TaskHandle_t netTask = nullptr;
    Esp32Hal *self = nullptr;

    struct AudioGuard
    {
      AudioGuard() { xSemaphoreTake(audioLock, portMAX_DELAY); }
      ~AudioGuard() { xSemaphoreGive(audioLock); }
    };

    void closeDecoder()
    {
      if (decoder)
      {
        decoder->stop();
        delete decoder;
        decoder = nullptr;
      }
      if (source)
      {
        source->close();
        delete source;
        source = nullptr;
      }
      if (dac)
        dac->stop();
      audioPaused = false;
    }

    // Picks the decoder from the extension (BOX_API §3.2: the format follows it).
    bool openDecoder(fs::FS &fs, const char *path)
    {
      closeDecoder();
      std::string p = path;
      std::string ext = p.substr(p.rfind('.') + 1);
      if (ext == "m4a")
      {
        M4aSource *m4a = new M4aSource(fs, path);
        if (!m4a->ok())
        {
          delete m4a;
          return false;
        }
        source = m4a;
        decoder = new AudioGeneratorAAC();
      }
      else
      {
        source = new AudioFileSourceFS(fs, path);
        if (ext == "wav")
          decoder = new AudioGeneratorWAV();
        else if (ext == "mp3")
          decoder = new AudioGeneratorMP3();
        else if (ext == "aac")
          decoder = new AudioGeneratorAAC(); // ADTS
        else if (ext == "flac")
          decoder = new AudioGeneratorFLAC();
        else if (ext == "opus" || ext == "ogg" || ext == "oga")
          decoder = new AudioGeneratorOpus(); // Ogg Opus (not Vorbis)
      }
      if (!decoder || !source->isOpen() || !decoder->begin(source, dac))
      {
        closeDecoder();
        return false;
      }
      return true;
    }

    void audioTask(void *)
    {
      for (;;)
      {
        bool busy;
        {
          AudioGuard g;
          if (decoder && !audioPaused && decoder->isRunning() && !decoder->loop())
            closeDecoder(); // end of file
          busy = decoder && !audioPaused;
        }
        if (busy)
          taskYIELD();
        else
          vTaskDelay(5); // the DAC write blocks while its DMA buffers are full
      }
    }

    void netTaskMain(void *)
    {
      for (;;)
      {
        ulTaskNotifyTake(pdTRUE, portMAX_DELAY);
        self->runNetJob();
      }
    }

    class ProvisionCallbacks : public NimBLECharacteristicCallbacks
    {
      void onWrite(NimBLECharacteristic *c, NimBLEConnInfo &) override
      {
        NimBLEAttValue v = c->getValue();
        self->onProvisionChunk(v.data(), v.size());
      }
    };

    class ServerCallbacks : public NimBLEServerCallbacks
    {
      void onConnect(NimBLEServer *, NimBLEConnInfo &info) override
      {
        Serial.printf("[ble] phone connected (%s)\n", info.getAddress().toString().c_str());
      }
      void onDisconnect(NimBLEServer *, NimBLEConnInfo &, int reason) override
      {
        Serial.printf("[ble] phone disconnected (reason %d)\n", reason);
      }
      void onAuthenticationComplete(NimBLEConnInfo &info) override
      {
        Serial.printf("[ble] link %s\n", info.isEncrypted() ? "encrypted" : "NOT encrypted");
      }
    };

    // Short sounds as note lists, rendered once to WAV (the decoder plays them).
    struct Tone
    {
      uint16_t hz, ms;
    };
    const std::vector<Tone> SOUNDS[(int)Sound::Count] = {
        {{392, 90}, {523, 90}, {659, 90}, {784, 180}},    // Boot
        {{659, 160}, {523, 160}, {392, 320}},             // Mood1 (BT1, sad): falling
        {{587, 140}, {587, 220}},                         // Mood2 (BT2, neutral): level
        {{523, 90}, {659, 90}, {784, 220}},               // Mood3 (BT3, happy): rising
        {{784, 140}, {0, 60}, {1047, 300}},               // NewMessage
        {{523, 70}, {784, 70}, {523, 70}, {784, 70}},     // Pairing
        {{523, 80}, {659, 80}, {784, 80}, {1047, 240}},   // Confirm
        {{440, 220}},                                     // Neutral
        {{831, 400}, {740, 400}, {659, 400}, {494, 700}}, // Reminder (chime)
    };

    void writeLe(File &f, uint32_t v, int bytes)
    {
      for (int i = 0; i < bytes; i++)
        f.write((uint8_t)(v >> (8 * i)));
    }

    void renderWav(const char *path, const std::vector<Tone> &tones)
    {
      const uint32_t rate = 22050;
      uint32_t samples = 0;
      for (auto &t : tones)
        samples += rate * t.ms / 1000;
      File f = LittleFS.open(path, FILE_WRITE);
      if (!f)
        return;
      f.write((const uint8_t *)"RIFF", 4);
      writeLe(f, 36 + samples * 2, 4);
      f.write((const uint8_t *)"WAVEfmt ", 8);
      writeLe(f, 16, 4);
      writeLe(f, 1, 2);
      writeLe(f, 1, 2);
      writeLe(f, rate, 4);
      writeLe(f, rate * 2, 4);
      writeLe(f, 2, 2);
      writeLe(f, 16, 2);
      f.write((const uint8_t *)"data", 4);
      writeLe(f, samples * 2, 4);
      int16_t buf[256];
      size_t n = 0;
      for (auto &t : tones)
      {
        uint32_t len = rate * t.ms / 1000;
        for (uint32_t i = 0; i < len; i++)
        {
          float env = std::min(1.0f, std::min(i / (rate * 0.005f), (len - i) / (rate * 0.03f))); // no clicks
          float v = t.hz ? sinf(2.0f * (float)M_PI * t.hz * i / rate) * env * 0.45f : 0.0f;
          buf[n++] = (int16_t)(v * 32767);
          if (n == 256)
          {
            f.write((const uint8_t *)buf, sizeof(buf));
            n = 0;
          }
        }
      }
      if (n)
        f.write((const uint8_t *)buf, n * 2);
      f.close();
    }

  } // namespace

  // ================================================================== setup

  void Esp32Hal::begin(const std::string &bleName)
  {
    self = this;
    bleName_ = bleName;

    for (int i = 0; i < 3; i++)
    {
      if (pins_.moodButton[i] >= 0)
        pinMode(pins_.moodButton[i], pins_.buttonsActiveHigh ? INPUT : INPUT_PULLUP);
      for (int pin : {pins_.ledRed[i], pins_.ledGreen[i]})
        if (pin >= 0)
        {
          pinMode(pin, OUTPUT);
          digitalWrite(pin, LOW);
        }
    }
    analogReadResolution(12);

    // Clock: the RTC keeps UTC; the box starts with the right time, offline.
    rtcOk_ = rtc.begin(pins_.i2cSda, pins_.i2cScl);
    uint32_t t = 0;
    if (!rtcOk_)
    {
      log("[rtc] DS3231 not found: the clock waits for NTP or the server");
    }
    else if (rtc.lostPower())
    {
      log("[rtc] DS3231 lost power (battery?): the clock waits for NTP or the server");
    }
    else if (rtc.read(t))
    {
      if (t > 1700000000)
      {
        timeval tv{(time_t)t, 0};
        settimeofday(&tv, nullptr);
        Serial.printf("[rtc] clock set from the DS3231: %lu\n", (unsigned long)t);
      }
    }
    sntp_set_time_sync_notification_cb([](timeval *)
                                       { ntpSynced = true; });

    // Storage
    if (!LittleFS.begin(true))
      log("[fs] LittleFS failed to mount");
    media.mkdir("/msg");
    media.mkdir("/lib");
    renderSounds();
    Serial.printf("[fs] %u KB free for audio\n", (unsigned)((LittleFS.totalBytes() - LittleFS.usedBytes()) / 1024));

    // NFC reader
    if (pins_.rfidSs >= 0)
    {
      SPI.begin(pins_.rfidSck, pins_.rfidMiso, pins_.rfidMosi, pins_.rfidSs);
      rfid = new MFRC522(pins_.rfidSs, pins_.rfidRst);
      rfid->PCD_Init();
      byte version = rfid->PCD_ReadRegister(MFRC522::VersionReg);
      nfcOk_ = version == 0x91 || version == 0x92 || version == 0x88 || version == 0xB2;
      Serial.printf("[nfc] RC522 %s (version 0x%02X)\n", nfcOk_ ? "found" : "NOT found", version);
    }

    // The disk's motor: 20 kHz PWM (silent), off.
    if (pins_.motor >= 0)
    {
      ledcAttach(pins_.motor, 20000, 8);
      ledcWrite(pins_.motor, 0);
    }

    // Speaker: internal DAC -> analog amplifier
    audioLock = xSemaphoreCreateMutex();
    dac = new DacOutput(pins_.dacOut);
    xTaskCreatePinnedToCore(audioTask, "audio", 10240, nullptr, 2, nullptr, 1);

    // Network
    WiFi.persistent(false);
    WiFi.mode(WIFI_STA);
    WiFi.setAutoReconnect(true);
    xTaskCreatePinnedToCore(netTaskMain, "net", 12288, nullptr, 1, &netTask, 0);
  }

  void Esp32Hal::renderSounds()
  {
    LittleFS.mkdir(SOUND_DIR);
    for (int i = 0; i < (int)Sound::Count; i++)
    {
      char path[24];
      snprintf(path, sizeof(path), "%s/%d.wav", SOUND_DIR, i);
      if (!LittleFS.exists(path))
        renderWav(path, SOUNDS[i]);
    }
  }

  void Esp32Hal::loop()
  {
    motorUpdate();
    // NTP answered: write the time into the RTC so it survives power cuts.
    if (ntpSynced.exchange(false) && rtcOk_)
    {
      rtc.write((uint32_t)time(nullptr));
      log("[rtc] DS3231 set from NTP");
    }
    if (!ntpStarted_ && WiFi.status() == WL_CONNECTED)
    {
      ntpStarted_ = true;
      configTzTime(tz_.c_str(), "pool.ntp.org", "time.google.com");
    }
    // Wi-Fi scan for the app (pairing mode only).
    if (scanning_)
    {
      int n = WiFi.scanComplete();
      if (n == WIFI_SCAN_FAILED)
      {
        scanning_ = false;
      }
      else if (n >= 0)
      {
        std::vector<int> order;
        for (int i = 0; i < n; i++)
          order.push_back(i);
        std::sort(order.begin(), order.end(), [](int a, int b)
                  { return WiFi.RSSI(a) > WiFi.RSSI(b); });
        std::string json = "[";
        std::vector<std::string> seen;
        for (int i : order)
        {
          std::string ssid = WiFi.SSID(i).c_str();
          if (ssid.empty() || std::find(seen.begin(), seen.end(), ssid) != seen.end())
            continue;
          std::string esc;
          for (char c : ssid)
          {
            if (c == '"' || c == '\\')
              esc += '\\';
            if ((uint8_t)c >= 0x20)
              esc += c;
          }
          char item[128];
          snprintf(item, sizeof(item), "%s{\"ssid\":\"%s\",\"rssi\":%d,\"secure\":%s}", seen.empty() ? "" : ",",
                   esc.c_str(), (int)WiFi.RSSI(i), WiFi.encryptionType(i) == WIFI_AUTH_OPEN ? "false" : "true");
          if (json.size() + strlen(item) + 1 > 500)
            break; // a GATT value holds 512 bytes
          json += item;
          seen.push_back(ssid);
        }
        json += "]";
        if (wifiScanChar)
          wifiScanChar->setValue(json);
        WiFi.scanDelete();
        scanning_ = false;
        Serial.printf("[wifi] scan: %u networks for the app\n", (unsigned)seen.size());
      }
    }
  }

  // ==================================================================== time

  uint32_t Esp32Hal::ms() { return millis(); }

  int64_t Esp32Hal::utcNow()
  {
    time_t t = time(nullptr);
    return t > 1700000000 ? (int64_t)t : 0;
  }

  void Esp32Hal::setUtc(int64_t utc)
  {
    timeval tv{(time_t)utc, 0};
    settimeofday(&tv, nullptr);
    if (rtcOk_)
      rtc.write((uint32_t)utc);
  }

  void Esp32Hal::setTimezone(const std::string &posixTz)
  {
    tz_ = posixTz;
    setenv("TZ", tz_.c_str(), 1);
    tzset();
  }

  // ========================================================= buttons + LEDs

  bool Esp32Hal::buttonDown(int i)
  {
    int pin = pins_.moodButton[i];
    if (pin < 0)
      return false;
    return digitalRead(pin) == (pins_.buttonsActiveHigh ? HIGH : LOW);
  }

  void Esp32Hal::setLed(int i, LedColor c)
  {
    bool red = c == LedColor::Red;
    bool green = c == LedColor::Green;
    if (pins_.ledRed[i] >= 0)
      digitalWrite(pins_.ledRed[i], red ? HIGH : LOW);
    if (pins_.ledGreen[i] >= 0)
      digitalWrite(pins_.ledGreen[i], green ? HIGH : LOW);
  }

  // Potentiometers: smoothed, and a change under 2 % is ignored (no jitter).
  int Esp32Hal::readKnob(int pin, Knob &k)
  {
    if (pin < 0)
      return -1;
    int raw = analogRead(pin);
    k.filtered = k.filtered < 0 ? raw : k.filtered + (raw - k.filtered) * 0.1f;
    int pct = (int)(k.filtered * 100 / 4095 + 0.5f);
    if (k.last < 0 || abs(pct - k.last) >= 2 || pct == 0 || pct == 100)
      k.last = pct;
    return k.last;
  }

  int Esp32Hal::volumeKnob() { return readKnob(pins_.volumeKnob, volume_); }

  int Esp32Hal::feelingKnob() { return readKnob(pins_.feelingKnob, feeling_); }

  // The RC522 reads a tag once when it is placed, then puts it to sleep
  // (HLTA). While it lies there, a WUPA every 150 ms wakes it to check it is
  // still present (a sleeping tag answers WUPA but not the REQA that looks
  // for new tags). Three checks with no answer (~0.5 s): it was lifted off.
  void Esp32Hal::nfcService()
  {
    if (!rfid || !nfcOk_ || millis() - lastNfcPoll_ < 150)
      return;
    lastNfcPoll_ = millis();
    if (!onReader_.empty())
    {
      rfid->PCD_WriteRegister(MFRC522::TxModeReg, 0x00);
      rfid->PCD_WriteRegister(MFRC522::RxModeReg, 0x00);
      rfid->PCD_WriteRegister(MFRC522::ModWidthReg, 0x26);
      byte atqa[2];
      byte size = sizeof(atqa);
      MFRC522::StatusCode r = rfid->PICC_WakeupA(atqa, &size);
      bool there = r == MFRC522::STATUS_OK || r == MFRC522::STATUS_COLLISION;
      rfid->PICC_HaltA(); // back to sleep
      if (there)
      {
        nfcMisses_ = 0;
        return;
      }
      if (++nfcMisses_ < 3)
        return;
      lifted_ = onReader_;
      onReader_.clear();
      nfcMisses_ = 0;
      return;
    }
    if (!rfid->PICC_IsNewCardPresent() || !rfid->PICC_ReadCardSerial())
      return;
    char hex[4];
    std::string uid;
    for (byte i = 0; i < rfid->uid.size; i++)
    {
      snprintf(hex, sizeof(hex), i ? ":%02X" : "%02X", rfid->uid.uidByte[i]); // BOX_API §3.2.1: 04:A3:5B:1C
      uid += hex;
    }
    rfid->PICC_HaltA();
    rfid->PCD_StopCrypto1();
    onReader_ = uid;
    nfcMisses_ = 0;
    placed_ = uid;
  }

  bool Esp32Hal::nfcPoll(std::string &uid)
  {
    nfcService();
    if (placed_.empty())
      return false;
    uid = placed_;
    placed_.clear();
    return true;
  }

  bool Esp32Hal::nfcLifted(std::string &uid)
  {
    if (lifted_.empty())
      return false;
    uid = lifted_;
    lifted_.clear();
    return true;
  }

  // The disk's motor: PWM through its driver, with a soft start and stop
  // (0 to full in ~0.5 s) so the disk doesn't jerk.
  void Esp32Hal::motorUpdate()
  {
    if (pins_.motor < 0 || millis() - motorStepAt_ < 10)
      return;
    motorStepAt_ = millis();
    int target = motorOn_ ? pins_.motorSpeed * 255 / 100 : 0;
    if (motorDuty_ == target)
      return;
    int step = 5;
    int duty = motorDuty_ < target ? std::min(target, motorDuty_ + step) : std::max(target, motorDuty_ - step);
    motorDuty_ = (uint8_t)duty;
    ledcWrite(pins_.motor, motorDuty_);
  }

  // =================================================================== audio

  bool Esp32Hal::audioPlay(const std::string &path, uint32_t)
  {
    if (path.empty() || !media.exists(path.c_str()))
      return false;
    AudioGuard g;
    bool ok = openDecoder(media, path.c_str());
    if (!ok)
      Serial.printf("[audio] can't decode %s\n", path.c_str());
    return ok;
  }

  void Esp32Hal::audioPause(bool paused)
  {
    AudioGuard g;
    if (!decoder)
      return;
    audioPaused = paused;
    if (paused)
      dac->stop(); // the DAC restarts by itself on the next sample
  }

  void Esp32Hal::audioStop()
  {
    AudioGuard g;
    closeDecoder();
  }

  bool Esp32Hal::audioBusy()
  {
    AudioGuard g;
    return decoder != nullptr;
  }

  void Esp32Hal::audioVolume(uint8_t percent) { dac->setVolume(percent); }

  bool Esp32Hal::playSound(Sound s)
  {
    char path[24];
    snprintf(path, sizeof(path), "%s/%d.wav", SOUND_DIR, (int)s);
    AudioGuard g;
    return openDecoder(LittleFS, path);
  }

  // ================================================================= storage

  bool Esp32Hal::removeFile(const std::string &path) { return !path.empty() && media.remove(path.c_str()); }

  bool Esp32Hal::fileExists(const std::string &path) { return !path.empty() && media.exists(path.c_str()); }

  uint64_t Esp32Hal::storageUsed() { return LittleFS.usedBytes(); }

  uint64_t Esp32Hal::storageTotal() { return LittleFS.totalBytes(); }

  bool Esp32Hal::loadState(std::string &json)
  {
    File f = LittleFS.open(STATE_FILE, FILE_READ);
    if (!f)
      return false;
    json.resize(f.size());
    size_t n = f.read((uint8_t *)&json[0], json.size());
    f.close();
    return n == json.size();
  }

  bool Esp32Hal::saveState(const std::string &json)
  {
    File f = LittleFS.open(STATE_TMP, FILE_WRITE);
    if (!f)
      return false;
    size_t n = f.write((const uint8_t *)json.data(), json.size());
    f.close();
    if (n != json.size())
      return false;
    return LittleFS.rename(STATE_TMP, STATE_FILE); // atomic: a power cut keeps the old file
  }

  // ================================================================= network

  void Esp32Hal::wifiJoin(const std::string &ssid, const std::string &pass)
  {
    ssid_ = ssid;
    joinStartedMs_ = millis();
    WiFi.disconnect(false, false);
    WiFi.begin(ssid.c_str(), pass.c_str());
    ntpStarted_ = false;
  }

  WifiState Esp32Hal::wifiState()
  {
    if (ssid_.empty())
      return WifiState::Off;
    if (millis() - joinStartedMs_ < 500)
      return WifiState::Joining; // status still shows the old link
    switch (WiFi.status())
    {
    case WL_CONNECTED:
      return WifiState::Connected;
    case WL_CONNECT_FAILED:
    case WL_NO_SSID_AVAIL:
      return WifiState::Failed;
    default:
      return WifiState::Joining;
    }
  }

  std::string Esp32Hal::wifiName() { return WiFi.status() == WL_CONNECTED ? ssid_ : ""; }

  bool Esp32Hal::netSubmit(const NetJob &job)
  {
    if (netState_.load() != 0)
      return false;
    job_ = job;
    netState_ = 1;
    xTaskNotifyGive(netTask);
    return true;
  }

  bool Esp32Hal::netPoll(NetResult &out)
  {
    if (netState_.load() != 2)
      return false;
    out = std::move(result_);
    result_ = NetResult{};
    netState_ = 0;
    return true;
  }

  // A small HTTP/1.1 client. HTTPClient would do, but it drags strptime and
  // mktime into IRAM (cookie dates) and IRAM is full with Wi-Fi + BLE + audio.
  namespace
  {

    // Digits by hand: on the classic ESP32 with PSRAM, every libc function lands
    // in IRAM, and IRAM is the scarcest memory here.
    size_t parseNumber(const char *s, int base)
    {
      size_t v = 0;
      while (*s == ' ')
        s++;
      for (;; s++)
      {
        int d = *s >= '0' && *s <= '9'                                   ? *s - '0'
                : base == 16 && (*s | 0x20) >= 'a' && (*s | 0x20) <= 'f' ? (*s | 0x20) - 'a' + 10
                                                                         : -1;
        if (d < 0)
          return v;
        v = v * base + (size_t)d;
      }
    }

    struct Url
    {
      bool https = false;
      std::string host, path;
      uint16_t port = 80;
    };

    bool parseUrl(const std::string &u, Url &out)
    {
      size_t p;
      if (u.rfind("https://", 0) == 0)
      {
        out.https = true;
        out.port = 443;
        p = 8;
      }
      else if (u.rfind("http://", 0) == 0)
      {
        out.https = false;
        out.port = 80;
        p = 7;
      }
      else
        return false;
      size_t slash = u.find('/', p);
      std::string hostPort = u.substr(p, slash == std::string::npos ? std::string::npos : slash - p);
      out.path = slash == std::string::npos ? "/" : u.substr(slash);
      size_t colon = hostPort.find(':');
      out.host = hostPort.substr(0, colon);
      if (colon != std::string::npos)
        out.port = (uint16_t)parseNumber(hostPort.c_str() + colon + 1, 10);
      return !out.host.empty();
    }

    const uint32_t IDLE_TIMEOUT_MS = 20000;

    bool readLine(NetworkClient &c, std::string &line)
    {
      line.clear();
      uint32_t deadline = millis() + IDLE_TIMEOUT_MS;
      while ((int32_t)(deadline - millis()) > 0)
      {
        int ch = c.read();
        if (ch < 0)
        {
          if (!c.connected())
            return false;
          delay(1);
          continue;
        }
        if (ch == '\n')
        {
          if (!line.empty() && line.back() == '\r')
            line.pop_back();
          return true;
        }
        if (line.size() < 2048)
          line += (char)ch;
      }
      return false;
    }

    // Reads n bytes (n = SIZE_MAX: until the server closes) into sink.
    bool readBody(NetworkClient &c, size_t n, const std::function<bool(const uint8_t *, size_t)> &sink)
    {
      uint8_t buf[1024];
      uint32_t deadline = millis() + IDLE_TIMEOUT_MS;
      while (n > 0)
      {
        int avail = c.available();
        if (avail <= 0)
        {
          if (!c.connected())
            return n == SIZE_MAX;
          if ((int32_t)(deadline - millis()) <= 0)
            return false;
          delay(1);
          continue;
        }
        size_t want = std::min(n, std::min((size_t)avail, sizeof(buf)));
        int got = c.read(buf, want);
        if (got <= 0)
          continue;
        if (!sink(buf, (size_t)got))
          return false;
        if (n != SIZE_MAX)
          n -= (size_t)got;
        deadline = millis() + IDLE_TIMEOUT_MS;
      }
      return true;
    }

    // Returns the HTTP status, or < 0: -1 bad URL / no connection, -2 timeout or
    // broken answer, -3 the sink refused the data (storage full).
    int httpRequest(const NetJob &job, const std::function<bool(const uint8_t *, size_t)> &sink)
    {
      Url url;
      if (!parseUrl(job.url, url))
        return -1;
      NetworkClientSecure secure;
      NetworkClient plain;
      if (url.https)
        secure.setInsecure(); // TODO before production: pin the server's root CA (setCACert)
      NetworkClient &c = url.https ? static_cast<NetworkClient &>(secure) : plain;
      if (!c.connect(url.host.c_str(), url.port, 10000))
        return -1;

      bool post = job.kind == NetJob::Post;
      std::string head = std::string(post ? "POST " : "GET ") + url.path + " HTTP/1.1\r\nHost: " + url.host +
                         "\r\nUser-Agent: MusicBox-ESP32\r\nAccept-Encoding: identity\r\nConnection: close\r\n";
      if (post)
        head += "Content-Type: application/json\r\nContent-Length: " + std::to_string(job.body.size()) + "\r\n";
      head += "\r\n";
      c.write((const uint8_t *)head.data(), head.size());
      if (post)
        c.write((const uint8_t *)job.body.data(), job.body.size());

      std::string line;
      if (!readLine(c, line) || line.rfind("HTTP/1.", 0) != 0 || line.size() < 12)
      {
        c.stop();
        return -2;
      }
      int status = (int)parseNumber(line.c_str() + 9, 10);
      size_t length = SIZE_MAX;
      bool chunked = false;
      while (readLine(c, line) && !line.empty())
      {
        std::string lower = line;
        for (auto &ch : lower)
          if (ch >= 'A' && ch <= 'Z')
            ch = (char)(ch + 32);
        if (lower.rfind("content-length:", 0) == 0)
          length = parseNumber(line.c_str() + 15, 10);
        if (lower.rfind("transfer-encoding:", 0) == 0 && lower.find("chunked") != std::string::npos)
          chunked = true;
      }

      bool ok = true;
      if (chunked)
      {
        for (;;)
        {
          if (!readLine(c, line))
          {
            ok = false;
            break;
          }
          size_t size = parseNumber(line.c_str(), 16);
          if (size == 0)
            break;
          if (!readBody(c, size, sink) || !readLine(c, line))
          {
            ok = false;
            break;
          }
        }
      }
      else if (length != 0)
      {
        ok = readBody(c, length, sink);
      }
      c.stop();
      return ok ? status : -2;
    }

  } // namespace

  // Runs on the network task.
  void Esp32Hal::runNetJob()
  {
    NetResult r;
    if (job_.kind == NetJob::Post)
    {
      r.status = httpRequest(job_, [&](const uint8_t *d, size_t n)
                             {
      r.body.append((const char*)d, n);
      return r.body.size() < 512 * 1024; });
    }
    else
    {
      std::string tmp = job_.path + ".part";
      File f = media.open(tmp.c_str(), FILE_WRITE);
      uint32_t written = 0;
      if (!f)
      {
        r.status = -3;
      }
      else
      {
        bool is200 = false;
        r.status = httpRequest(job_, [&](const uint8_t *d, size_t n)
                               {
        is200 = true;
        bool ok = f.write(d, n) == n;
        written += ok ? n : 0;
        return ok; });
        (void)is200;
        f.close();
      }
      if (r.status == 200 && written > 0)
      {
        media.remove(job_.path.c_str());
        media.rename(tmp.c_str(), job_.path.c_str());
        r.bytes = written;
      }
      else
      {
        media.remove(tmp.c_str());
      }
    }
    result_ = std::move(r);
    netState_ = 2;
  }

  // ================================================================ Bluetooth

  void Esp32Hal::initBle()
  {
    NimBLEDevice::init(bleName_);
    NimBLEDevice::setMTU(247);
    // LE Secure Connections + bonding; the box has no screen or keypad (Just Works).
    NimBLEDevice::setSecurityAuth(true, false, true);
    NimBLEDevice::setSecurityIOCap(BLE_HS_IO_NO_INPUT_OUTPUT);
    NimBLEServer *server = NimBLEDevice::createServer();
    server->setCallbacks(new ServerCallbacks());
    server->advertiseOnDisconnect(true);
    NimBLEService *svc = server->createService(SERVICE_UUID);
    // identity and provision only over an encrypted link (BOX_API §2.1)
    identityChar = svc->createCharacteristic(IDENTITY_UUID, NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::READ_ENC);
    confirmChar = svc->createCharacteristic(CONFIRM_UUID, NIMBLE_PROPERTY::NOTIFY);
    wifiScanChar = svc->createCharacteristic(WIFI_SCAN_UUID, NIMBLE_PROPERTY::READ);
    NimBLECharacteristic *provision =
        svc->createCharacteristic(PROVISION_UUID, NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_ENC);
    statusChar = svc->createCharacteristic(STATUS_UUID, NIMBLE_PROPERTY::NOTIFY);
    provision->setCallbacks(new ProvisionCallbacks());
    identityChar->setValue(NOT_CONFIRMED);
    wifiScanChar->setValue("[]");
    // (NimBLE 2 starts the service with the server: no svc->start())
    bleReady_ = true;
  }

  void Esp32Hal::startWifiScan()
  {
    if (scanning_)
      return;
    scanning_ = WiFi.scanNetworks(true) == WIFI_SCAN_RUNNING;
  }

  void Esp32Hal::bleAdvertise(bool on, bool claimed)
  {
    if (on && !bleReady_)
      initBle();
    if (!bleReady_)
      return;
    NimBLEAdvertising *adv = NimBLEDevice::getAdvertising();
    if (!on)
    {
      adv->stop();
      log("[ble] advertising stopped");
      return;
    }
    lastClaimed_ = claimed;
    // The app scans for the service UUID; name goes in the scan response
    // (31 bytes per packet: flags 3 + 128-bit UUID 18 + manufacturer data 5).
    NimBLEAdvertisementData data;
    data.setFlags(BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP);
    data.setCompleteServices(NimBLEUUID(SERVICE_UUID));
    const uint8_t mfg[3] = {(uint8_t)(MANUFACTURER_ID & 0xFF), (uint8_t)(MANUFACTURER_ID >> 8), (uint8_t)(claimed ? 1 : 0)};
    data.setManufacturerData(mfg, sizeof(mfg));
    NimBLEAdvertisementData scan;
    scan.setName(bleName_);
    adv->setAdvertisementData(data);
    adv->setScanResponseData(scan);
    adv->start();
    startWifiScan();
    Serial.printf("[ble] advertising as “%s” (%s)\n", bleName_.c_str(), claimed ? "already in a family" : "new");
  }

  void Esp32Hal::bleSetIdentity(const std::string &json)
  {
    if (identityChar)
      identityChar->setValue(json.empty() ? std::string(NOT_CONFIRMED) : json);
  }

  void Esp32Hal::bleNotifyConfirm()
  {
    if (!confirmChar)
      return;
    uint8_t v = 0x01;
    confirmChar->setValue(&v, 1);
    confirmChar->notify();
  }

  void Esp32Hal::bleNotifyStatus(uint8_t code)
  {
    if (!statusChar)
      return;
    statusChar->setValue(&code, 1);
    statusChar->notify();
  }

  // Runs on the NimBLE task: chunks of (MTU - 3) bytes, 0x04 ends the message.
  void Esp32Hal::onProvisionChunk(const uint8_t *data, size_t len)
  {
    std::lock_guard<std::mutex> lock(provisionMutex);
    for (size_t i = 0; i < len; i++)
    {
      if (data[i] == END_OF_MESSAGE)
      {
        provisionDone = provisionRx;
        provisionReady = true;
        provisionRx.clear();
        return;
      }
      if (provisionRx.size() < MAX_PROVISION_BYTES)
        provisionRx += (char)data[i];
    }
  }

  bool Esp32Hal::blePollProvision(std::string &json)
  {
    std::lock_guard<std::mutex> lock(provisionMutex);
    if (!provisionReady)
      return false;
    json = provisionDone;
    provisionDone.clear();
    provisionReady = false;
    return true;
  }

  // ==================================================================== misc

  void Esp32Hal::log(const char *line) { Serial.println(line); }

  void Esp32Hal::restart() { ESP.restart(); }

} // namespace mb

#endif // ARDUINO_ARCH_ESP32
