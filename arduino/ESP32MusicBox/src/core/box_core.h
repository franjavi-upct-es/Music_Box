// Music Box · box logic (portable C++, runs on the ESP32 and in the sandbox)
//
// Implements the box side of docs/BOX_API.md for this hardware:
//   §2  Bluetooth setup: pairing mode, physical confirmation, provisioning
//   §3  device-sync: events up; settings, routines, cards, messages and
//       library downloads down; server_time keeps the clock (and the RTC) right
//   §4  behaviour: family message > routine, quiet hours, max_volume, missed
//       routines (skip / play_late within 30 min), messages expire 24 h after
//       they are first played unless an NFC card plays them
//       family message > NFC card > routine
// plus what this box adds: three mood buttons (sad / neutral / happy), each
// with a red/green LED, and a "feeling" knob that says how strongly. Each
// press is reported to the server as a "mood" event with that intensity.
#pragma once

#include <map>
#include <set>
#include <string>
#include <vector>

#include "buttons.h"
#include "hal.h"

namespace mb
{

  // Provisioning status codes, BOX_API §2.4 (also what /ble/status reports).
  enum : uint8_t
  {
    PROV_NONE = 0,
    PROV_RECEIVING = 1,
    PROV_JOINING = 2,
    PROV_FIRST_SYNC = 3,
    PROV_DOWNLOADING = 4,
    PROV_READY = 5,
    PROV_BAD_PASSWORD = 0xE1,
    PROV_NO_INTERNET = 0xE2,
    PROV_REJECTED = 0xE3,
  };

  struct CoreConfig
  {
    const char *firmware = "esp32-1.0.0";
    const char *defaultTimezone = "CET-1CEST,M3.5.0,M10.5.0/3";          // POSIX TZ (Spain mainland)
    const char *moodNames[Buttons::COUNT] = {"sad", "neutral", "happy"}; // BT1, BT2, BT3
    // What each mood plays: a library category on the box (music, radio,
    // memories, wellbeing; "" = everything). The app's playlists aren't sent
    // to the box, its categories are.
    const char *moodPlaylists[Buttons::COUNT] = {"wellbeing", "radio", "music"};
    uint32_t syncIntervalMs = 60000;                                     // BOX_API §3.1: every 60 s
    uint32_t messageLifetimeS = 24 * 3600;                               // BOX_API §4: 24 h after first played
    uint32_t pairingMs = 5 * 60 * 1000;                                  // BOX_API §2.1: 5 minutes
    uint32_t moodWindowMs = 8000;                                        // after a mood press: time to turn the feeling knob
    uint32_t moodSettleMs = 2500;                                        // the knob still this long: the feeling is set
    bool autoPlayMessages = true;                                        // messages play the moment they reach the box
  };

  struct Settings
  {
    uint8_t maxVolume = 70;
    bool quietHours = true;
    uint16_t quietFrom = 22 * 60;
    uint16_t quietTo = 8 * 60;
    std::string playbackOrder = "in_order"; // in_order | shuffle | repeat
    bool messagesFirst = true;
  };

  struct Message
  {
    std::string id, title, sender, file, nfcCardId;
    uint32_t durationMs = 0;
    int64_t scheduledFor = 0; // UTC; 0 = play any time
    int64_t deliveredAt = 0;
    int64_t playedAt = 0; // UTC of the first play; 0 = not yet (or clock unknown)
    bool played = false;
    bool announced = false; // the "new message" sound already played
  };

  struct LibraryItem
  {
    std::string id, title, category, file;
    int64_t storedAt = 0;
  };

  struct Routine
  {
    std::string id, name, kind, ref, label; // kind: playlist | category | message
    uint16_t minuteOfDay = 0;               // box local time
    uint8_t weekdays = 0;                   // bit 0 = Monday ... bit 6 = Sunday
    uint16_t durationMin = 30;
    bool playLate = false; // missed_policy
    int64_t pausedUntil = 0;
  };

  struct Card
  {
    std::string id, uid, mode, contentKind, contentRef, label, category; // mode: direct | category
  };

  // One kind of thing to play: a message or a library item.
  enum class PlayKind : uint8_t
  {
    None,
    Sound,
    Message,
    Library
  };

