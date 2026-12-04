// Music Box · ESP32 implementation of the hardware interface (src/core/hal.h)
//
//   buttons + LEDs     GPIO: three mood buttons, a red/green LED by each
//   knobs              two potentiometers on ADC1: volume and "how I feel"
//   NFC                RC522 reader on SPI (MFRC522 library)
//   speaker            internal DAC (GPIO26) -> analog amplifier; ESP8266Audio
//                      decodes MP3, AAC (.m4a through m4a_source), WAV, FLAC
//                      and Ogg Opus; dac_output.h feeds the DAC
//   clock              DS3231 RTC on I2C (ds3231.cpp): keeps the time with no
//                      power and no Internet; set from NTP and from the server
//   storage            internal flash (LittleFS) for the state and the audio
//   network            Wi-Fi station; HTTP(S) runs on its own FreeRTOS task
//   Bluetooth setup    NimBLE GATT service of BOX_API §2, only in pairing mode
#pragma once

#if defined(ARDUINO_ARCH_ESP32)

#include <atomic>
#include <string>

#include "../core/hal.h"

namespace mb
{

  struct BoardPins
  {
    int moodButton[3];
    int ledRed[3], ledGreen[3]; // a red/green LED above each button
    bool buttonsActiveHigh;     // true: external pull-down, pressed = HIGH (the TEDS circuit)
    int dacOut;                 // 25 or 26: to the amplifier's input
    int i2cSda, i2cScl;
    int rfidSs, rfidSck, rfidMiso, rfidMosi, rfidRst; // rfidSs = -1: no NFC reader
    int volumeKnob, feelingKnob;                      // ADC1 pins, -1 = not fitted
    int motor;                                        // the disk's motor (through a driver), -1 = none
    uint8_t motorSpeed;                               // 1..100 %: PWM duty while it spins
  };

  class Esp32Hal : public Hal
  {
  public:
    explicit Esp32Hal(const BoardPins &pins) : pins_(pins) {}
    void begin(const std::string &bleName);

    void loop() override;

    uint32_t ms() override;
    int64_t utcNow() override;
    void setUtc(int64_t utc) override;
    void setTimezone(const std::string &posixTz) override;

    bool buttonDown(int index) override;
    void setLed(int index, LedColor color) override;
    int volumeKnob() override;
    int feelingKnob() override;
    bool nfcPoll(std::string &uid) override;
    bool nfcLifted(std::string &uid) override;
    void setMotor(bool on) override { motorOn_ = on; }
    bool motorRunning() const { return motorDuty_ > 0; }

    bool audioPlay(const std::string &path, uint32_t durationHintMs) override;
    void audioPause(bool paused) override;
    void audioStop() override;
    bool audioBusy() override;
    void audioVolume(uint8_t percent) override;
    bool playSound(Sound s) override;

    bool removeFile(const std::string &path) override;
    bool fileExists(const std::string &path) override;
    uint64_t storageUsed() override;
    uint64_t storageTotal() override;
    bool loadState(std::string &json) override;
    bool saveState(const std::string &json) override;

    void wifiJoin(const std::string &ssid, const std::string &pass) override;
    WifiState wifiState() override;
    std::string wifiName() override;
    bool netSubmit(const NetJob &job) override;
    bool netPoll(NetResult &out) override;

    void bleAdvertise(bool on, bool claimed) override;
    void bleSetIdentity(const std::string &json) override;
    void bleNotifyConfirm() override;
    void bleNotifyStatus(uint8_t code) override;
    bool blePollProvision(std::string &json) override;

    void log(const char *line) override;
    void restart() override;

    // Used by the BLE callbacks and the network task (other FreeRTOS tasks).
    void onProvisionChunk(const uint8_t *data, size_t len);
    void runNetJob();

    bool rtcPresent() const { return rtcOk_; }
    bool nfcPresent() const { return nfcOk_; }

  private:
    BoardPins pins_;
    std::string bleName_;
    std::string tz_;
    bool rtcOk_ = false, nfcOk_ = false;
    bool ntpStarted_ = false;
    std::string ssid_;
    uint32_t joinStartedMs_ = 0;
    struct Knob
    {
      float filtered = -1;
      int last = -1;
    };
    Knob volume_, feeling_;
    int readKnob(int pin, Knob &k);
    uint32_t lastNfcPoll_ = 0;
    std::string onReader_;       // the tag lying on the reader now
    std::string placed_, lifted_; // events for nfcPoll / nfcLifted
    uint8_t nfcMisses_ = 0;
    void nfcService();
    bool motorOn_ = false;
    uint8_t motorDuty_ = 0;
    uint32_t motorStepAt_ = 0;
    void motorUpdate();
    bool bleReady_ = false;
    bool scanning_ = false;
    bool lastClaimed_ = false;

    NetJob job_;
    NetResult result_;
    std::atomic<int> netState_{0}; // 0 idle, 1 running, 2 done

    void initBle();
    void startWifiScan();
    void renderSounds();
  };

} // namespace mb

#endif // ARDUINO_ARCH_ESP32
