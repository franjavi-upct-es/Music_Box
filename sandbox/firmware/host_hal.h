// Music Box sandbox · simulated hardware for the firmware's box logic
//
// Implements src/core/hal.h on Linux so the ESP32 firmware's own BoxCore runs
// on the laptop against the real (local) server:
//   buttons     pressed through HTTP for a given time (the real debouncing and
//               gestures run on them)
//   LEDs        kept in memory, shown on the control page
//   speaker     "plays" for the message's duration_ms / PLAYBACK_SPEED, or for
//               real through AUDIO_PLAYER (e.g. "ffplay -nodisp -autoexit -loglevel quiet")
//   RTC         a file in DATA_DIR keeps the clock across restarts, like the
//               DS3231's coin cell; it can be set wrong on purpose
//   Wi-Fi       joins any network whose password has 8+ characters
//   network     libcurl on a worker thread. The device-sync address from the
//               app is rewritten to CLOUD_URL (the phone may see the server at
//               another address); audio downloads are fetched as the box logic
//               asks, exactly like on the ESP32
//   storage     DATA_DIR/media; STORAGE_TOTAL_BYTES sets its size (default
//               8 GiB; 1966080 is the ESP32's LittleFS partition)
#pragma once

#include <atomic>
#include <mutex>
#include <deque>
#include <string>
#include <thread>

#include "core/hal.h"

namespace mb {

struct HostOptions {
  std::string dataDir = "box-data";
  std::string cloudUrl = "http://127.0.0.1:54321";
  uint64_t storageTotal = 8ull * 1024 * 1024 * 1024;
  double playbackSpeed = 1.0;
  std::string audioPlayer;  // shell command; the file path is appended
  bool rtcLost = false;     // start as if the RTC battery were flat
};

class HostHal : public Hal {
 public:
  explicit HostHal(const HostOptions& o);
  ~HostHal() override;

  void loop() override;

  uint32_t ms() override;
  int64_t utcNow() override;
  void setUtc(int64_t utc) override;
  void setTimezone(const std::string& posixTz) override;

  bool buttonDown(int index) override;
  void setLed(int index, LedColor c) override { leds_[index] = c; }
  int volumeKnob() override { return knob_; }
  int feelingKnob() override { return feeling_; }
  bool nfcPoll(std::string& uid) override {
    if (taps_.empty()) return false;
    uid = taps_.front();
    taps_.pop_front();
    return true;
  }
  bool nfcLifted(std::string& uid) override {
    if (lifts_.empty()) return false;
    uid = lifts_.front();
    lifts_.pop_front();
    return true;
  }
  void setMotor(bool on) override {
    if (on != motor_) log(on ? "    [motor] spinning (GPIO25 PWM)" : "    [motor] stopped");
    motor_ = on;
  }

  bool audioPlay(const std::string& path, uint32_t durationHintMs) override;
  void audioPause(bool paused) override;
  void audioStop() override;
  bool audioBusy() override;
  void audioVolume(uint8_t percent) override { volume_ = percent; }
  bool playSound(Sound s) override;

  bool removeFile(const std::string& path) override;
  bool fileExists(const std::string& path) override;
  uint64_t storageUsed() override;
  uint64_t storageTotal() override { return opt_.storageTotal; }
  bool loadState(std::string& json) override;
  bool saveState(const std::string& json) override;

  void wifiJoin(const std::string& ssid, const std::string& pass) override;
  WifiState wifiState() override;
  std::string wifiName() override { return wifiState() == WifiState::Connected ? ssid_ : ""; }
  bool netSubmit(const NetJob& job) override;
  bool netPoll(NetResult& out) override;

  void bleAdvertise(bool on, bool claimed) override;
  void bleSetIdentity(const std::string&) override {}
  void bleNotifyConfirm() override;
  void bleNotifyStatus(uint8_t code) override;
  bool blePollProvision(std::string&) override { return false; }  // the HTTP handler calls the core

  void log(const char* line) override;
  void restart() override;

  // Simulator controls (HTTP).
  void press(int index, uint32_t forMs);
  void setKnob(int value) { knob_ = value; }
  void setFeeling(int value) { feeling_ = value; }
  // A disk / card put on the reader (whatever lay there is taken off first).
  void tapCard(const std::string& uid) {
    if (!onReader_.empty()) lifts_.push_back(onReader_);
    onReader_ = uid;
    taps_.push_back(uid);
  }
  bool liftCard() {
    if (onReader_.empty()) return false;
    lifts_.push_back(onReader_);
    onReader_.clear();
    return true;
  }
  bool motor() const { return motor_; }
  void setWifiUp(bool up) { wifiForcedDown_ = !up; }
  void shiftClock(int64_t seconds);  // like a wrong RTC; the next sync corrects it
  void rtcLoseBattery();             // next start: no time until NTP/server
  bool advertising() const { return advertising_; }
  LedColor led(int i) const { return leds_[i]; }
  uint8_t volume() const { return volume_; }
  std::string mediaPath(const std::string& path) const { return opt_.dataDir + "/media" + path; }
  const HostOptions& options() const { return opt_; }

 private:
  HostOptions opt_;
  int64_t clockOffsetMs_ = 0;  // box clock - real clock
  bool clockKnown_ = false;
  uint32_t pressUntil_[3] = {0, 0, 0};
  LedColor leds_[3] = {LedColor::Off, LedColor::Off, LedColor::Off};
  int knob_ = -1;
  int feeling_ = 50;  // POT2 in the middle: "quite"
  std::deque<std::string> taps_, lifts_;
  std::string onReader_;
  bool motor_ = false;
  uint8_t volume_ = 0;

  // audio
  bool playing_ = false, paused_ = false;
  uint32_t endsAt_ = 0, remaining_ = 0;
  int playerPid_ = 0;

  // wifi
  std::string ssid_;
  bool joinOk_ = false;
  uint32_t joinDoneAt_ = 0;
  bool joining_ = false;
  bool wifiForcedDown_ = false;

  bool advertising_ = false;

  // network worker
  std::thread worker_;
  std::mutex mutex_;
  NetJob job_;
  NetResult result_;
  std::atomic<int> netState_{0};  // 0 idle, 1 running, 2 done
  std::atomic<bool> quit_{false};

  void workerMain();
  std::string rewrite(const std::string& url) const;
  void saveRtc();
  void stopPlayer();
};

}  // namespace mb