  class BoxCore
  {
  public:
    BoxCore(Hal &hal, const CoreConfig &cfg, std::string serial, std::string claimCode);

    void begin();  // load the saved state, join Wi-Fi, start syncing
    void update(); // call as often as possible from the main loop

    // Gestures (from the buttons, or the simulator's HTTP shortcuts).
    void onShort(int button);  // a press of one mood button (any length)
    void onLong(int button);   // "stop" (serial console / simulator: the box has no hold gesture)
    void onCard(const std::string &uid);       // an NFC card / disk was placed on the box
    void onCardLifted(const std::string &uid); // ...and taken off again
    void startPairing();
    void factoryReset();

    // Tools for the simulator, the serial console and tests.
    void requestSync() { syncDueAt_ = hal_.ms(); }
    void provision(const std::string &json); // a complete provision write (BLE or simulator)
    bool playById(const std::string &kind, const std::string &id);
    void setTimezone(const std::string &tz);
    std::string stateJson(); // same shape as the sandbox's virtual box GET /state
    std::string identityJson() const;
    uint8_t provisionStatus() const { return provStatus_; }
    bool inPairing() const;
    bool pairingConfirmed() const { return pairingConfirmed_; }
    bool claimed() const { return !apiUrl_.empty(); }
    uint32_t syncCount() const { return syncCount_; }
    const std::string &serial() const { return serial_; }

    // Pure helpers, exposed for the unit tests.
    static int64_t parseIso(const char *s); // "2026-12-04T09:30:00.123+00:00" -> Unix seconds; 0 if bad
    static std::string formatIso(int64_t utc);
    static int64_t daysFromCivil(int y, unsigned m, unsigned d);

  private:
    struct QueueItem
    {
      PlayKind kind;
      std::string id;
    };
    struct Download
    {
      bool message;
      std::string id, url, title, sender, category, nfcCardId;
      uint32_t durationMs;
      int64_t scheduledFor;
      uint64_t sizeBytes = 0; // from the server; 0 = unknown
    };
    struct LocalClock
    {
      bool known;
      int minute;
      int weekday;
      int64_t day;
    };

    Hal &hal_;
    CoreConfig cfg_;
    std::string serial_, claimCode_;
    Buttons buttons_;

    // ------------------------------------------------- persisted state --
    std::string wifiSsid_, wifiPass_;
    std::string apiUrl_, secret_;
    std::string timezone_;
    Settings settings_;
    std::vector<Routine> routines_;
    std::vector<Card> cards_;
    std::string dialJson_ = "[]"; // kept as received (this box has no dial)
    std::vector<Message> messages_;
    std::vector<LibraryItem> library_;
    std::vector<std::string> queue_;            // events waiting for the server, as JSON
    std::map<std::string, int64_t> ranDay_;     // routine id -> local day number of its last run
    std::map<std::string, int64_t> knownSince_; // routine id -> UTC it first reached the box
    bool dirty_ = false;
    uint32_t lastSaveMs_ = 0;

    // ----------------------------------------------------------- RAM --
    uint32_t pairingUntil_ = 0;
    bool pairingConfirmed_ = false;
    uint8_t provStatus_ = PROV_NONE;
    uint32_t provStepAt_ = 0;
    std::string provSsid_, provPass_, provApiUrl_, provSecret_;
    bool provWaitingSync_ = false;
    uint32_t provReadyAt_ = 0;

    uint32_t wifiRetryAt_ = 0;
    uint32_t syncDueAt_ = 0;
    uint32_t backoffMs_ = 0;
    bool netBusy_ = false;
    bool netIsSync_ = false;
    size_t netSentEvents_ = 0;
    Download netDownload_{};
    std::vector<Download> downloads_;
    std::set<std::string> noRoom_; // downloads already reported as not fitting (log once)
    uint32_t syncCount_ = 0;
    int64_t lastSyncAtMs_ = 0; // UTC milliseconds, for /state
    bool lastSyncOk_ = false;
    std::string lastSyncError_;

    // What was playing when family messages cut in: it carries on after them.
    struct Parked
    {
      bool active = false;
      bool paused = false; // it was paused: it stays stopped until a press resumes it
      std::vector<QueueItem> items;
      bool loops = false;
      std::string routine, card;
    };

