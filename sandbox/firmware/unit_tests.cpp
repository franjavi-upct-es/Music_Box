// Music Box sandbox · unit tests of the firmware's box logic (src/core)
//
// The same BoxCore that runs on the ESP32, driven by a fake board (FakeHal)
// and a fake device-sync server (FakeCloud) on a simulated clock, so hours of
// routines, power cuts and message expiry run in milliseconds.
//
//   make test
#define ARDUINOJSON_ENABLE_STD_STRING 1
#include <ArduinoJson.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <deque>
#include <functional>
#include <set>
#include <string>
#include <vector>

#include "core/box_core.h"
#include "core/buttons.h"

using namespace mb;

// ------------------------------------------------------------ tiny harness --
static int failures = 0, checks = 0;
static const char* currentTest = "";
#define CHECK(cond)                                                                  \
  do {                                                                               \
    checks++;                                                                        \
    if (!(cond)) {                                                                   \
      failures++;                                                                    \
      std::printf("  FAIL [%s] %s:%d: %s\n", currentTest, __FILE__, __LINE__, #cond); \
    }                                                                                \
  } while (0)
#define CHECK_EQ(a, b)                                                                                    \
  do {                                                                                                    \
    checks++;                                                                                             \
    auto va = (a);                                                                                        \
    auto vb = (b);                                                                                        \
    if (!(va == vb)) {                                                                                    \
      failures++;                                                                                         \
      std::printf("  FAIL [%s] %s:%d: %s == %s (got %s, want %s)\n", currentTest, __FILE__, __LINE__, #a, \
                  #b, show(va).c_str(), show(vb).c_str());                                                \
    }                                                                                                     \
  } while (0)
static std::string show(const std::string& s) { return "\"" + s + "\""; }
template <typename T>
static std::string show(T v) { return std::to_string(v); }

static int64_t iso(const char* s) { return BoxCore::parseIso(s); }

// ------------------------------------------------------------ fake board --
struct FakeHal : Hal {
  uint32_t now = 1000;
  // The box's clock (RTC) and the world's real clock can differ.
  bool clockKnown = true;
  int64_t boxBase = 0, realBase = 0;
  uint32_t boxMs = 0;

  bool raw[3] = {false, false, false};
  LedColor leds[3] = {LedColor::Off, LedColor::Off, LedColor::Off};
  int volKnob = -1, feelKnob = 50;
  std::deque<std::string> taps, lifts;
  bool motor = false;
  int motorChanges = 0;

  std::string playing;  // "" idle, "sound:N", or a file path
  bool paused = false;
  std::vector<std::string> played;
  uint8_t volume = 0;

  std::set<std::string> files;
  std::string state;

  std::string ssid;
  WifiState wifi = WifiState::Off;
  bool wifiUp = true;

  bool netBusy = false;
  NetJob job;
  std::function<NetResult(const NetJob&)> server;
  int netJobs = 0;

  bool advertising = false;
  int confirms = 0;
  std::vector<int> statuses;

  int64_t realUtc() const { return realBase + now / 1000; }
  void setReal(int64_t utc) { realBase = utc - now / 1000; setUtc(utc); }

  void loop() override {}
  uint32_t ms() override { return now; }
  int64_t utcNow() override { return clockKnown ? boxBase + (int64_t)((now - boxMs) / 1000) : 0; }
  void setUtc(int64_t utc) override { boxBase = utc; boxMs = now; clockKnown = true; }
  void setTimezone(const std::string& tz) override { setenv("TZ", tz.c_str(), 1); tzset(); }

  bool buttonDown(int i) override { return raw[i]; }
  void setLed(int i, LedColor c) override { leds[i] = c; }
  int volumeKnob() override { return volKnob; }
  int feelingKnob() override { return feelKnob; }
  bool nfcPoll(std::string& uid) override {
    if (taps.empty()) return false;
    uid = taps.front();
    taps.pop_front();
    return true;
  }
  bool nfcLifted(std::string& uid) override {
    if (lifts.empty()) return false;
    uid = lifts.front();
    lifts.pop_front();
    return true;
  }
  void setMotor(bool on) override { motorChanges += on != motor; motor = on; }

  bool audioPlay(const std::string& path, uint32_t) override {
    if (!files.count(path)) return false;
    playing = path; paused = false; played.push_back(path);
    return true;
  }
  void audioPause(bool p) override { paused = p; }
  void audioStop() override { playing.clear(); paused = false; }
  bool audioBusy() override { return !playing.empty(); }
  void audioVolume(uint8_t v) override { volume = v; }
  bool playSound(Sound s) override {
    playing = "sound:" + std::to_string((int)s); paused = false; played.push_back(playing);
    return true;
  }

  bool removeFile(const std::string& p) override { return files.erase(p) > 0; }
  bool fileExists(const std::string& p) override { return files.count(p) > 0; }
  uint64_t fileBytes = 100000, totalBytes = 2000000;  // each stored file counts as fileBytes
  uint64_t storageUsed() override { return files.size() * fileBytes; }
  uint64_t storageTotal() override { return totalBytes; }
  bool loadState(std::string& j) override { j = state; return true; }
  bool saveState(const std::string& j) override { state = j; return true; }

  void wifiJoin(const std::string& s, const std::string& pass) override {
    ssid = s;
    wifi = pass == "wrong-password" ? WifiState::Failed : wifiUp ? WifiState::Connected : WifiState::Failed;
  }
  WifiState wifiState() override { return wifi; }
  std::string wifiName() override { return wifi == WifiState::Connected ? ssid : ""; }
  bool netSubmit(const NetJob& j) override {
    if (netBusy) return false;
    job = j; netBusy = true; netJobs++;
    return true;
  }
  bool netPoll(NetResult& out) override {
    if (!netBusy || !server) return false;
    out = server(job);
    if (job.kind == NetJob::Download && out.status == 200) files.insert(job.path);
    netBusy = false;
    return true;
  }

  void bleAdvertise(bool on, bool) override { advertising = on; }
  void bleSetIdentity(const std::string&) override {}
  void bleNotifyConfirm() override { confirms++; }
  void bleNotifyStatus(uint8_t code) override { statuses.push_back(code); }
  bool blePollProvision(std::string&) override { return false; }

  void log(const char* line) override { if (getenv("VERBOSE")) std::printf("    %s\n", line); }
  void restart() override {}

  bool playingSound() const { return playing.rfind("sound:", 0) == 0; }
  bool playingSound(Sound s) const { return playing == "sound:" + std::to_string((int)s); }
};

// ---------------------------------------------------- fake device-sync API --
// Speaks BOX_API §3: answers each POST with what the app put on the server
// and keeps every event the box reported.
struct FakeCloud {
  FakeHal& hal;
  std::string secret = "s3cret";
  int forceStatus = 0;  // e.g. 401 or 500
  std::string forceBody;  // the body sent with forceStatus
  JsonDocument settings, routines, cards, messages, downloads;
  std::vector<JsonDocument> events;
  int syncs = 0;
  int downloadsServed = 0;
  std::vector<std::string> downloadUrls;
  // "keep": what the box may hold (sent only when sendKeep is set).
  bool sendKeep = false;
  std::vector<std::string> keepMessages, keepAudio;

  explicit FakeCloud(FakeHal& h) : hal(h) {
    settings["max_volume"] = 70;
    settings["quiet_hours"] = true;
    settings["quiet_from"] = 1320;
    settings["quiet_to"] = 480;
    settings["playback_order"] = "in_order";
    settings["messages_first"] = true;
    routines.to<JsonArray>();
    cards.to<JsonArray>();
    messages.to<JsonArray>();
    downloads.to<JsonArray>();
    h.server = [this](const NetJob& j) { return handle(j); };
  }

  NetResult handle(const NetJob& j) {
    NetResult r;
    if (j.kind == NetJob::Download) {
      downloadsServed++;
      downloadUrls.push_back(j.url);
      r.status = 200;
      r.bytes = 4096;
      return r;
    }
    syncs++;
    JsonDocument in;
    deserializeJson(in, j.body);
    if (forceStatus) { r.status = forceStatus; r.body = forceBody; return r; }
    if (std::string(in["secret"] | "") != secret) {
      r.status = 401;
      r.body = R"({"error":"invalid_device_credentials"})";
      return r;
    }
    for (JsonObject e : in["events"].as<JsonArray>()) {
      JsonDocument copy;
      copy.set(e);
      events.push_back(copy);
      std::string type = e["type"] | "";
      if (type == "message_delivered") {  // the server stops sending it
        JsonArray ms = messages.as<JsonArray>();
        for (size_t i = 0; i < ms.size(); i++)
          if (std::string(ms[i]["id"] | "") == std::string(e["message_id"] | "")) { ms.remove(i); break; }
      }
      if (type == "audio_stored") {
        JsonArray ds = downloads.as<JsonArray>();
        for (size_t i = 0; i < ds.size(); i++)
          if (std::string(ds[i]["audio_id"] | "") == std::string(e["audio_id"] | "")) { ds.remove(i); break; }
      }
    }
    JsonDocument out;
    out["server_time"] = BoxCore::formatIso(hal.realUtc());
    out["settings"] = settings;
    out["routines"] = routines;
    out["cards"] = cards;
    out["messages"] = messages;
    out["downloads"] = downloads;
    out["dial"].to<JsonArray>();
    if (sendKeep) {
      JsonArray km = out["keep"]["messages"].to<JsonArray>();
      for (auto& id : keepMessages) km.add(id);
      JsonArray ka = out["keep"]["audio"].to<JsonArray>();
      for (auto& id : keepAudio) ka.add(id);
    }
    r.status = 200;
    serializeJson(out, r.body);
    return r;
  }

  int count(const char* type) const {
    int n = 0;
    for (auto& e : events) n += std::string(e["type"] | "") == type;
    return n;
  }
  const JsonDocument* last(const char* type) const {
    for (auto it = events.rbegin(); it != events.rend(); ++it)
      if (std::string((*it)["type"] | "") == type) return &*it;
    return nullptr;
  }

  void addMessage(const char* id, const char* title, const char* scheduledFor = nullptr, const char* nfcCard = nullptr,
                  uint64_t sizeBytes = 0) {
    JsonObject m = messages.as<JsonArray>().add<JsonObject>();
    if (sizeBytes) m["size_bytes"] = sizeBytes;
    m["id"] = id;
    m["title"] = title;
    m["sender_name"] = "Ana";
    m["duration_ms"] = 4000;
    m["audio_url"] = std::string("https://cloud.test/storage/v1/object/sign/messages/") + id + ".m4a?token=abc";
    if (scheduledFor) m["scheduled_for"] = scheduledFor;
    if (nfcCard) m["nfc_card_id"] = nfcCard;
  }
  void addDownload(const char* id, const char* title, const char* category, uint64_t sizeBytes = 0) {
    JsonObject a = downloads.as<JsonArray>().add<JsonObject>();
    if (sizeBytes) a["size_bytes"] = sizeBytes;
    a["audio_id"] = id;
    a["title"] = title;
    a["category"] = category;
    a["audio_url"] = std::string("https://cloud.test/storage/") + id + ".mp3?token=x";
  }
  JsonObject addRoutine(const char* id, const char* kind, const char* label, int minute, std::vector<int> weekdays,
                        const char* policy = "skip", int durationMin = 30) {
    JsonObject r = routines.as<JsonArray>().add<JsonObject>();
    r["id"] = id;
    r["name"] = std::string("Routine ") + id;
    r["content_kind"] = kind;
    r["content_label"] = label;
    r["minute_of_day"] = minute;
    JsonArray wd = r["weekdays"].to<JsonArray>();
    for (int d : weekdays) wd.add(d);
    r["duration_min"] = durationMin;
    r["missed_policy"] = policy;
    return r;
  }
  void addCard(const char* id, const char* uid, const char* mode, const char* kind, const char* label,
               const char* category = nullptr) {
    JsonObject c = cards.as<JsonArray>().add<JsonObject>();
    c["id"] = id;
    c["uid"] = uid;
    c["mode"] = mode;
    c["content_kind"] = kind;
    c["content_label"] = label;
    if (category) c["category"] = category;
  }
};

// ------------------------------------------------------------- the rig --
// A box already set up: Wi-Fi + cloud credentials in its saved state.
struct Rig {
  FakeHal hal;
  FakeCloud cloud{hal};
  CoreConfig cfg;
  BoxCore* box = nullptr;

  // Friday 4 Dec 2026, 10:00 UTC; the box runs on UTC unless a test says otherwise.
  explicit Rig(const char* startUtc = "2026-12-04T10:00:00Z", bool linked = true, const char* tz = "UTC0") {
    hal.setReal(iso(startUtc));
    cfg.syncIntervalMs = 60000;
    cfg.messageLifetimeS = 120;
    cfg.defaultTimezone = tz;
    if (linked) {
      JsonDocument s;
      s["wifi"]["ssid"] = "Casa";
      s["wifi"]["pass"] = "password1";
      s["cloud"]["api_url"] = "https://cloud.test/functions/v1/device-sync";
      s["cloud"]["secret"] = "s3cret";
      s["tz"] = tz;
      serializeJson(s, hal.state);
    }
  }
  ~Rig() { delete box; }

  void start() {
    delete box;
    box = new BoxCore(hal, cfg, "MB-TEST", "CLAIM-TEST");
    box->begin();
    run(50);
  }
  // Power cut: the RTC keeps counting, nothing runs, then the box boots again.
  void powerOff(uint32_t seconds) {
    run(2500);  // the box saves its state at most every 2 s
    delete box;
    box = nullptr;
    hal.playing.clear();
    hal.wifi = WifiState::Off;
    hal.netBusy = false;
    hal.now += seconds * 1000;
    start();
  }
  void run(uint32_t ms) {
    for (uint32_t t = 0; t < ms; t += 10) {
      hal.now += 10;
      if (box) box->update();
    }
  }
  void sync() {
    box->requestSync();
    run(100);
  }
  void endAudio() {
    hal.playing.clear();
    run(30);
  }
  void endSounds() {
    for (int i = 0; i < 5 && hal.playingSound(); i++) endAudio();
  }
  void press(int i, uint32_t holdMs = 150) {
    hal.raw[i] = true;
    run(holdMs);
    hal.raw[i] = false;
    run(100);
  }
  JsonDocument state() {
    JsonDocument d;
    deserializeJson(d, box->stateJson());
    return d;
  }
  // Runs until the box's local clock reads hh:mm (at most a day).
  void runUntilLocal(int minute) {
    for (int i = 0; i < 1440 * 60 && state()["clock"]["local_minute"].as<int>() != minute; i++) run(1000);
  }
};

static int64_t localMinuteNow(Rig& r) { return r.state()["clock"]["local_minute"].as<int>(); }

// ================================================================= tests ==

static void testIso() {
  currentTest = "iso dates";
  CHECK_EQ(BoxCore::daysFromCivil(1970, 1, 1), (int64_t)0);
  CHECK_EQ(iso("2026-12-04T09:30:00Z"), (int64_t)1796376600);
  CHECK_EQ(iso("2026-12-04T09:30:00.123456+00:00"), (int64_t)1796376600);
  CHECK_EQ(iso("2026-12-04T10:30:00+01:00"), (int64_t)1796376600);
  CHECK_EQ(iso("2026-12-04 09:30:00"), (int64_t)1796376600);  // Postgres text form
  CHECK_EQ(iso("not a date"), (int64_t)0);
  CHECK_EQ(iso(""), (int64_t)0);
  CHECK_EQ(BoxCore::formatIso(1796376600), std::string("2026-12-04T09:30:00Z"));
  CHECK_EQ(BoxCore::formatIso(iso("2028-02-29T23:59:59Z")), std::string("2028-02-29T23:59:59Z"));
}

static void testButtons() {
  currentTest = "button gestures";
  Buttons b;
  bool raw[3] = {false, false, false};
  uint32_t t = 0;
  auto feed = [&](uint32_t ms) {
    std::vector<Buttons::Gesture> out;
    for (uint32_t i = 0; i < ms; i += 10) {
      t += 10;
      Buttons::Gesture g = b.update(raw, t);
      if (g.kind != Buttons::Kind::None) out.push_back(g);
    }
    return out;
  };
  raw[1] = true;
  CHECK(feed(200).empty());  // nothing while held
  raw[1] = false;
  auto g = feed(100);
  CHECK(g.size() == 1 && g[0].kind == Buttons::Kind::Press && g[0].button == 1);

  raw[0] = true;  // a 10 ms bounce is ignored
  feed(10);
  raw[0] = false;
  CHECK(feed(100).empty());

  raw[2] = true;  // no specific duration: a 5 s press is still one press
  CHECK(feed(5000).empty());
  raw[2] = false;
  g = feed(100);
  CHECK(g.size() == 1 && g[0].kind == Buttons::Kind::Press && g[0].button == 2);

  raw[0] = raw[2] = true;  // BT1 + BT3: pairing
  g = feed(3100);
  CHECK(g.size() == 1 && g[0].kind == Buttons::Kind::PairCombo);
  raw[0] = raw[2] = false;
  CHECK(feed(100).empty());  // the combo never also records a mood

  raw[0] = raw[1] = raw[2] = true;
  g = feed(10100);
  bool reset = false;
  for (auto& x : g) reset |= x.kind == Buttons::Kind::ResetCombo;
  CHECK(reset);
  raw[0] = raw[1] = raw[2] = false;
  CHECK(feed(100).empty());
}

static void testProvisioning() {
  currentTest = "Bluetooth setup";
  Rig r("2026-12-04T10:00:00Z", false);
  r.start();
  CHECK(!r.box->claimed());
  r.hal.raw[0] = r.hal.raw[2] = true;  // hold BT1 + BT3
  r.run(3200);
  r.hal.raw[0] = r.hal.raw[2] = false;
  r.run(100);
  CHECK(r.box->inPairing());
  CHECK(r.hal.advertising);
  CHECK(r.hal.leds[0] == LedColor::Red || r.hal.leds[1] == LedColor::Red || r.hal.leds[2] == LedColor::Red);

  r.box->provision(R"({"ssid":"Casa","password":"password1","api_url":"https://cloud.test/f","secret":"s3cret"})");
  CHECK(!r.box->claimed());  // ignored: nobody confirmed on the box
  r.press(1);
  CHECK(r.box->pairingConfirmed());
  CHECK_EQ(r.hal.confirms, 1);
  CHECK(r.state()["mood_recording"].isNull());  // the confirming press is not a mood

  r.hal.statuses.clear();
  r.box->provision(R"({"serial":"MB-TEST","ssid":"Casa","password":"password1","api_url":"https://cloud.test/f","secret":"s3cret"})");
  r.run(2000);
  std::vector<int> want = {1, 2, 3, 4, 5};
  CHECK(r.hal.statuses == want);
  CHECK(r.box->claimed());
  CHECK(r.cloud.syncs >= 1);
  r.run(3500);
  CHECK(!r.box->inPairing());
  CHECK(!r.hal.advertising);

  currentTest = "Bluetooth setup: wrong password";
  Rig w("2026-12-04T10:00:00Z", false);
  w.start();
  w.box->startPairing();
  w.press(0);
  w.box->provision(R"({"ssid":"Casa","password":"wrong-password","api_url":"https://cloud.test/f","secret":"s3cret"})");
  w.run(1000);
  CHECK(!w.hal.statuses.empty() && w.hal.statuses.back() == PROV_BAD_PASSWORD);
  CHECK(!w.box->claimed());

  currentTest = "Bluetooth setup: another box's details";
  Rig o("2026-12-04T10:00:00Z", false);
  o.start();
  o.box->startPairing();
  o.press(0);
  o.box->provision(R"({"serial":"MB-OTHER","ssid":"Casa","password":"password1","api_url":"u","secret":"s"})");
  o.run(500);
  CHECK(!o.hal.statuses.empty() && o.hal.statuses.back() == PROV_REJECTED);

  currentTest = "Bluetooth setup: server refuses the secret";
  Rig x("2026-12-04T10:00:00Z", false);
  x.start();
  x.box->startPairing();
  x.press(0);
  x.box->provision(R"({"ssid":"Casa","password":"password1","api_url":"https://cloud.test/f","secret":"bad"})");
  x.run(2000);
  CHECK(!x.hal.statuses.empty() && x.hal.statuses.back() == PROV_REJECTED);
  CHECK(!x.box->claimed());
}

static void testClockAndSync() {
  currentTest = "clock from server_time";
  Rig r;
  r.hal.setUtc(r.hal.realUtc() - 3600);  // the RTC is an hour behind
  r.start();
  r.run(500);
  CHECK(std::llabs(r.hal.utcNow() - r.hal.realUtc()) <= 2);

  currentTest = "clock unknown until the server answers";
  Rig u;
  u.hal.clockKnown = false;
  u.start();
  u.run(500);
  CHECK(u.hal.clockKnown);
  CHECK(std::llabs(u.hal.utcNow() - u.hal.realUtc()) <= 2);

  currentTest = "heartbeat every sync";
  Rig h;
  h.start();
  int before = h.cloud.count("heartbeat");
  h.run(61000);
  CHECK(h.cloud.count("heartbeat") > before);
  const JsonDocument* hb = h.cloud.last("heartbeat");
  CHECK(hb && std::string((*hb)["software_version"] | "") == "esp32-1.0.0");
  CHECK(hb && std::string((*hb)["wifi_name"] | "") == "Casa");

  currentTest = "server errors: backoff";
  Rig b;
  b.cloud.forceStatus = 500;
  b.start();
  int jobs = b.hal.netJobs;
  b.run(4000);
  CHECK_EQ(b.hal.netJobs, jobs);  // 5 s before the first retry
  b.run(1500);
  CHECK_EQ(b.hal.netJobs, jobs + 1);
  b.run(9000);
  CHECK_EQ(b.hal.netJobs, jobs + 1);  // then 10 s
  b.run(1500);
  CHECK_EQ(b.hal.netJobs, jobs + 2);
  CHECK(b.box->claimed());  // a 500 doesn't unlink the box

  currentTest = "401 from device-sync: back to pairing";
  Rig k;
  k.start();
  k.cloud.secret = "rotated";
  k.sync();
  CHECK(!k.box->claimed());
  CHECK(k.box->inPairing());

  currentTest = "401 from the gateway (not device-sync): the link is kept";
  Rig g;
  g.start();
  g.cloud.forceStatus = 401;
  g.cloud.forceBody = R"({"code":"UNAUTHORIZED_NO_AUTH_HEADER","message":"Missing authorization header"})";
  g.sync();
  CHECK(g.box->claimed());
  CHECK(!g.box->inPairing());
  CHECK(std::string(g.state()["last_sync"]["error"] | "").find("gateway") != std::string::npos);
  g.cloud.forceStatus = 0;  // fixed on the server: the box carries on by itself
  int beats = g.cloud.count("heartbeat");
  g.run(6000);  // first retry after 5 s
  CHECK(g.cloud.count("heartbeat") > beats);
  CHECK(g.box->claimed());

  currentTest = "settings: never above max_volume";
  Rig v;
  v.cloud.settings["max_volume"] = 60;
  v.start();
  v.run(200);
  CHECK_EQ((int)v.hal.volume, 60);  // no knob fitted: max_volume
  v.hal.volKnob = 100;
  v.run(50);
  CHECK_EQ((int)v.hal.volume, 60);
  v.hal.volKnob = 50;
  v.run(50);
  CHECK_EQ((int)v.hal.volume, 30);
  v.hal.volKnob = 0;
  v.run(50);
  CHECK_EQ((int)v.hal.volume, 0);
}

static void testMoods() {
  currentTest = "mood with the feeling knob";
  Rig r;
  r.start();
  r.run(500);
  r.endSounds();
  r.hal.feelKnob = 50;
  r.hal.raw[0] = true;  // BT1: sad
  r.run(60);
  CHECK(r.hal.leds[0] == LedColor::Red);  // lit as soon as it is pressed
  r.hal.raw[0] = false;
  r.run(100);
  CHECK(r.hal.playingSound(Sound::Mood1));
  CHECK(!r.state()["mood_recording"].isNull());
  r.run(800);
  CHECK(r.hal.leds[0] == LedColor::Red);  // only the LED above BT1
  CHECK(r.hal.leds[1] == LedColor::Off && r.hal.leds[2] == LedColor::Off);
  r.hal.feelKnob = 90;  // "very"
  r.run(500);
  CHECK(r.hal.leds[0] == LedColor::Red);
  CHECK(r.hal.leds[1] == LedColor::Off && r.hal.leds[2] == LedColor::Off);
  CHECK_EQ(r.cloud.count("mood"), 0);  // still deciding
  r.run(2600);                         // the knob rests 2.5 s: sent
  bool blinked = false, othersOff = true;
  for (int i = 0; i < 10; i++) {  // the LED blinks to say it was sent
    r.run(100);
    blinked |= r.hal.leds[0] == LedColor::Off;
    othersOff &= r.hal.leds[1] == LedColor::Off && r.hal.leds[2] == LedColor::Off;
  }
  CHECK(blinked);
  CHECK(othersOff);
  CHECK_EQ(r.cloud.count("mood"), 1);
  const JsonDocument* m = r.cloud.last("mood");
  CHECK(m && std::string((*m)["mood"] | "") == "sad");
  CHECK(m && (*m)["button"].as<int>() == 1);
  CHECK(m && (*m)["intensity"].as<int>() == 90);
  CHECK(m && (*m)["level"].as<int>() == 3);
  CHECK(m && iso((*m)["at"] | "") > 0);

  currentTest = "mood: every press is one mood";
  r.endSounds();
  r.hal.feelKnob = 20;
  r.press(2);  // BT3: happy
  CHECK(r.hal.leds[2] == LedColor::Green);
  CHECK(r.hal.leds[0] == LedColor::Off && r.hal.leds[1] == LedColor::Off);
  r.press(2);  // again: the first is sent, the second is recorded too
  r.run(200);
  CHECK_EQ(r.cloud.count("mood"), 2);
  m = r.cloud.last("mood");
  CHECK(m && std::string((*m)["mood"] | "") == "happy" && (*m)["level"].as<int>() == 1);
  r.run(8500);
  r.run(200);
  CHECK_EQ(r.cloud.count("mood"), 3);
  CHECK(std::string((*r.cloud.last("mood"))["mood"] | "") == "happy");

  currentTest = "mood: neutral is green, then red";
  r.run(2000);
  r.endSounds();
  r.hal.raw[1] = true;
  r.run(40);
  CHECK(r.hal.leds[1] == LedColor::Green);  // first green
  r.run(300);
  CHECK(r.hal.leds[1] == LedColor::Red);    // then red
  r.run(300);
  CHECK(r.hal.leds[1] == LedColor::Green);
  CHECK(r.hal.leds[0] == LedColor::Off && r.hal.leds[2] == LedColor::Off);
  r.hal.raw[1] = false;
  r.run(100);
  r.run(9000);
  CHECK_EQ(r.cloud.count("mood"), 4);
  CHECK(std::string((*r.cloud.last("mood"))["mood"] | "") == "neutral");

  currentTest = "mood: another button";
  r.endSounds();
  r.press(1);  // neutral...
  r.press(0);  // ...and sad: neutral is sent, sad starts
  r.run(200);
  CHECK_EQ(r.cloud.count("mood"), 5);
  CHECK(std::string((*r.cloud.last("mood"))["mood"] | "") == "neutral");
  r.run(8500);  // nobody touches the knob: sent when the window ends
  r.run(200);
  CHECK_EQ(r.cloud.count("mood"), 6);
  CHECK(std::string((*r.cloud.last("mood"))["mood"] | "") == "sad");
  CHECK_EQ((*r.cloud.last("mood"))["intensity"].as<int>(), 20);

  currentTest = "mood: a long press is still a press";
  r.run(2000);
  r.endSounds();
  r.press(2, 4000);
  CHECK(!r.state()["mood_recording"].isNull());
  r.run(9000);
  CHECK_EQ(r.cloud.count("mood"), 7);
  CHECK(std::string((*r.cloud.last("mood"))["mood"] | "") == "happy");

  currentTest = "mood: offline, sent later";
  r.hal.wifiUp = false;
  r.hal.wifi = WifiState::Failed;
  r.run(2000);
  r.endSounds();
  r.press(2);
  r.run(9000);
  CHECK_EQ(r.cloud.count("mood"), 7);
  CHECK(r.state()["queued_events"].as<int>() >= 1);
  r.hal.wifiUp = true;
  r.run(61000);  // the Wi-Fi retry (every 60 s)
  r.run(500);
  CHECK_EQ(r.cloud.count("mood"), 8);
}

static int countType(Rig& r, const char* type) {  // sent + still queued
  int n = r.cloud.count(type);
  for (JsonObject e : r.state()["queue"].as<JsonArray>()) n += std::string(e["type"] | "") == type;
  return n;
}

static void testStopResumeChange() {
  currentTest = "music: a press stops it, the same button resumes it";
  Rig r;
  r.cloud.addDownload("a1", "Blue Moon", "music");
  r.cloud.addDownload("a2", "Moon River", "music");
  r.cloud.addDownload("w1", "Lullaby", "wellbeing");
  r.cloud.addDownload("n1", "Morning news", "radio");
  r.start();
  r.run(3000);
  r.endSounds();
  CHECK(r.box->playById("audio", "a1"));
  CHECK_EQ(r.hal.playing, std::string("/lib/a1.mp3"));
  int moods = countType(r, "mood");

  r.press(1);  // BT2 (neutral): stops the music, and is a mood
  CHECK(r.hal.paused);
  CHECK_EQ(r.hal.playing, std::string("/lib/a1.mp3"));
  CHECK_EQ(r.state()["stopped_by"]["mood"].as<std::string>(), std::string("neutral"));
  CHECK(!r.state()["mood_recording"].isNull());
  r.run(9000);  // the mood is sent; the LED above BT2 keeps blinking slowly
  CHECK_EQ(countType(r, "mood"), moods + 1);
  bool lit = false, otherLit = false;
  for (int i = 0; i < 20; i++) {
    r.run(100);
    lit |= r.hal.leds[1] != LedColor::Off;
    otherLit |= r.hal.leds[0] != LedColor::Off || r.hal.leds[2] != LedColor::Off;
  }
  CHECK(lit);
  CHECK(!otherLit);

  r.press(1);  // BT2 again: resumes, and is a mood again
  CHECK(!r.hal.paused);
  CHECK_EQ(r.hal.playing, std::string("/lib/a1.mp3"));
  CHECK(r.state()["stopped_by"].isNull());
  r.run(9000);
  CHECK_EQ(countType(r, "mood"), moods + 2);

  currentTest = "music: another button changes the playlist to its mood";
  r.press(2);  // BT3 (happy) stops it...
  CHECK(r.hal.paused);
  r.press(0);  // ...BT1 (sad): its playlist (wellbeing) plays instead
  CHECK(!r.hal.paused);
  CHECK_EQ(r.hal.playing, std::string("/lib/w1.mp3"));
  CHECK_EQ(r.state()["mood_playlist"].as<std::string>(), std::string("sad"));
  r.run(9000);
  CHECK_EQ(countType(r, "mood"), moods + 4);
  const JsonDocument* last = r.cloud.last("mood");
  CHECK(last && std::string((*last)["mood"] | "") == "sad");

  r.press(0);  // BT1 stops the sad playlist...
  r.press(1);  // ...BT2: radio
  CHECK_EQ(r.hal.playing, std::string("/lib/n1.mp3"));
  r.press(1);
  r.press(2);  // ...BT3: music, in order
  CHECK_EQ(r.hal.playing, std::string("/lib/a1.mp3"));
  r.endAudio();
  CHECK_EQ(r.hal.playing, std::string("/lib/a2.mp3"));
  r.endAudio();
  CHECK(r.hal.playing.empty());  // in_order: once through
  CHECK(r.state()["mood_playlist"].isNull());

  currentTest = "music: a mood with nothing on the box keeps it stopped";
  Rig e;
  e.cfg.moodPlaylists[0] = "memories";
  e.cloud.addDownload("a1", "Blue Moon", "music");
  e.start();
  e.run(2000);
  e.endSounds();
  e.box->playById("audio", "a1");
  e.press(2);
  e.press(0);  // no memories: the whole library instead
  CHECK_EQ(e.hal.playing, std::string("/lib/a1.mp3"));
  CHECK(!e.hal.paused);

  currentTest = "music: a press while idle is only a mood";
  Rig i;
  i.cloud.addDownload("a1", "Blue Moon", "music");
  i.start();
  i.run(2000);
  i.endSounds();
  i.press(2);
  CHECK(i.hal.playingSound(Sound::Mood3));
  CHECK(!i.state()["mood_recording"].isNull());
}

static void testAutoPlay() {
  currentTest = "message plays the moment it is delivered";
  Rig r;
  r.cloud.addDownload("a1", "Blue Moon", "music");
  r.start();
  r.run(2000);
  r.endSounds();
  r.box->playById("audio", "a1");
  r.cloud.addMessage("m1", "Hello Mum");
  r.sync();
  r.run(1500);
  CHECK_EQ(r.hal.playing, std::string("/msg/m1.m4a"));  // it cut into the music
  CHECK(r.state()["music_waiting"].as<bool>());
  r.endAudio();
  r.run(200);
  CHECK_EQ(countType(r, "message_played"), 1);
  CHECK_EQ(r.hal.playing, std::string("/lib/a1.mp3"));  // the music carries on
  CHECK(!r.state()["music_waiting"].as<bool>());

  currentTest = "message arriving while the music is stopped";
  r.press(1);  // BT2 stops the music
  CHECK(r.hal.paused);
  r.cloud.addMessage("m2", "Second one");
  r.sync();
  r.run(1500);
  CHECK_EQ(r.hal.playing, std::string("/msg/m2.m4a"));
  r.endAudio();
  r.run(200);
  CHECK(r.hal.playing.empty());  // the music stays stopped...
  CHECK_EQ(r.state()["stopped_by"]["mood"].as<std::string>(), std::string("neutral"));
  r.press(1);  // ...until its button is pressed again
  CHECK_EQ(r.hal.playing, std::string("/lib/a1.mp3"));

  currentTest = "message sent while the box is off: plays when it is turned on";
  Rig o;
  o.start();
  o.run(1000);
  o.endSounds();
  o.run(2500);
  o.cloud.addMessage("m3", "While you were out");
  o.hal.wifiUp = true;
  o.powerOff(3600);  // an hour unplugged; the message waits on the server
  o.run(1500);
  o.endSounds();
  CHECK(o.hal.files.count("/msg/m3.m4a"));
  CHECK(std::find(o.hal.played.begin(), o.hal.played.end(), "/msg/m3.m4a") != o.hal.played.end());
}

static void testMessages() {
  currentTest = "message: download, delivered, played, expiry";
  Rig r;
  r.cloud.addMessage("m1", "Good morning Grandma");
  r.start();
  r.run(1000);
  CHECK(r.hal.files.count("/msg/m1.m4a"));
  CHECK_EQ(r.cloud.count("message_delivered"), 1);
  CHECK_EQ(r.hal.playing, std::string("/msg/m1.m4a"));  // plays as soon as it is delivered
  r.press(1);  // a press stops it (and is a mood)
  CHECK(r.hal.paused);
  CHECK(!r.state()["mood_recording"].isNull());
  r.press(1);  // the same button resumes it
  CHECK(!r.hal.paused);
  r.endAudio();
  r.run(200);
  CHECK_EQ(r.cloud.count("message_played"), 1);
  CHECK(iso((*r.cloud.last("message_played"))["at"] | "") > 0);

  r.box->onLong(1);  // console "stop", idle: play it again
  CHECK_EQ(r.hal.playing, std::string("/msg/m1.m4a"));
  r.endAudio();
  CHECK_EQ(r.cloud.count("message_played"), 1);  // only the first play is reported

  r.run(115000);
  CHECK(r.hal.files.count("/msg/m1.m4a"));
  r.run(10000);  // 120 s after the first play
  CHECK(!r.hal.files.count("/msg/m1.m4a"));
  CHECK_EQ(r.state()["messages"].size(), (size_t)0);

  currentTest = "message linked to a card is kept";
  Rig c;
  c.cloud.addMessage("m2", "A song for you", nullptr, "card-1");
  c.start();
  c.run(1000);
  CHECK_EQ(c.hal.playing, std::string("/msg/m2.m4a"));
  c.endAudio();
  c.run(200000);
  CHECK(c.hal.files.count("/msg/m2.m4a"));

  currentTest = "scheduled message";
  Rig s;
  s.cloud.addMessage("m3", "Take your pills", "2026-12-04T10:10:00Z");
  s.start();
  s.run(1000);
  s.endSounds();
  CHECK(s.hal.files.count("/msg/m3.m4a"));
  CHECK(!s.state()["messages"][0]["due"].as<bool>());
  CHECK(s.hal.playing != "/msg/m3.m4a");  // not yet
  s.run(9 * 60 * 1000);
  CHECK(s.hal.playing != "/msg/m3.m4a");
  s.run(61 * 1000);
  CHECK(s.state()["messages"][0]["due"].as<bool>());
  CHECK_EQ(s.hal.playing, std::string("/msg/m3.m4a"));  // at its time

  currentTest = "message arriving in quiet hours";
  Rig q("2026-12-04T23:00:00Z");
  q.cloud.addMessage("m4", "Good night");
  q.start();
  q.run(1000);
  CHECK(q.hal.files.count("/msg/m4.m4a"));
  CHECK(q.hal.playing != "/msg/m4.m4a");  // silent at night
  q.press(0);  // but a press still plays it
  CHECK_EQ(q.hal.playing, std::string("/msg/m4.m4a"));

  currentTest = "message from the night plays in the morning";
  Rig n("2026-12-04T07:58:00Z");
  n.cloud.addMessage("m5", "Good morning");
  n.start();
  n.run(1000);
  CHECK(n.hal.playing != "/msg/m5.m4a");
  n.run(130000);  // 08:00: quiet hours over
  CHECK_EQ(n.hal.playing, std::string("/msg/m5.m4a"));

  currentTest = "library download";
  Rig l;
  l.cloud.addDownload("a1", "Blue Moon", "music");
  l.start();
  l.run(1500);
  CHECK(l.hal.files.count("/lib/a1.mp3"));
  CHECK_EQ(l.cloud.count("audio_stored"), 1);
}

// What the server no longer lists ("keep") leaves the box; storage limits.
static void testKeepAndStorage() {
  currentTest = "keep: a message the family deleted leaves the box";
  Rig r;
  r.cfg.autoPlayMessages = false;
  r.cloud.addMessage("m1", "Hello");
  r.cloud.addMessage("m2", "Still here");
  r.cloud.addDownload("a1", "Blue Moon", "music");
  r.cloud.addDownload("a2", "Moon River", "music");
  r.start();
  r.run(3000);
  CHECK(r.hal.files.count("/msg/m1.m4a") && r.hal.files.count("/msg/m2.m4a"));
  CHECK(r.hal.files.count("/lib/a1.mp3") && r.hal.files.count("/lib/a2.mp3"));
  r.cloud.sendKeep = true;
  r.cloud.keepMessages = {"m2"};
  r.cloud.keepAudio = {"a1", "a2"};
  r.sync();
  CHECK(!r.hal.files.count("/msg/m1.m4a"));
  CHECK(r.hal.files.count("/msg/m2.m4a"));
  CHECK_EQ(r.state()["messages"].size(), (size_t)1);

  currentTest = "keep: a song removed from the box (or deleted) leaves the box";
  r.cloud.keepAudio = {"a2"};
  r.sync();
  CHECK(!r.hal.files.count("/lib/a1.mp3"));
  CHECK(r.hal.files.count("/lib/a2.mp3"));
  CHECK_EQ(r.state()["library"].size(), (size_t)1);

  currentTest = "keep: no list from the server (older server) deletes nothing";
  r.cloud.sendKeep = false;
  r.cloud.keepMessages.clear();
  r.cloud.keepAudio.clear();
  r.sync();
  CHECK(r.hal.files.count("/msg/m2.m4a") && r.hal.files.count("/lib/a2.mp3"));

  currentTest = "keep: the message playing right now goes at the next sync";
  Rig p;
  p.cloud.addMessage("m1", "Hello");
  p.start();
  p.run(1000);
  CHECK_EQ(p.hal.playing, std::string("/msg/m1.m4a"));
  p.cloud.sendKeep = true;  // deleted by the family while it plays
  p.sync();
  CHECK(p.hal.files.count("/msg/m1.m4a"));
  CHECK_EQ(p.hal.playing, std::string("/msg/m1.m4a"));
  p.endAudio();
  p.sync();
  CHECK(!p.hal.files.count("/msg/m1.m4a"));

  currentTest = "downloads use the address the box reaches device-sync at";
  Rig o;
  o.cloud.addMessage("m1", "Hello");
  o.cloud.messages[0]["audio_url"] = "http://kong:8000/storage/v1/object/sign/audio/f/messages/m1.m4a?token=abc";
  o.start();
  o.run(1500);
  CHECK(!o.cloud.downloadUrls.empty() &&
        o.cloud.downloadUrls[0] == "https://cloud.test/storage/v1/object/sign/audio/f/messages/m1.m4a?token=abc");
  CHECK(o.hal.files.count("/msg/m1.m4a"));

  currentTest = "storage: library audio leaves 512 KB for family messages";
  Rig s;
  s.cfg.autoPlayMessages = false;
  for (int i = 0; i < 14; i++) s.hal.files.insert("/other/" + std::to_string(i));  // 1.4 MB of 2 MB used
  s.cloud.addDownload("big", "Long song", "music", 200000);                     // 600 KB free - 200 KB < 512 KB
  s.cloud.addMessage("m1", "Hello", nullptr, nullptr, 40000);
  s.start();
  s.run(3000);
  CHECK(s.hal.files.count("/msg/m1.m4a"));  // the message comes down
  CHECK(!s.hal.files.count("/lib/big.mp3"));
  CHECK_EQ(s.cloud.count("message_delivered"), 1);
  int served = s.cloud.downloadsServed;
  s.sync();
  s.run(2000);
  CHECK_EQ(s.cloud.downloadsServed, served);  // not downloaded only to fail, on every sync
  for (int i = 0; i < 4; i++) s.hal.files.erase("/other/" + std::to_string(i));  // room freed
  s.sync();
  s.run(2000);
  CHECK(s.hal.files.count("/lib/big.mp3"));

  currentTest = "storage: a song bigger than the box is never downloaded";
  Rig b;
  b.cloud.addDownload("huge", "Whole album", "music", 5000000);
  b.start();
  b.run(3000);
  b.sync();
  CHECK_EQ(b.cloud.downloadsServed, 0);
  CHECK(!b.hal.files.count("/lib/huge.mp3"));

  currentTest = "storage: a full box still gets family messages";
  Rig f;
  f.cfg.autoPlayMessages = false;
  for (int i = 0; i < 19; i++) f.hal.files.insert("/other/" + std::to_string(i));  // 100 KB free
  f.cloud.addMessage("m1", "Happy birthday", nullptr, nullptr, 30000);
  f.start();
  f.run(3000);
  CHECK(f.hal.files.count("/msg/m1.m4a"));
}

static void testRoutines() {
  currentTest = "message routine (reminder) on time";
  {
    Rig r;  // Friday 10:00 UTC = 10:00 local (UTC0)
    r.cfg.autoPlayMessages = false;  // here the routine plays it
    r.cloud.addMessage("m1", "Pills reminder");
    r.cloud.addRoutine("r1", "message", "Pills reminder", 10 * 60 + 2, {5});  // Friday 10:02
    r.start();
    r.run(1000);
    r.endSounds();  // (a played message would expire after 120 s here: leave it unplayed)
    r.runUntilLocal(10 * 60 + 2);
    r.run(1100);
    CHECK_EQ(r.cloud.count("routine_ran") + (int)r.state()["queue"].size(), 1);
    CHECK(r.hal.playingSound(Sound::Reminder));
    r.endSounds();
    CHECK_EQ(r.hal.playing, std::string("/msg/m1.m4a"));
    CHECK(r.state()["routines"][0]["ran_today"].as<bool>());
    r.endAudio();
    r.run(1000);
    CHECK_EQ(r.cloud.count("routine_ran"), 1);
    CHECK(iso((*r.cloud.last("routine_ran"))["at"] | "") == iso("2026-12-04T10:02:00Z") ||
          iso((*r.cloud.last("routine_ran"))["at"] | "") == iso("2026-12-04T10:02:01Z"));
    CHECK(r.hal.playing.empty());  // a message routine plays once
    r.run(120000);
    CHECK_EQ(r.cloud.count("routine_ran"), 1);  // once a day
  }

  currentTest = "routine in the box's local time zone";
  {
    Rig r("2026-12-04T10:00:00Z", true, "CET-1CEST,M3.5.0,M10.5.0/3");  // 11:00 in Madrid
    r.cloud.addDownload("a1", "Blue Moon", "music");
    r.cloud.addRoutine("r1", "category", "Music", 11 * 60 + 1, {5});
    r.start();
    r.run(1500);
    CHECK_EQ(localMinuteNow(r), (int64_t)(11 * 60));
    r.run(61000);
    r.endSounds();
    CHECK_EQ(r.hal.playing, std::string("/lib/a1.mp3"));
  }

  currentTest = "other weekdays: not run";
  {
    Rig r;
    r.cloud.addDownload("a1", "Blue Moon", "music");
    r.cloud.addRoutine("r1", "category", "Music", 10 * 60 + 1, {1, 2, 3, 4, 6, 7});  // not Friday
    r.start();
    r.run(125000);
    CHECK_EQ(r.cloud.count("routine_ran"), 0);
    CHECK(r.hal.playing != "/lib/a1.mp3");
  }

  currentTest = "quiet hours: not run";
  {
    Rig r("2026-12-04T22:30:00Z");
    r.cloud.addDownload("a1", "Blue Moon", "music");
    r.cloud.addRoutine("r1", "category", "Music", 22 * 60 + 31, {5});
    r.start();
    r.run(125000);
    CHECK_EQ(r.cloud.count("routine_ran"), 0);
    CHECK(r.hal.playing != "/lib/a1.mp3");
  }

  currentTest = "paused_until: not run";
  {
    Rig r;
    r.cloud.addDownload("a1", "Blue Moon", "music");
    JsonObject x = r.cloud.addRoutine("r1", "category", "Music", 10 * 60 + 1, {5});
    x["paused_until"] = "2026-12-05T00:00:00Z";
    r.start();
    r.run(125000);
    CHECK_EQ(r.cloud.count("routine_ran"), 0);
  }

  currentTest = "music routine loops until its duration ends";
  {
    Rig r;
    r.cloud.addDownload("a1", "Blue Moon", "music");
    r.cloud.addDownload("a2", "Moon River", "music");
    r.cloud.addDownload("a3", "Lullaby", "wellbeing");
    r.cloud.addRoutine("r1", "category", "Music", 10 * 60 + 1, {5}, "skip", 2);
    r.start();
    r.run(61000);
    r.endSounds();
    CHECK_EQ(r.hal.playing, std::string("/lib/a1.mp3"));
    r.endAudio();
    CHECK_EQ(r.hal.playing, std::string("/lib/a2.mp3"));
    r.endAudio();
    CHECK_EQ(r.hal.playing, std::string("/lib/a1.mp3"));  // loops, and never the wellbeing item
    r.run(125000);
    CHECK(r.hal.playing.empty());  // 2 minutes are over
    CHECK(r.state()["routine_active"].isNull());
  }

  currentTest = "play_late after a power cut";
  {
    Rig r;
    r.cloud.addDownload("a1", "Blue Moon", "music");
    r.cloud.addRoutine("late", "category", "Music", 10 * 60 + 5, {5}, "play_late");
    r.cloud.addRoutine("skip", "category", "Music", 10 * 60 + 5, {5}, "skip");
    r.start();
    r.run(2000);
    r.hal.wifiUp = false;  // and no Internet after the power cut
    r.powerOff(15 * 60);   // off from 10:00 to 10:15
    r.run(2000);
    r.endSounds();
    CHECK_EQ(r.hal.playing, std::string("/lib/a1.mp3"));
    JsonDocument s = r.state();
    CHECK_EQ(std::string(s["routine_active"] | ""), std::string("late"));
    int ranSkip = 0;
    for (JsonObject x : s["routines"].as<JsonArray>())
      if (std::string(x["id"] | "") == "skip") ranSkip = x["ran_today"].as<bool>();
    CHECK_EQ(ranSkip, 0);
    int queuedRan = 0;
    for (JsonObject e : s["queue"].as<JsonArray>()) queuedRan += std::string(e["type"] | "") == "routine_ran";
    CHECK_EQ(queuedRan, 1);  // reported when the Internet is back
  }

  currentTest = "play_late: only within 30 minutes";
  {
    Rig r;
    r.cloud.addDownload("a1", "Blue Moon", "music");
    r.cloud.addRoutine("late", "category", "Music", 10 * 60 + 5, {5}, "play_late");
    r.start();
    r.run(2000);
    r.powerOff(40 * 60);  // back at 10:40
    r.run(3000);
    CHECK_EQ(r.cloud.count("routine_ran"), 0);
  }

  currentTest = "routine created after its time: not 'missed'";
  {
    Rig r;
    r.cloud.addDownload("a1", "Blue Moon", "music");
    r.cloud.addRoutine("new", "category", "Music", 9 * 60 + 50, {5}, "play_late");  // 09:50, made at 10:00
    r.start();
    r.run(5000);
    CHECK_EQ(r.cloud.count("routine_ran"), 0);
  }

  currentTest = "play_late across midnight";
  {
    Rig r("2026-12-04T23:40:00Z");  // Friday night
    r.cloud.settings["quiet_hours"] = false;
    r.cloud.addDownload("a1", "Blue Moon", "music");
    r.cloud.addRoutine("night", "category", "Music", 23 * 60 + 50, {5}, "play_late");  // Fridays only
    r.start();
    r.run(2000);
    r.powerOff(25 * 60);  // back on Saturday 00:05
    r.run(2000);
    r.endSounds();
    CHECK_EQ(r.hal.playing, std::string("/lib/a1.mp3"));
    CHECK_EQ(r.cloud.count("routine_ran"), 1);
  }

  currentTest = "messages_first: the routine waits";
  {
    Rig r;
    r.cfg.autoPlayMessages = false;  // the message starts with a press, just before 10:01
    r.cloud.addDownload("a1", "Blue Moon", "music");
    r.cloud.addMessage("m1", "Hello");
    r.cloud.addRoutine("r1", "category", "Music", 10 * 60 + 1, {5});
    r.start();
    r.run(1500);
    r.endSounds();
    r.runUntilLocal(10 * 60);
    r.run(59000 - (uint32_t)(r.hal.utcNow() % 60) * 1000);  // just before 10:01
    r.press(0);  // the message starts
    CHECK_EQ(r.hal.playing, std::string("/msg/m1.m4a"));
    r.run(3000);  // 10:01 passes while it plays
    CHECK_EQ(r.hal.playing, std::string("/msg/m1.m4a"));
    CHECK_EQ(std::string(r.state()["routine_pending"] | ""), std::string("r1"));
    r.endAudio();
    r.endSounds();
    CHECK_EQ(r.hal.playing, std::string("/lib/a1.mp3"));
  }

  currentTest = "routines kept across a restart";
  {
    Rig r;
    r.cloud.addRoutine("r1", "category", "Music", 12 * 60, {1, 2, 3, 4, 5});
    r.start();
    r.run(1000);
    r.powerOff(5);
    JsonDocument s = r.state();
    CHECK_EQ(s["routines"].size(), (size_t)1);
    CHECK(s["routines"][0]["weekdays"].size() == 5);
    CHECK(r.box->claimed());
  }
}

static void testDiskMotor() {
  currentTest = "disk: the motor spins while the disk plays";
  Rig r;
  r.cloud.addDownload("a1", "Blue Moon", "music");
  r.cloud.addDownload("a2", "Moon River", "music");
  r.cloud.addCard("d1", "04:A3:5B:1C", "category", "category", "Music", "music");  // a disk: the Music category
  r.cloud.addCard("c2", "04:00:00:09", "direct", "audio", "Nothing like this");     // linked, nothing on the box
  r.start();
  r.run(3000);
  r.endSounds();
  CHECK(!r.hal.motor);
  r.hal.taps.push_back("04:A3:5B:1C");  // the disk is put on the box
  r.run(100);
  CHECK_EQ(r.hal.playing, std::string("/lib/a1.mp3"));
  CHECK(r.hal.motor);
  CHECK(r.state()["motor"].as<bool>());
  r.endAudio();  // next song: it keeps spinning
  CHECK_EQ(r.hal.playing, std::string("/lib/a2.mp3"));
  CHECK(r.hal.motor);

  currentTest = "disk: a press stops the music and the motor";
  r.press(1);
  CHECK(r.hal.paused);
  CHECK(!r.hal.motor);
  r.press(1);  // the same button: both carry on
  CHECK(!r.hal.paused);
  CHECK(r.hal.motor);

  currentTest = "disk: lifted off, then put back";
  r.hal.lifts.push_back("04:A3:5B:1C");
  r.run(100);
  CHECK(r.hal.paused);
  CHECK(!r.hal.motor);
  CHECK(r.state()["disk_on_reader"].isNull());
  r.hal.taps.push_back("04:A3:5B:1C");
  r.run(100);
  CHECK(!r.hal.paused);
  CHECK_EQ(r.hal.playing, std::string("/lib/a2.mp3"));  // where it was
  CHECK(r.hal.motor);

  currentTest = "disk: a family message stops the motor until it ends";
  r.cloud.addMessage("m1", "Hello");
  r.sync();
  r.run(1500);
  CHECK_EQ(r.hal.playing, std::string("/msg/m1.m4a"));
  CHECK(!r.hal.motor);
  r.endAudio();
  r.run(100);
  CHECK_EQ(r.hal.playing, std::string("/lib/a2.mp3"));
  CHECK(r.hal.motor);

  currentTest = "disk: lifted while a message plays: stays stopped after it";
  r.cloud.addMessage("m2", "Hello again");
  r.sync();
  r.run(1500);
  CHECK_EQ(r.hal.playing, std::string("/msg/m2.m4a"));
  r.hal.lifts.push_back("04:A3:5B:1C");
  r.run(100);
  r.endAudio();
  r.run(100);
  CHECK(r.hal.playing.empty());
  CHECK(!r.hal.motor);
  r.hal.taps.push_back("04:A3:5B:1C");  // put back: carries on with the same song
  r.run(100);
  CHECK_EQ(r.hal.playing, std::string("/lib/a2.mp3"));
  CHECK(r.hal.motor);

  currentTest = "disk: the music ends, the motor stops";
  r.endAudio();
  r.endAudio();
  r.endAudio();
  CHECK(r.hal.playing.empty());
  CHECK(!r.hal.motor);

  currentTest = "disk with nothing on the box: no motor";
  r.hal.lifts.push_back("04:A3:5B:1C");
  r.hal.taps.push_back("04:00:00:09");
  r.run(300);
  CHECK(!r.hal.motor);
  r.hal.lifts.push_back("04:00:00:09");
  r.hal.taps.push_back("DE:AD:BE:EF");  // not set up in the app
  r.run(300);
  CHECK(!r.hal.motor);
}

static void testCards() {
  currentTest = "NFC card plays its content";
  Rig r;
  r.cloud.addDownload("a1", "Blue Moon", "music");
  r.cloud.addDownload("a2", "Lullaby", "wellbeing");
  r.cloud.addCard("c1", "04:A3:5B:1C", "direct", "audio", "Blue Moon");
  r.cloud.addCard("c2", "04:00:00:02", "category", "category", "Well-being", "wellbeing");
  r.start();
  r.run(2000);
  r.endSounds();
  r.hal.taps.push_back("04a35b1c");  // however the reader spells it
  r.run(100);
  CHECK_EQ(r.hal.playing, std::string("/lib/a1.mp3"));
  CHECK_EQ(r.cloud.count("card_read"), 1);
  CHECK_EQ(std::string((*r.cloud.last("card_read"))["uid"] | ""), std::string("04a35b1c"));
  r.hal.lifts.push_back("04:A3:5B:1C");  // taken off: pause
  r.run(100);
  CHECK(r.hal.paused);
  r.hal.taps.push_back("04:00:00:02");  // a category card
  r.run(100);
  CHECK_EQ(r.hal.playing, std::string("/lib/a2.mp3"));

  currentTest = "unknown card";
  r.endAudio();
  r.hal.taps.push_back("DE:AD:BE:EF");
  r.run(300);
  CHECK(r.hal.playingSound(Sound::Neutral));
  CHECK(std::string((*r.cloud.last("card_read"))["uid"] | "") == "DE:AD:BE:EF");  // the app can register it

  currentTest = "card waits for a family message";
  Rig m;
  m.cloud.addDownload("a1", "Blue Moon", "music");
  m.cloud.addMessage("m1", "Hello");
  m.cloud.addCard("c1", "04:A3:5B:1C", "direct", "audio", "Blue Moon");
  m.start();
  m.run(2000);
  CHECK_EQ(m.hal.playing, std::string("/msg/m1.m4a"));  // it played on arrival
  m.hal.taps.push_back("04:A3:5B:1C");
  m.run(100);
  CHECK_EQ(m.hal.playing, std::string("/msg/m1.m4a"));
  m.endAudio();
  CHECK_EQ(m.hal.playing, std::string("/lib/a1.mp3"));
}

int main() {
  testIso();
  testButtons();
  testProvisioning();
  testClockAndSync();
  testMoods();
  testStopResumeChange();
  testAutoPlay();
  testMessages();
  testKeepAndStorage();
  testRoutines();
  testCards();
  testDiskMotor();
  std::printf("%d checks, %d failed\n", checks, failures);
  return failures ? 1 : 0;
}
