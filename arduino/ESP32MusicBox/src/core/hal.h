// Music Box · hardware abstraction
//
// Everything the box logic (box_core.cpp) needs from the outside world. The
// ESP32 build implements it with real drivers (src/esp32/esp32_hal.cpp); the
// sandbox builds the same logic on Linux with a simulated implementation
// (sandbox/firmware/host_hal.cpp), so the code that talks to the app and the
// server is the code that runs on the box.
//
// Rule: nothing here may block for long. Network work runs elsewhere (a
// FreeRTOS task on the ESP32, a thread on Linux) and is collected with netPoll.
#pragma once

#include <cstdint>
#include <string>

namespace mb
{

  // Short sounds the box makes. The ESP32 renders them to small WAV files on
  // first boot and plays them through the same speaker as the messages.
  enum class Sound : uint8_t
  {
    Boot,
    Mood1,      // mood button 1 (left)
    Mood2,      // mood button 2 (middle)
    Mood3,      // mood button 3 (right)
    NewMessage, // a family message is waiting
    Pairing,    // pairing mode started
    Confirm,    // pairing confirmed on the box
    Neutral,    // nothing to play (never a spoken error, BOX_API §4)
    Reminder,   // a routine is starting
    Count
  };

  enum class WifiState : uint8_t
  {
    Off,
    Joining,
    Connected,
    Failed
  };

  // Each mood button has a red/green LED: one colour at a time.
  enum class LedColor : uint8_t
  {
    Off,
    Red,
    Green
  };

  struct NetJob
  {
    enum Kind : uint8_t
    {
      Post,
      Download
    };
    Kind kind = Post;
    std::string url;
    std::string body; // Post: JSON body
    std::string path; // Download: destination file on the media storage
  };

  struct NetResult
  {
    int status = 0;     // HTTP status, or < 0 when the request never got an answer
    std::string body;   // Post: response body
    uint32_t bytes = 0; // Download: bytes written
  };

  class Hal
  {
  public:
    virtual ~Hal() = default;

    // Called once per main-loop turn, before the box logic.
    virtual void loop() {}

    // ----------------------------------------------------------------- time --
    virtual uint32_t ms() = 0;            // monotonic milliseconds
    virtual int64_t utcNow() = 0;         // Unix seconds; 0 when unknown
    virtual void setUtc(int64_t utc) = 0; // system clock AND the RTC chip
    virtual void setTimezone(const std::string &posixTz) = 0;

    // ----------------------------------------- buttons, LEDs, knobs, NFC --
    virtual bool buttonDown(int index) = 0;         // mood button 0..2, true = pressed
    virtual void setLed(int index, LedColor c) = 0; // red/green LED of mood button 0..2
    virtual int volumeKnob() = 0;                   // POT1: 0..100, or -1 if not fitted
    virtual int feelingKnob() = 0;                  // POT2: how strong the feeling is, 0..100, or -1
    virtual bool nfcPoll(std::string &uid) = 0;     // true once per card / disk placed: "04:A3:5B:1C"
    virtual bool nfcLifted(std::string &uid) = 0;   // true once when it is taken off the reader
    virtual void setMotor(bool on) = 0;             // the disk's motor: spins while the disk plays

    // ---------------------------------------------------------------- audio --
    // Plays a file from the media storage. durationHintMs is the length the
    // server reported (the simulator uses it; the ESP32 decodes the real file).
    virtual bool audioPlay(const std::string &path, uint32_t durationHintMs) = 0;
    virtual void audioPause(bool paused) = 0;
    virtual void audioStop() = 0;
    virtual bool audioBusy() = 0;                  // playing or paused
    virtual void audioVolume(uint8_t percent) = 0; // already capped by max_volume
    virtual bool playSound(Sound s) = 0;           // short sound; audioBusy() while it plays

    // -------------------------------------------------------------- storage --
    // Media storage (SD card, or the internal flash): messages and library audio.
    virtual bool removeFile(const std::string &path) = 0;
    virtual bool fileExists(const std::string &path) = 0;
    virtual uint64_t storageUsed() = 0;
    virtual uint64_t storageTotal() = 0;
    // The box's own state (settings, routines, queue...). Kept in internal flash.
    virtual bool loadState(std::string &json) = 0;
    virtual bool saveState(const std::string &json) = 0;

    // -------------------------------------------------------------- network --
    virtual void wifiJoin(const std::string &ssid, const std::string &pass) = 0;
    virtual WifiState wifiState() = 0;
    virtual std::string wifiName() = 0;
    virtual bool netSubmit(const NetJob &job) = 0; // false while another job runs
    virtual bool netPoll(NetResult &out) = 0;      // true once, when the job finished

    // ------------------------------------------------ Bluetooth setup (§2) --
    virtual void bleAdvertise(bool on, bool claimed) = 0;
    virtual void bleSetIdentity(const std::string &json) = 0; // "" = not readable yet
    virtual void bleNotifyConfirm() = 0;
    virtual void bleNotifyStatus(uint8_t code) = 0;
    virtual bool blePollProvision(std::string &json) = 0; // a complete provision write

    // ----------------------------------------------------------------- misc --
    virtual void log(const char *line) = 0;
    virtual void restart() = 0;
  };

} // namespace mb