    PlayKind playing_ = PlayKind::None;
    std::string playingId_;
    bool paused_ = false;
    std::vector<QueueItem> playlist_;
    bool playlistLoops_ = false;
    Parked parked_;
    int stoppedBy_ = -1;    // the mood button that stopped the music: it resumes it; another button changes it
    int moodPlaylist_ = -1; // the mood whose playlist plays, -1 none
    std::string routineActive_;
    uint32_t routineEndsAt_ = 0;
    std::string routinePending_;
    uint32_t lastRoutineCheck_ = 0;
    uint32_t lastExpiryCheck_ = 0;
    uint8_t lastVolume_ = 255;

    // mood being recorded: the button, then the knob says how strongly
    int moodButton_ = -1;
    uint32_t moodWindowEnds_ = 0;
    uint32_t moodKnobMovedAt_ = 0;
    int moodKnobAtPress_ = -1;
    int moodIntensity_ = -1;
    int64_t moodPressedAt_ = 0;
    uint32_t moodSentFlashUntil_ = 0;
    int moodSentButton_ = -1;
    int moodLedShown_ = -1;      // what the mood LED shows (button * 2 + flashing), -1 nothing
    uint32_t moodLedFrom_ = 0;   // since when: neutral starts green, then red
    int lastMood_ = -1;
    int lastMoodIntensity_ = -1;
    int64_t lastMoodAt_ = 0;
    LedColor leds_[Buttons::COUNT] = {LedColor::Off, LedColor::Off, LedColor::Off};

    std::string cardPending_; // a card placed while a family message played
    std::string cardPlaying_; // the card whose content plays
    std::string diskOnReader_; // the tag lying on the reader now
    bool motorOn_ = false;     // the disk's motor
    void motorUpdate();
    std::string lastCardUid_;
    uint32_t lastSyncOkMs_ = 0;
    int waitingCount_ = 0; // due, unplayed messages (refreshed every second)
    bool advertising_ = false;
    bool wifiWasUp_ = false;

    std::vector<std::string> log_;
    std::vector<int64_t> logAt_;

    // ----------------------------------------------------- internals --
    void say(const std::string &text);
    void queueEvent(const std::string &json);
    void markDirty() { dirty_ = true; }
    void load();
    void save();

    bool timeKnown() { return hal_.utcNow() > 1700000000; }
    LocalClock localClock(int64_t utc);
    bool inQuietHours();

    void provisionUpdate();
    void setProvStatus(uint8_t code);
    void wifiUpdate();
    void netUpdate();
    void startSync();
    void onSyncResult(const NetResult &r);
    bool applySync(const std::string &body);
    static bool removedOnServer(const std::string &body); // device-sync's own 401 answer
    bool fits(const Download &d);                         // room on the storage for it?
    std::string onApiOrigin(const std::string &url) const; // a signed URL on the address device-sync answered at
    void onDownloadResult(const NetResult &r);

    void buttonsUpdate();
    void startMood(int button);
    void moodUpdate();
    void sendMood();
    LedColor moodColor(int button, uint32_t shownForMs) const;
    bool pressIsMood() const;
    int heldMoodButton() const;
    void ledsUpdate();

    int dueUnplayedCount();
    bool startMessages(bool unplayedOnly);
    bool playItem(const QueueItem &item);
    bool playNext();
    void onPlaybackFinished();
    void stopPlayback();
    bool musicStopped() const; // paused by a press (or parked paused): a press resumes or changes it
    void resumeMusic();
    bool playMood(int button);
    void park();
    bool restoreParked();
    void playMessagesNow();
    bool busyWithContent() const { return playing_ == PlayKind::Message || playing_ == PlayKind::Library; }
    void sound(Sound s);
    void volumeUpdate();

    void routinesUpdate();
    void startRoutine(const Routine &r);
    const Routine *findRoutine(const std::string &id) const;
    std::vector<QueueItem> routineContent(const Routine &r);
    std::vector<QueueItem> cardContent(const Card &c);
    std::vector<QueueItem> libraryItems(const std::string &category);
    const Card *findCard(const std::string &uid) const;
    void startCard(const Card &c);

    void messagesUpdate();
    bool cardPlays(const Message &m) const;
    Message *findMessage(const std::string &id);
    LibraryItem *findLibrary(const std::string &id);
  };

} // namespace mb
