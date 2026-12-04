// Music Box · box logic. See box_core.h and docs/BOX_API.md.
#define ARDUINOJSON_ENABLE_STD_STRING 1
#include "box_core.h"

#include <ArduinoJson.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>

namespace mb
{

  namespace
  {

    constexpr size_t MAX_QUEUE = 200; // events kept while offline
    constexpr size_t EVENTS_PER_SYNC = 40;
    constexpr uint32_t WIFI_JOIN_TIMEOUT_MS = 20000;
    constexpr uint32_t WIFI_RETRY_MS = 60000;   // BOX_API §4: retries every 60 s
    constexpr uint32_t MAX_BACKOFF_MS = 300000; // BOX_API §3.1: max 5 min
    // Storage: library audio never takes the last 512 KB, which stay free for
    // family messages; messages may fill the storage up to the last 32 KB.
    constexpr uint64_t MESSAGE_RESERVE_BYTES = 512 * 1024;
    constexpr uint64_t MIN_FREE_BYTES = 32 * 1024;
    constexpr size_t LOG_LINES = 40;

    std::string jsonString(const std::string &s)
    {
      JsonDocument d;
      d.set(s);
      std::string out;
      serializeJson(d, out);
      return out;
    }

    const char *str(JsonVariantConst v, const char *fallback = "")
    {
      const char *s = v.as<const char *>();
      return s ? s : fallback;
    }

    // Library category from a routine's content_label ("Well-being" -> wellbeing).
    std::string categoryFromLabel(const std::string &label)
    {
      static const char *const map[][2] = {
          {"Music", "music"},
          {"music", "music"},
          {"Radio & Recordings", "radio"},
          {"Radio", "radio"},
          {"radio", "radio"},
          {"Memories", "memories"},
          {"memories", "memories"},
          {"Well-being", "wellbeing"},
          {"Wellbeing", "wellbeing"},
          {"wellbeing", "wellbeing"},
      };
      for (auto &m : map)
        if (label == m[0])
          return m[1];
      return "";
    }

    // File extension of a signed URL's path (BOX_API §3.2: the format follows it).
    std::string extensionOf(const std::string &url)
    {
      std::string path = url.substr(0, url.find('?'));
      size_t slash = path.rfind('/'), dot = path.rfind('.');
      if (dot == std::string::npos || (slash != std::string::npos && dot < slash))
        return "bin";
      std::string ext = path.substr(dot + 1);
      for (auto &c : ext)
        if (c >= 'A' && c <= 'Z')
          c = (char)(c + 32);
      static const char *const ok[] = {"mp3", "m4a", "aac", "wav", "ogg", "oga", "opus", "flac"};
      for (auto *e : ok)
        if (ext == e)
          return ext;
      return "bin";
    }

    uint32_t rng(uint32_t &state)
    { // xorshift32, for shuffle
      state ^= state << 13;
      state ^= state >> 17;
      state ^= state << 5;
      return state;
    }

  } // namespace

  // ============================================================== time helpers

  int64_t BoxCore::daysFromCivil(int y, unsigned m, unsigned d)
  {
    y -= m <= 2;
    const int64_t era = (y >= 0 ? y : y - 399) / 400;
    const unsigned yoe = (unsigned)(y - era * 400);
    const unsigned doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1;
    const unsigned doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097 + (int64_t)doe - 719468;
  }

  namespace
  {
    // Reads exactly n digits; false if any is missing.
    bool digits(const char *&p, int n, int &out)
    {
      out = 0;
      for (int i = 0; i < n; i++, p++)
      {
        if (*p < '0' || *p > '9')
          return false;
        out = out * 10 + (*p - '0');
      }
      return true;
    }
  } // namespace

  // Accepts what Postgres and the app send: 2026-12-04T09:30:00Z,
  // 2026-12-04T09:30:00.123456+00:00, 2026-12-04 09:30:00+01, 2026-12-04.
  int64_t BoxCore::parseIso(const char *s)
  {
    if (!s)
      return 0;
    const char *p = s;
    int Y, M, D, h = 0, m = 0, sec = 0;
    if (!digits(p, 4, Y) || *p++ != '-' || !digits(p, 2, M) || *p++ != '-' || !digits(p, 2, D))
      return 0;
    if (M < 1 || M > 12 || D < 1 || D > 31)
      return 0;
    if (*p == 'T' || *p == ' ')
    {
      p++;
      if (!digits(p, 2, h) || *p++ != ':' || !digits(p, 2, m))
        return 0;
      if (*p == ':' && !(p++, digits(p, 2, sec)))
        return 0;
      if (*p == '.')
      {
        p++;
        while (*p >= '0' && *p <= '9')
          p++;
      }
    }
    int offset = 0;
    if (*p == '+' || *p == '-')
    {
      int sign = *p++ == '-' ? -1 : 1, oh = 0, om = 0;
      if (!digits(p, 2, oh))
        return 0;
      if (*p == ':')
        p++;
      if (*p >= '0' && *p <= '9' && !digits(p, 2, om))
        return 0;
      offset = sign * (oh * 3600 + om * 60);
    }
    return daysFromCivil(Y, (unsigned)M, (unsigned)D) * 86400 + h * 3600 + m * 60 + sec - offset;
  }

  std::string BoxCore::formatIso(int64_t utc)
  {
    int64_t z = (utc >= 0 ? utc : utc - 86399) / 86400;
    int64_t secs = utc - z * 86400;
    z += 719468;
    const int64_t era = (z >= 0 ? z : z - 146096) / 146097;
    const unsigned doe = (unsigned)(z - era * 146097);
    const unsigned yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    int64_t y = (int64_t)yoe + era * 400;
    const unsigned doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    const unsigned mp = (5 * doy + 2) / 153;
    const unsigned d = doy - (153 * mp + 2) / 5 + 1;
    const unsigned mo = mp < 10 ? mp + 3 : mp - 9;
    y += mo <= 2;
    char buf[32];
    snprintf(buf, sizeof(buf), "%04d-%02u-%02uT%02d:%02d:%02dZ", (int)y, mo, d, (int)(secs / 3600),
             (int)(secs / 60 % 60), (int)(secs % 60));
    return buf;
  }

  BoxCore::LocalClock BoxCore::localClock(int64_t utc)
  {
    LocalClock c{false, 0, 1, 0};
    if (utc <= 1700000000)
      return c;
    time_t t = (time_t)utc;
    struct tm tmv;
    localtime_r(&t, &tmv);
    c.known = true;
    c.minute = tmv.tm_hour * 60 + tmv.tm_min;
    c.weekday = tmv.tm_wday == 0 ? 7 : tmv.tm_wday;
    c.day = daysFromCivil(tmv.tm_year + 1900, (unsigned)tmv.tm_mon + 1, (unsigned)tmv.tm_mday);
    return c;
  }

  bool BoxCore::inQuietHours()
  {
    if (!settings_.quietHours || settings_.quietFrom == settings_.quietTo)
      return false;
    LocalClock c = localClock(hal_.utcNow());
    if (!c.known)
      return false;
    int m = c.minute;
    return settings_.quietFrom < settings_.quietTo ? (m >= settings_.quietFrom && m < settings_.quietTo)
                                                   : (m >= settings_.quietFrom || m < settings_.quietTo);
  }

  // ================================================================= lifecycle

  BoxCore::BoxCore(Hal &hal, const CoreConfig &cfg, std::string serial, std::string claimCode)
      : hal_(hal), cfg_(cfg), serial_(std::move(serial)), claimCode_(std::move(claimCode)) {}

  void BoxCore::begin()
  {
    load();
    hal_.setTimezone(timezone_);
    provStatus_ = claimed() ? PROV_READY : PROV_NONE;
    if (!wifiSsid_.empty())
    {
      hal_.wifiJoin(wifiSsid_, wifiPass_);
      wifiRetryAt_ = hal_.ms() + WIFI_RETRY_MS;
    }
    syncDueAt_ = hal_.ms();
    char line[160];
    LocalClock c = localClock(hal_.utcNow());
    snprintf(line, sizeof(line), "box %s fw %s · %s · clock %s · %u messages, %u library items, %u routines",
             serial_.c_str(), cfg_.firmware, claimed() ? "linked" : "not linked",
             c.known ? formatIso(hal_.utcNow()).c_str() : "unknown (waiting for the server or NTP)",
             (unsigned)messages_.size(), (unsigned)library_.size(), (unsigned)routines_.size());
    say(line);
    sound(Sound::Boot);
  }

  void BoxCore::update()
  {
    uint32_t now = hal_.ms();

    std::string prov;
    if (hal_.blePollProvision(prov))
      provision(prov);

    buttonsUpdate();
    std::string uid;
    if (hal_.nfcPoll(uid))
      onCard(uid);
    if (hal_.nfcLifted(uid))
      onCardLifted(uid);
    moodUpdate();
    provisionUpdate();
    wifiUpdate();
    netUpdate();

    if (playing_ != PlayKind::None && !paused_ && !hal_.audioBusy())
      onPlaybackFinished();
    if (!routineActive_.empty() && (int32_t)(now - routineEndsAt_) >= 0)
    {
      say("routine finished (its duration is over)");
      stopPlayback();
    }

    if (now - lastRoutineCheck_ >= 1000)
    {
      lastRoutineCheck_ = now;
      routinesUpdate();
    }
    if (now - lastExpiryCheck_ >= 1000)
    {
      lastExpiryCheck_ = now;
      messagesUpdate();
    }

    if (advertising_ && !inPairing())
    {
      advertising_ = false;
      hal_.bleAdvertise(false, claimed());
      hal_.bleSetIdentity("");
      say("pairing mode ended");
    }

    volumeUpdate();
    ledsUpdate();
    motorUpdate();
    if (dirty_ && now - lastSaveMs_ >= 2000)
      save();
  }

  void BoxCore::say(const std::string &text)
  {
    log_.insert(log_.begin(), text);
    if (log_.size() > LOG_LINES)
      log_.pop_back();
    logAt_.insert(logAt_.begin(), hal_.utcNow() > 1700000000 ? hal_.utcNow() * 1000 : (int64_t)hal_.ms());
    if (logAt_.size() > LOG_LINES)
      logAt_.pop_back();
    std::string line = "[box " + serial_ + "] " + text;
    hal_.log(line.c_str());
  }

  void BoxCore::queueEvent(const std::string &json)
  {
    if (queue_.size() >= MAX_QUEUE)
      queue_.erase(queue_.begin());
    queue_.push_back(json);
    markDirty();
  }

  void BoxCore::setTimezone(const std::string &tz)
  {
    timezone_ = tz.empty() ? cfg_.defaultTimezone : tz;
    hal_.setTimezone(timezone_);
    markDirty();
  }

  // =============================================================== persistence

  void BoxCore::load()
  {
    timezone_ = cfg_.defaultTimezone;
    std::string text;
    if (!hal_.loadState(text) || text.empty())
      return;
    JsonDocument d;
    if (deserializeJson(d, text))
    {
      say("saved state unreadable: starting fresh");
      return;
    }
    wifiSsid_ = str(d["wifi"]["ssid"]);
    wifiPass_ = str(d["wifi"]["pass"]);
    apiUrl_ = str(d["cloud"]["api_url"]);
    secret_ = str(d["cloud"]["secret"]);
    if (d["tz"].is<const char *>())
      timezone_ = str(d["tz"]);

    JsonObjectConst s = d["settings"];
    settings_.maxVolume = s["max_volume"] | settings_.maxVolume;
    settings_.quietHours = s["quiet_hours"] | settings_.quietHours;
    settings_.quietFrom = s["quiet_from"] | settings_.quietFrom;
    settings_.quietTo = s["quiet_to"] | settings_.quietTo;
    settings_.playbackOrder = s["playback_order"] | settings_.playbackOrder.c_str();
    settings_.messagesFirst = s["messages_first"] | settings_.messagesFirst;

    for (JsonObjectConst r : d["routines"].as<JsonArrayConst>())
    {
      Routine x;
      x.id = str(r["id"]);
      x.name = str(r["name"]);
      x.kind = str(r["kind"]);
      x.ref = str(r["ref"]);
      x.label = str(r["label"]);
      x.minuteOfDay = r["minute"] | 0;
      x.weekdays = r["weekdays"] | 0;
      x.durationMin = r["duration"] | 30;
      x.playLate = r["late"] | false;
      x.pausedUntil = r["paused_until"] | (int64_t)0;
      routines_.push_back(x);
    }
    for (JsonObjectConst c : d["cards"].as<JsonArrayConst>())
      cards_.push_back({str(c["id"]), str(c["uid"]), str(c["mode"]), str(c["kind"]), str(c["ref"]), str(c["label"]),
                        str(c["category"])});
    if (!d["dial"].isNull())
    {
      dialJson_.clear();
      serializeJson(d["dial"], dialJson_);
    }
    for (JsonObjectConst m : d["messages"].as<JsonArrayConst>())
    {
      Message x;
      x.id = str(m["id"]);
      x.title = str(m["title"]);
      x.sender = str(m["sender"]);
      x.file = str(m["file"]);
      x.nfcCardId = str(m["nfc_card_id"]);
      x.durationMs = m["duration_ms"] | 0;
      x.scheduledFor = m["scheduled_for"] | (int64_t)0;
      x.deliveredAt = m["delivered_at"] | (int64_t)0;
      x.playedAt = m["played_at"] | (int64_t)0;
      x.played = m["played"] | false;
      x.announced = m["announced"] | false;
      messages_.push_back(x);
    }
    for (JsonObjectConst a : d["library"].as<JsonArrayConst>())
      library_.push_back({str(a["id"]), str(a["title"]), str(a["category"]), str(a["file"]), a["stored_at"] | (int64_t)0});
    for (JsonVariantConst e : d["queue"].as<JsonArrayConst>())
    {
      std::string ev;
      serializeJson(e, ev);
      queue_.push_back(ev);
    }
    for (JsonPairConst p : d["ran"].as<JsonObjectConst>())
      ranDay_[p.key().c_str()] = p.value().as<int64_t>();
    for (JsonPairConst p : d["known"].as<JsonObjectConst>())
      knownSince_[p.key().c_str()] = p.value().as<int64_t>();
  }

  void BoxCore::save()
  {
    JsonDocument d;
    if (!wifiSsid_.empty())
    {
      d["wifi"]["ssid"] = wifiSsid_;
      d["wifi"]["pass"] = wifiPass_;
    }
    if (claimed())
    {
      d["cloud"]["api_url"] = apiUrl_;
      d["cloud"]["secret"] = secret_;
    }
    d["tz"] = timezone_;
    JsonObject s = d["settings"].to<JsonObject>();
    s["max_volume"] = settings_.maxVolume;
    s["quiet_hours"] = settings_.quietHours;
    s["quiet_from"] = settings_.quietFrom;
    s["quiet_to"] = settings_.quietTo;
    s["playback_order"] = settings_.playbackOrder;
    s["messages_first"] = settings_.messagesFirst;
    JsonArray rs = d["routines"].to<JsonArray>();
    for (auto &r : routines_)
    {
      JsonObject o = rs.add<JsonObject>();
      o["id"] = r.id;
      o["name"] = r.name;
      o["kind"] = r.kind;
      o["ref"] = r.ref;
      o["label"] = r.label;
      o["minute"] = r.minuteOfDay;
      o["weekdays"] = r.weekdays;
      o["duration"] = r.durationMin;
      o["late"] = r.playLate;
      o["paused_until"] = r.pausedUntil;
    }
    JsonArray cs = d["cards"].to<JsonArray>();
    for (auto &c : cards_)
    {
      JsonObject o = cs.add<JsonObject>();
      o["id"] = c.id;
      o["uid"] = c.uid;
      o["mode"] = c.mode;
      o["kind"] = c.contentKind;
      o["ref"] = c.contentRef;
      o["label"] = c.label;
      o["category"] = c.category;
    }
    JsonDocument dial;
    if (!deserializeJson(dial, dialJson_))
      d["dial"] = dial;
    JsonArray ms = d["messages"].to<JsonArray>();
    for (auto &m : messages_)
    {
      JsonObject o = ms.add<JsonObject>();
      o["id"] = m.id;
      o["title"] = m.title;
      o["sender"] = m.sender;
      o["file"] = m.file;
      o["nfc_card_id"] = m.nfcCardId;
      o["duration_ms"] = m.durationMs;
      o["scheduled_for"] = m.scheduledFor;
      o["delivered_at"] = m.deliveredAt;
      o["played_at"] = m.playedAt;
      o["played"] = m.played;
      o["announced"] = m.announced;
    }
    JsonArray ls = d["library"].to<JsonArray>();
    for (auto &a : library_)
    {
      JsonObject o = ls.add<JsonObject>();
      o["id"] = a.id;
      o["title"] = a.title;
      o["category"] = a.category;
      o["file"] = a.file;
      o["stored_at"] = a.storedAt;
    }
    JsonArray q = d["queue"].to<JsonArray>();
    for (auto &e : queue_)
    {
      JsonDocument ev;
      if (!deserializeJson(ev, e))
        q.add(ev);
    }
    JsonObject ran = d["ran"].to<JsonObject>();
    for (auto &p : ranDay_)
      ran[p.first] = p.second;
    JsonObject known = d["known"].to<JsonObject>();
    for (auto &p : knownSince_)
      known[p.first] = p.second;

    std::string out;
    serializeJson(d, out);
    if (!hal_.saveState(out))
      say("could not save the box state");
    dirty_ = false;
    lastSaveMs_ = hal_.ms();
  }

  // ============================================================ Bluetooth setup

  bool BoxCore::inPairing() const
  {
    return pairingUntil_ != 0 && (int32_t)(pairingUntil_ - hal_.ms()) > 0;
  }

  std::string BoxCore::identityJson() const
  {
    JsonDocument d;
    d["serial"] = serial_;
    d["claim_code"] = claimCode_;
    d["fw"] = cfg_.firmware;
    std::string out;
    serializeJson(d, out);
    return out;
  }

  void BoxCore::startPairing()
  {
    stopPlayback();
    pairingUntil_ = hal_.ms() + cfg_.pairingMs;
    if (pairingUntil_ == 0)
      pairingUntil_ = 1;
    pairingConfirmed_ = false;
    advertising_ = true;
    hal_.bleSetIdentity("");
    hal_.bleAdvertise(true, claimed());
    sound(Sound::Pairing);
    say("pairing mode for 5 minutes: press a mood button to confirm");
  }

  void BoxCore::setProvStatus(uint8_t code)
  {
    provStatus_ = code;
    provStepAt_ = hal_.ms();
    hal_.bleNotifyStatus(code);
    char line[48];
    snprintf(line, sizeof(line), "setup status %u (0x%02X)", code, code);
    say(line);
  }

  void BoxCore::provision(const std::string &json)
  {
    if (!inPairing() || !pairingConfirmed_)
    {
      say("Wi-Fi details ignored: the box isn't paired (confirm on the box first)");
      return;
    }
    JsonDocument d;
    if (deserializeJson(d, json) || !d["ssid"].is<const char *>())
    {
      setProvStatus(PROV_BAD_PASSWORD);
      return;
    }
    const char *serial = d["serial"] | "";
    if (*serial && serial_ != serial)
    {
      say(std::string("provisioning for another box (") + serial + ")");
      setProvStatus(PROV_REJECTED);
      return;
    }
    provSsid_ = str(d["ssid"]);
    provPass_ = str(d["password"]);
    provApiUrl_ = str(d["api_url"]);
    provSecret_ = str(d["secret"]);
    if (d["tz"].is<const char *>())
      setTimezone(str(d["tz"])); // optional, not sent by the app yet
    provWaitingSync_ = false;
    provReadyAt_ = 0;
    setProvStatus(PROV_RECEIVING);
  }

  void BoxCore::provisionUpdate()
  {
    uint32_t now = hal_.ms();
    switch (provStatus_)
    {
    case PROV_RECEIVING:
      if (now - provStepAt_ < 300)
        return;
      setProvStatus(PROV_JOINING);
      hal_.wifiJoin(provSsid_, provPass_);
      return;
    case PROV_JOINING:
    {
      WifiState w = hal_.wifiState();
      if (w == WifiState::Connected && now - provStepAt_ >= 300)
      {
        wifiSsid_ = provSsid_;
        wifiPass_ = provPass_;
        markDirty();
        say("joined Wi-Fi “" + wifiSsid_ + "”");
        if (!provApiUrl_.empty() && !provSecret_.empty())
        {
          apiUrl_ = provApiUrl_;
          secret_ = provSecret_;
          queue_.clear(); // events from an earlier link mean nothing to the new one
          say("server address from the app: " + apiUrl_);
          provWaitingSync_ = true;
          setProvStatus(PROV_FIRST_SYNC);
          requestSync();
        }
        else
        {
          setProvStatus(PROV_READY); // Wi-Fi change only: keeps the cloud link
          provReadyAt_ = now;
        }
      }
      else if (w == WifiState::Failed || now - provStepAt_ > WIFI_JOIN_TIMEOUT_MS)
      {
        say("couldn't join Wi-Fi “" + provSsid_ + "”");
        setProvStatus(PROV_BAD_PASSWORD);
        if (!wifiSsid_.empty())
          hal_.wifiJoin(wifiSsid_, wifiPass_); // back to the old network
      }
      return;
    }
    case PROV_DOWNLOADING:
      if (now - provStepAt_ < 300)
        return;
      setProvStatus(PROV_READY);
      provReadyAt_ = now;
      markDirty();
      return;
    case PROV_READY:
      // Leave a moment for the last notification, then stop advertising.
      if (provReadyAt_ && now - provReadyAt_ > 3000)
      {
        provReadyAt_ = 0;
        pairingUntil_ = 0;
        say(std::string("ready on “") + wifiSsid_ + "”" + (claimed() ? ", syncing with the server" : " (no cloud link)"));
      }
      return;
    default:
      return;
    }
  }

  // ==================================================================== network

  void BoxCore::wifiUpdate()
  {
    if (provStatus_ >= PROV_RECEIVING && provStatus_ <= PROV_DOWNLOADING)
      return;
    if (wifiSsid_.empty())
      return;
    WifiState w = hal_.wifiState();
    if (w == WifiState::Connected)
    {
      if (!wifiWasUp_)
      {
        wifiWasUp_ = true;
        syncDueAt_ = hal_.ms(); // sync right away after (re)connecting
      }
      return;
    }
    wifiWasUp_ = false;
    if ((w == WifiState::Failed || w == WifiState::Off) && (int32_t)(hal_.ms() - wifiRetryAt_) >= 0)
    {
      say("Wi-Fi lost: retrying (local content keeps playing)");
      hal_.wifiJoin(wifiSsid_, wifiPass_);
      wifiRetryAt_ = hal_.ms() + WIFI_RETRY_MS;
    }
  }

  void BoxCore::netUpdate()
  {
    NetResult r;
    if (netBusy_ && hal_.netPoll(r))
    {
      netBusy_ = false;
      if (netIsSync_)
        onSyncResult(r);
      else
        onDownloadResult(r);
    }
    if (netBusy_ || !claimed() || hal_.wifiState() != WifiState::Connected)
      return;
    if ((int32_t)(hal_.ms() - syncDueAt_) >= 0)
    {
      startSync();
      return;
    }
    // Messages come first in the list. What can't fit is skipped (not
    // downloaded only to fail): it's offered again on every sync and comes
    // down once deleting something on the box has made room.
    while (!downloads_.empty() && !fits(downloads_.front()))
      downloads_.erase(downloads_.begin());
    if (downloads_.empty())
      return;
    netDownload_ = downloads_.front();
    downloads_.erase(downloads_.begin());
    NetJob job;
    job.kind = NetJob::Download;
    job.url = netDownload_.url;
    job.path = (netDownload_.message ? "/msg/" : "/lib/") + netDownload_.id + "." + extensionOf(netDownload_.url);
    netDownload_.url = job.path; // remember where it goes
    if (hal_.netSubmit(job))
    {
      netBusy_ = true;
      netIsSync_ = false;
    }
  }

  bool BoxCore::fits(const Download &d)
  {
    uint64_t total = hal_.storageTotal();
    if (!total)
      return true;
    uint64_t used = std::min(hal_.storageUsed(), total);
    uint64_t free = total - used;
    uint64_t keep = d.message ? MIN_FREE_BYTES : MESSAGE_RESERVE_BYTES;
    if (free >= d.sizeBytes + keep)
    {
      noRoom_.erase(d.id);
      return true;
    }
    if (noRoom_.insert(d.id).second)
    {
      char size[32] = "";
      if (d.sizeBytes)
        snprintf(size, sizeof(size), "%llu KB, ", (unsigned long long)((d.sizeBytes + 1023) / 1024));
      char line[220];
      snprintf(line, sizeof(line), "no room for “%s” (%s%llu KB free%s): it comes down once space is freed",
               d.title.c_str(), size, (unsigned long long)(free / 1024),
               d.message ? "" : ", 512 KB are kept for family messages");
      say(line);
    }
    return false;
  }

  void BoxCore::startSync()
  {
    size_t n = std::min(queue_.size(), EVENTS_PER_SYNC);
    JsonDocument hb;
    hb["type"] = "heartbeat";
    hb["storage_used_bytes"] = hal_.storageUsed();
    hb["storage_total_bytes"] = hal_.storageTotal();
    hb["software_version"] = cfg_.firmware;
    hb["wifi_name"] = hal_.wifiName();
    std::string heartbeat;
    serializeJson(hb, heartbeat);

    std::string body = "{\"serial\":" + jsonString(serial_) + ",\"secret\":" + jsonString(secret_) + ",\"events\":[";
    for (size_t i = 0; i < n; i++)
      body += queue_[i] + ",";
    body += heartbeat + "]}";

    NetJob job;
    job.kind = NetJob::Post;
    job.url = apiUrl_;
    job.body = body;
    if (!hal_.netSubmit(job))
      return;
    netBusy_ = true;
    netIsSync_ = true;
    netSentEvents_ = n;
    syncDueAt_ = hal_.ms() + cfg_.syncIntervalMs;
  }

  void BoxCore::onSyncResult(const NetResult &r)
  {
    syncCount_++;
    int64_t utc = hal_.utcNow();
    bool ok = r.status == 200 && applySync(r.body);
    // applySync may have just set the clock: stamp the sync after it.
    utc = hal_.utcNow();
    lastSyncAtMs_ = utc > 1700000000 ? utc * 1000 : 0;
    if (ok)
    {
      queue_.erase(queue_.begin(), queue_.begin() + (long)std::min(netSentEvents_, queue_.size()));
      markDirty();
      lastSyncOk_ = true;
      lastSyncOkMs_ = hal_.ms();
      lastSyncError_.clear();
      backoffMs_ = 0;
      // Events queued while this sync was in flight (a mood, a routine that
      // just ran, Delivered for messages already here) go up now, not in 60 s.
      syncDueAt_ = hal_.ms() + (queue_.empty() ? cfg_.syncIntervalMs : 500);
      if (provWaitingSync_)
      {
        provWaitingSync_ = false;
        setProvStatus(PROV_DOWNLOADING);
      }
      return;
    }
    lastSyncOk_ = false;
    // Only device-sync's own answer means the box was removed or reset on the
    // server. A gateway in front of it also answers 401 (e.g. the function
    // redeployed with JWT checks on): that is an outage, not an unlink.
    if (r.status == 401 && removedOnServer(r.body))
    {
      lastSyncError_ = "invalid_device_credentials";
      say("the server no longer knows this box (401): forgetting the cloud link and entering pairing");
      apiUrl_.clear();
      secret_.clear();
      queue_.clear();
      downloads_.clear();
      markDirty();
      if (provWaitingSync_)
      {
        provWaitingSync_ = false;
        setProvStatus(PROV_REJECTED);
      }
      else
      {
        provStatus_ = PROV_NONE;
        startPairing();
      }
      return;
    }
    char err[96];
    snprintf(err, sizeof(err), r.status < 0 ? "network error %d" : "device-sync HTTP %d", r.status);
    if (r.status == 401)
      snprintf(err, sizeof(err), "device-sync HTTP 401 from the gateway (not from device-sync): the link is kept");
    lastSyncError_ = err;
    if (r.status == 200)
      lastSyncError_ = "unreadable device-sync response";
    backoffMs_ = backoffMs_ ? std::min(backoffMs_ * 2, MAX_BACKOFF_MS) : 5000;
    syncDueAt_ = hal_.ms() + backoffMs_;
    say("sync failed: " + lastSyncError_);
    if (provWaitingSync_)
    {
      provWaitingSync_ = false;
      setProvStatus(PROV_NO_INTERNET);
    }
  }

  // Storage is behind the same gateway as device-sync, so a signed URL works
  // on the address the box already reaches the server at. The server may know
  // itself under another one (inside Docker: http://kong:8000).
  std::string BoxCore::onApiOrigin(const std::string &url) const
  {
    auto pathStart = [](const std::string &u) -> size_t
    {
      size_t scheme = u.find("://");
      return scheme == std::string::npos ? std::string::npos : u.find('/', scheme + 3);
    };
    size_t apiPath = pathStart(apiUrl_), urlPath = pathStart(url);
    if (apiPath == std::string::npos || urlPath == std::string::npos)
      return url;
    return apiUrl_.substr(0, apiPath) + url.substr(urlPath);
  }

  bool BoxCore::removedOnServer(const std::string &body)
  {
    JsonDocument d;
    if (deserializeJson(d, body))
      return false;
    return strcmp(d["error"] | "", "invalid_device_credentials") == 0;
  }

  bool BoxCore::applySync(const std::string &body)
  {
    JsonDocument d;
    if (deserializeJson(d, body))
      return false;
    int64_t now = hal_.utcNow();

    // The server's clock keeps the box (and its RTC) right.
    int64_t server = parseIso(d["server_time"] | "");
    if (server > 1700000000 && (now <= 1700000000 || std::llabs(server - now) > 2))
    {
      hal_.setUtc(server);
      char line[96];
      snprintf(line, sizeof(line), "clock set from the server: %s (was %s)", formatIso(server).c_str(),
               now > 1700000000 ? formatIso(now).c_str() : "unknown");
      say(line);
      now = server;
    }

    JsonObjectConst s = d["settings"];
    if (!s.isNull())
    {
      settings_.maxVolume = (uint8_t)std::max(0, std::min(100, (int)(s["max_volume"] | 70)));
      settings_.quietHours = s["quiet_hours"] | true;
      settings_.quietFrom = s["quiet_from"] | 1320;
      settings_.quietTo = s["quiet_to"] | 480;
      settings_.playbackOrder = s["playback_order"] | "in_order";
      settings_.messagesFirst = s["messages_first"] | true;
    }
    if (!d["dial"].isNull())
    {
      dialJson_.clear();
      serializeJson(d["dial"], dialJson_);
    }

    std::vector<Routine> routines;
    for (JsonObjectConst r : d["routines"].as<JsonArrayConst>())
    {
      Routine x;
      x.id = str(r["id"]);
      x.name = str(r["name"], str(r["content_label"]));
      x.kind = str(r["content_kind"], "playlist");
      x.ref = str(r["content_ref"]);
      x.label = str(r["content_label"]);
      x.minuteOfDay = r["minute_of_day"] | 0;
      for (int wd : r["weekdays"].as<JsonArrayConst>())
        if (wd >= 1 && wd <= 7)
          x.weekdays |= (uint8_t)(1 << (wd - 1));
      x.durationMin = r["duration_min"] | 30;
      x.playLate = strcmp(str(r["missed_policy"], "skip"), "play_late") == 0;
      x.pausedUntil = parseIso(r["paused_until"] | "");
      if (!knownSince_.count(x.id))
        knownSince_[x.id] = now;
      routines.push_back(x);
    }
    routines_ = routines;
    for (auto it = knownSince_.begin(); it != knownSince_.end();)
      it = findRoutine(it->first) ? std::next(it) : knownSince_.erase(it);
    for (auto it = ranDay_.begin(); it != ranDay_.end();)
      it = findRoutine(it->first) ? std::next(it) : ranDay_.erase(it);

    cards_.clear();
    for (JsonObjectConst c : d["cards"].as<JsonArrayConst>())
      cards_.push_back({str(c["id"]), str(c["uid"]), str(c["mode"], "direct"), str(c["content_kind"]),
                        str(c["content_ref"]), str(c["content_label"]), str(c["category"])});

    // Signed URLs last an hour: rebuild the download list from this answer.
    std::string inFlight = netBusy_ && !netIsSync_ ? netDownload_.id : "";
    downloads_.clear();
    for (JsonObjectConst m : d["messages"].as<JsonArrayConst>())
    {
      std::string id = str(m["id"]);
      if (id.empty() || id == inFlight)
        continue;
      JsonDocument ev;
      ev["type"] = "message_delivered";
      ev["message_id"] = id;
      std::string delivered;
      serializeJson(ev, delivered);
      if (findMessage(id))
      {
        queueEvent(delivered);
        continue;
      }
      Download dl{true, id, onApiOrigin(str(m["audio_url"])), str(m["title"]), str(m["sender_name"]), "", str(m["nfc_card_id"]),
                  m["duration_ms"] | 0u, parseIso(m["scheduled_for"] | "")};
      dl.sizeBytes = m["size_bytes"] | (uint64_t)0;
      if (dl.url.empty())
      { // no audio: store the row so the family sees Delivered
        Message x;
        x.id = id;
        x.title = dl.title;
        x.sender = dl.sender;
        x.durationMs = dl.durationMs;
        x.nfcCardId = dl.nfcCardId;
        x.scheduledFor = dl.scheduledFor;
        x.deliveredAt = now;
        messages_.push_back(x);
        queueEvent(delivered);
        say("message stored without audio: “" + x.title + "”");
        continue;
      }
      downloads_.push_back(dl);
    }
    for (JsonObjectConst a : d["downloads"].as<JsonArrayConst>())
    {
      std::string id = str(a["audio_id"]);
      if (id.empty() || id == inFlight)
        continue;
      if (findLibrary(id))
      {
        JsonDocument ev;
        ev["type"] = "audio_stored";
        ev["audio_id"] = id;
        std::string e;
        serializeJson(ev, e);
        queueEvent(e);
        continue;
      }
      if (!a["audio_url"].is<const char *>())
        continue;
      Download dl{false, id, onApiOrigin(str(a["audio_url"])), str(a["title"]), "", str(a["category"]), "", 0, 0};
      dl.sizeBytes = a["size_bytes"] | (uint64_t)0;
      downloads_.push_back(dl);
    }

    // What the family deleted, or removed from this box, goes from the box
    // too. Not the item playing right now: the next sync takes it.
    JsonObjectConst keep = d["keep"];
    if (!keep.isNull())
    {
      std::set<std::string> keepMessages, keepAudio;
      for (JsonVariantConst v : keep["messages"].as<JsonArrayConst>())
        keepMessages.insert(str(v));
      for (JsonVariantConst v : keep["audio"].as<JsonArrayConst>())
        keepAudio.insert(str(v));
      for (size_t i = 0; i < messages_.size();)
      {
        Message &m = messages_[i];
        bool playingIt = playing_ == PlayKind::Message && playingId_ == m.id;
        if (keepMessages.count(m.id) || playingIt)
        {
          i++;
          continue;
        }
        say("message deleted by the family: “" + m.title + "”");
        hal_.removeFile(m.file);
        messages_.erase(messages_.begin() + (long)i);
      }
      for (size_t i = 0; i < library_.size();)
      {
        LibraryItem &a = library_[i];
        bool playingIt = playing_ == PlayKind::Library && playingId_ == a.id;
        if (keepAudio.count(a.id) || playingIt)
        {
          i++;
          continue;
        }
        say(a.category + " item removed from the box: “" + a.title + "”");
        hal_.removeFile(a.file);
        library_.erase(library_.begin() + (long)i);
      }
    }
    markDirty();
    return true;
  }

  void BoxCore::onDownloadResult(const NetResult &r)
  {
    const Download &d = netDownload_;
    const std::string &path = d.url; // set to the destination in netUpdate
    if (r.status != 200 || r.bytes == 0)
    {
      char line[160];
      snprintf(line, sizeof(line), "download failed (HTTP %d) for “%s”: retried after the next sync", r.status, d.title.c_str());
      say(line);
      hal_.removeFile(path);
      return;
    }
    int64_t now = hal_.utcNow();
    JsonDocument ev;
    if (d.message)
    {
      Message x;
      x.id = d.id;
      x.title = d.title;
      x.sender = d.sender;
      x.file = path;
      x.durationMs = d.durationMs;
      x.nfcCardId = d.nfcCardId;
      x.scheduledFor = d.scheduledFor;
      x.deliveredAt = now;
      messages_.push_back(x);
      ev["type"] = "message_delivered";
      ev["message_id"] = d.id;
      say("message stored: “" + d.title + "” from " + (d.sender.empty() ? "family" : d.sender) +
          (d.scheduledFor > now ? " (scheduled for " + formatIso(d.scheduledFor) + ")" : ""));
    }
    else
    {
      library_.push_back({d.id, d.title, d.category, path, now});
      ev["type"] = "audio_stored";
      ev["audio_id"] = d.id;
      say(d.category + " item stored: “" + d.title + "”");
    }
    std::string e;
    serializeJson(ev, e);
    queueEvent(e);
    syncDueAt_ = hal_.ms(); // report Delivered / on the box right away
  }

  // ==================================================================== buttons

  void BoxCore::buttonsUpdate()
  {
    bool raw[Buttons::COUNT];
    for (int i = 0; i < Buttons::COUNT; i++)
      raw[i] = hal_.buttonDown(i);
    Buttons::Gesture g = buttons_.update(raw, hal_.ms());
    switch (g.kind)
    {
    case Buttons::Kind::Press:
      onShort(g.button);
      break;
    case Buttons::Kind::PairCombo:
      startPairing();
      break;
    case Buttons::Kind::ResetCombo:
      factoryReset();
      break;
    default:
      break;
    }
  }

  // A press (of any length) always records the mood of its button. What it
  // does to the sound:
  //   something plays (music or a message) -> it stops; the box remembers
  //                                           which button stopped it
  //   stopped by this same button          -> it resumes
  //   stopped by another button            -> that mood's playlist plays
  //   nothing plays, messages waiting      -> they play
  // Presses during Bluetooth pairing only confirm it: they are not moods.
  void BoxCore::onShort(int button)
  {
    if (button < 0 || button >= Buttons::COUNT)
      return;
    if (inPairing())
    {
      if (!pairingConfirmed_)
      {
        pairingConfirmed_ = true;
        hal_.bleSetIdentity(identityJson());
        hal_.bleNotifyConfirm();
        sound(Sound::Confirm);
        say("pairing confirmed on the box");
      }
      return;
    }
    if (playing_ == PlayKind::Sound && !playlist_.empty())
    {
      // a routine's chime: its content follows, the press is only a mood
    }
    else if (busyWithContent() && !paused_)
    {
      paused_ = true;
      hal_.audioPause(true);
      stoppedBy_ = button;
      say(std::string("stopped by the ") + cfg_.moodNames[button] + " button (press it again to resume)");
    }
    else if (musicStopped())
    {
      if (stoppedBy_ < 0 || stoppedBy_ == button)
        resumeMusic();
      else
        playMood(button); // nothing for that mood on the box: it stays stopped
    }
    else if (dueUnplayedCount() > 0)
    {
      startMessages(true);
    }
    startMood(button); // after the above: its chime never cuts into the music
  }

  // Stop what plays, or (idle) play every message again. Not a button gesture
  // (any press is a press): the serial console's "hold" and the simulator.
  void BoxCore::onLong(int button)
  {
    (void)button;
    if (busyWithContent() || !playlist_.empty())
    {
      routinePending_.clear();
      stopPlayback();
      say("stopped");
      return;
    }
    if (!startMessages(false))
      sound(Sound::Neutral);
  }

  // ====================================================================== moods
  //
  // Press a mood button (for any length of time): the LED above it lights in
  // the mood's colour (sad red, happy green, neutral green then red) and a
  // short sound plays. For the next few seconds the FEELING knob says how
  // strongly. The mood is sent once the knob rests (or the time is up), and
  // the LED blinks to say so; pressing the same button again sends it
  // straight away, another button changes it.

  LedColor BoxCore::moodColor(int button, uint32_t shownForMs) const
  {
    std::string name = cfg_.moodNames[button];
    if (name == "happy")
      return LedColor::Green;
    if (name == "sad")
      return LedColor::Red;
    return (shownForMs / 300) % 2 == 0 ? LedColor::Green : LedColor::Red; // neutral: green, red, green...
  }

  // Does a press now record a mood? Always, except while setting the box up.
  bool BoxCore::pressIsMood() const
  {
    return !inPairing() && !(provStatus_ >= PROV_RECEIVING && provStatus_ <= PROV_DOWNLOADING);
  }

  // The one mood button held down right now, if its press will record a mood.
  int BoxCore::heldMoodButton() const
  {
    if (buttons_.comboHeld() || !pressIsMood())
      return -1;
    for (int i = 0; i < Buttons::COUNT; i++)
      if (buttons_.isDown(i))
        return i;
    return -1;
  }

  void BoxCore::startMood(int button)
  {
    if (moodButton_ >= 0)
      sendMood(); // the previous press is recorded as it was: every press is one mood
    moodButton_ = button;
    moodWindowEnds_ = hal_.ms() + cfg_.moodWindowMs;
    moodKnobAtPress_ = hal_.feelingKnob();
    moodIntensity_ = moodKnobAtPress_;
    moodKnobMovedAt_ = 0;
    moodPressedAt_ = hal_.utcNow();
    sound((Sound)((int)Sound::Mood1 + button));
    say(std::string("mood button ") + std::to_string(button + 1) + " (" + cfg_.moodNames[button] +
        (moodIntensity_ >= 0 ? "): turn the feeling knob to say how strongly" : ")"));
  }

  void BoxCore::moodUpdate()
  {
    if (moodButton_ < 0)
      return;
    uint32_t now = hal_.ms();
    int k = hal_.feelingKnob();
    if (k >= 0 && (moodIntensity_ < 0 || std::abs(k - moodIntensity_) >= 3))
    {
      moodIntensity_ = k;
      moodKnobMovedAt_ = now;
      if (moodKnobMovedAt_ == 0)
        moodKnobMovedAt_ = 1;
    }
    bool settled = moodKnobMovedAt_ && now - moodKnobMovedAt_ >= cfg_.moodSettleMs;
    if (settled || (int32_t)(now - moodWindowEnds_) >= 0)
      sendMood();
  }

  void BoxCore::sendMood()
  {
    int button = moodButton_;
    if (button < 0)
      return;
    moodButton_ = -1;
    lastMood_ = button;
    lastMoodIntensity_ = moodIntensity_;
    lastMoodAt_ = moodPressedAt_;
    moodSentButton_ = button;
    moodSentFlashUntil_ = hal_.ms() + 1200;
    JsonDocument ev;
    ev["type"] = "mood";
    ev["mood"] = cfg_.moodNames[button];
    ev["button"] = button + 1;
    if (moodIntensity_ >= 0)
    {
      ev["intensity"] = moodIntensity_; // 0..100, the feeling knob
      ev["level"] = moodIntensity_ < 34 ? 1 : moodIntensity_ < 67 ? 2
                                                                  : 3; // a little / quite / very
    }
    if (moodPressedAt_ > 1700000000)
      ev["at"] = formatIso(moodPressedAt_);
    std::string e;
    serializeJson(ev, e);
    queueEvent(e);
    syncDueAt_ = hal_.ms(); // BOX_API §3.1: sync right after an important event
    say(std::string("mood recorded: ") + cfg_.moodNames[button] +
        (moodIntensity_ >= 0 ? " (intensity " + std::to_string(moodIntensity_) + "%)" : ""));
  }

  void BoxCore::ledsUpdate()
  {
    uint32_t t = hal_.ms();
    LedColor l[Buttons::COUNT] = {LedColor::Off, LedColor::Off, LedColor::Off};
    int mood = -1; // button * 4 + mode (0 steady, 1 blinking, 2 slow blink): the LED above that button, in its mood's colour
    if (inPairing())
    {
      if (pairingConfirmed_)
      {
        if ((t / 250) % 2)
          l[0] = l[1] = l[2] = LedColor::Green;
      } // confirmed
      else
        l[(t / 150) % 3] = LedColor::Red; // waiting: chase
    }
    else if (provStatus_ >= PROV_RECEIVING && provStatus_ <= PROV_DOWNLOADING)
    {
      l[(t / 400) % 3] = LedColor::Green;
    }
    else if (heldMoodButton() >= 0)
    {
      mood = heldMoodButton() * 4; // lit as soon as the button goes down
    }
    else if (moodButton_ >= 0)
    {
      mood = moodButton_ * 4; // steady while the mood is being recorded
    }
    else if (moodSentFlashUntil_ && (int32_t)(moodSentFlashUntil_ - t) > 0)
    {
      mood = moodSentButton_ * 4 + 1; // sent: it blinks
    }
    else if (musicStopped() && stoppedBy_ >= 0)
    {
      mood = stoppedBy_ * 4 + 2; // the button that stopped the music blinks slowly: press it to resume
    }
    else if (waitingCount_ > 0)
    {
      if ((t / 1000) % 2)
        l[0] = l[1] = l[2] = LedColor::Green; // a family message is waiting
    }
    else if (claimed() && t - lastSyncOkMs_ > 300000 && t % 4000 < 150)
    {
      l[0] = LedColor::Red; // no contact with the server for 5 minutes: a short red blink
    }
    if (mood != moodLedShown_)
    {
      moodLedShown_ = mood;
      moodLedFrom_ = t;
    }
    if (mood >= 0)
    {
      uint32_t shown = t - moodLedFrom_;
      int mode = mood % 4;
      bool on = mode == 0 || (mode == 1 ? (shown / 200) % 2 == 0 : shown % 1600 < 800);
      if (on)
        l[mood / 4] = moodColor(mood / 4, shown);
    }
    for (int i = 0; i < Buttons::COUNT; i++)
    {
      if (l[i] == leds_[i])
        continue;
      leds_[i] = l[i];
      hal_.setLed(i, l[i]);
    }
  }

  // =================================================================== playback

  void BoxCore::sound(Sound s)
  {
    bool automatic = s == Sound::Boot || s == Sound::NewMessage || s == Sound::Reminder;
    if (automatic && inQuietHours())
      return; // BOX_API §4: no sounds in quiet hours
    if (busyWithContent())
      return; // never interrupts a message or music
    if (hal_.playSound(s))
    {
      playing_ = PlayKind::Sound;
      playingId_.clear();
      paused_ = false;
    }
  }

  void BoxCore::volumeUpdate()
  {
    int knob = hal_.volumeKnob();
    int v = knob < 0 ? settings_.maxVolume : knob * settings_.maxVolume / 100; // never above max_volume
    if (v == lastVolume_)
      return;
    lastVolume_ = (uint8_t)v;
    hal_.audioVolume((uint8_t)v);
  }

  int BoxCore::dueUnplayedCount()
  {
    int64_t now = hal_.utcNow();
    int n = 0;
    for (auto &m : messages_)
      if (!m.played && (m.scheduledFor == 0 || now <= 1700000000 || m.scheduledFor <= now))
        n++;
    return n;
  }

  // unplayedOnly: messages waiting, oldest first. Otherwise every message on
  // the box, newest first (the "play them again" gesture).
  bool BoxCore::startMessages(bool unplayedOnly)
  {
    int64_t now = hal_.utcNow();
    std::vector<const Message *> list;
    for (auto &m : messages_)
    {
      bool due = m.scheduledFor == 0 || now <= 1700000000 || m.scheduledFor <= now;
      if (due && (!unplayedOnly || !m.played))
        list.push_back(&m);
    }
    std::stable_sort(list.begin(), list.end(), [&](const Message *a, const Message *b)
                     { return unplayedOnly ? a->deliveredAt < b->deliveredAt : a->deliveredAt > b->deliveredAt; });
    if (list.empty())
      return false;
    stopPlayback();
    for (auto *m : list)
      playlist_.push_back({PlayKind::Message, m->id});
    return playNext();
  }

  bool BoxCore::playItem(const QueueItem &item)
  {
    if (item.kind == PlayKind::Message)
    {
      Message *m = findMessage(item.id);
      if (!m || !hal_.audioPlay(m->file, m->durationMs))
      {
        if (m)
          say("couldn't play the message “" + m->title + "” (audio unreadable)");
        return false;
      }
      playing_ = PlayKind::Message;
      playingId_ = m->id;
      paused_ = false;
      say("playing message “" + m->title + "” from " + (m->sender.empty() ? "family" : m->sender));
      return true;
    }
    LibraryItem *a = findLibrary(item.id);
    if (!a || !hal_.audioPlay(a->file, 0))
      return false;
    playing_ = PlayKind::Library;
    playingId_ = a->id;
    paused_ = false;
    say("playing " + a->category + " “" + a->title + "”");
    return true;
  }

  bool BoxCore::playNext()
  {
    size_t attempts = playlist_.size();
    while (!playlist_.empty() && attempts-- > 0)
    {
      QueueItem item = playlist_.front();
      playlist_.erase(playlist_.begin());
      if (playlistLoops_)
        playlist_.push_back(item);
      if (playItem(item))
        return true;
    }
    if (playlistLoops_)
      playlist_.clear(); // nothing in it can be played
    playlistLoops_ = false;
    moodPlaylist_ = -1;
    if (parked_.active && !parked_.paused && restoreParked())
      return true; // the music the messages interrupted carries on
    if (!routineActive_.empty())
    {
      say("routine finished");
      routineActive_.clear();
    }
    cardPlaying_.clear();
    if (!cardPending_.empty())
    { // BOX_API §4: family message > NFC card
      const Card *c = findCard(cardPending_);
      cardPending_.clear();
      if (c)
        startCard(*c);
      if (playing_ != PlayKind::None)
        return true;
    }
    if (!routinePending_.empty())
    { // messages_first: the routine waited for the messages
      const Routine *r = findRoutine(routinePending_);
      routinePending_.clear();
      if (r)
        startRoutine(*r);
      return playing_ != PlayKind::None;
    }
    return false;
  }

  void BoxCore::onPlaybackFinished()
  {
    PlayKind kind = playing_;
    std::string id = playingId_;
    playing_ = PlayKind::None;
    playingId_.clear();
    if (kind == PlayKind::Message)
    {
      Message *m = findMessage(id);
      if (m && !m->played)
      {
        m->played = true;
        m->playedAt = timeKnown() ? hal_.utcNow() : 0;
        JsonDocument ev;
        ev["type"] = "message_played";
        ev["message_id"] = m->id;
        if (timeKnown())
          ev["at"] = formatIso(m->playedAt);
        std::string e;
        serializeJson(ev, e);
        queueEvent(e);
        syncDueAt_ = hal_.ms();
        char line[160];
        snprintf(line, sizeof(line), "message played: “%s” (deleted in %lu s unless a card plays it)", m->title.c_str(),
                 (unsigned long)cfg_.messageLifetimeS);
        say(line);
      }
    }
    playNext();
  }

  void BoxCore::stopPlayback()
  {
    if (playing_ != PlayKind::None)
      hal_.audioStop();
    playing_ = PlayKind::None;
    playingId_.clear();
    paused_ = false;
    playlist_.clear();
    playlistLoops_ = false;
    routineActive_.clear();
    cardPlaying_.clear();
    parked_ = Parked{};
    stoppedBy_ = -1;
    moodPlaylist_ = -1;
  }

  bool BoxCore::musicStopped() const
  {
    return (busyWithContent() && paused_) || (playing_ == PlayKind::None && parked_.active && parked_.paused);
  }

  void BoxCore::resumeMusic()
  {
    stoppedBy_ = -1;
    if (busyWithContent() && paused_)
    {
      paused_ = false;
      hal_.audioPause(false);
      say("resumed");
    }
    else if (parked_.active)
    {
      parked_.paused = false;
      restoreParked();
    }
  }

  // The playlist of a mood: its library category, in the app's playback order.
  bool BoxCore::playMood(int button)
  {
    std::string cat = cfg_.moodPlaylists[button] ? cfg_.moodPlaylists[button] : "";
    std::vector<QueueItem> items = libraryItems(cat);
    if (items.empty() && !cat.empty())
    {
      say("no " + cat + " on the box for the " + cfg_.moodNames[button] + " mood: playing the whole library");
      items = libraryItems("");
    }
    if (items.empty())
    {
      say(std::string("nothing on the box to play for the ") + cfg_.moodNames[button] + " mood");
      return false;
    }
    stopPlayback();
    routinePending_.clear();
    playlist_ = items;
    playlistLoops_ = settings_.playbackOrder == "repeat";
    moodPlaylist_ = button;
    say(std::string("playlist changed to the ") + cfg_.moodNames[button] + " mood (" + (cat.empty() ? "everything" : cat) + ")");
    return playNext();
  }

  // Family messages cut in: remember what was playing so it carries on after
  // them (from the start of the song that was interrupted).
  void BoxCore::park()
  {
    if (playing_ == PlayKind::Library)
    {
      Parked p;
      p.active = true;
      p.paused = paused_;
      p.items.push_back({PlayKind::Library, playingId_});
      std::vector<QueueItem> rest = playlist_;
      if (playlistLoops_ && !rest.empty() && rest.back().id == playingId_)
        rest.pop_back(); // a looping playlist already holds the current song at its end
      p.items.insert(p.items.end(), rest.begin(), rest.end());
      p.loops = playlistLoops_;
      p.routine = routineActive_;
      p.card = cardPlaying_;
      parked_ = p;
    }
    else if (playing_ == PlayKind::Sound && !playlist_.empty())
    { // a routine's chime: its content plays after the messages
      parked_ = Parked{true, false, playlist_, playlistLoops_, routineActive_, cardPlaying_};
    }
    if (!(parked_.active && parked_.paused))
      stoppedBy_ = -1;
    if (playing_ != PlayKind::None)
      hal_.audioStop();
    playing_ = PlayKind::None;
    playingId_.clear();
    paused_ = false;
    playlist_.clear();
    playlistLoops_ = false;
    routineActive_.clear();
    cardPlaying_.clear();
  }

  bool BoxCore::restoreParked()
  {
    if (!parked_.active)
      return false;
    Parked p = parked_;
    parked_ = Parked{};
    playlist_ = p.items;
    playlistLoops_ = p.loops;
    routineActive_ = p.routine;
    cardPlaying_ = p.card;
    say("back to what was playing before the messages");
    return playNext();
  }

  // A family message has just arrived (or become due): it plays now.
  void BoxCore::playMessagesNow()
  {
    int64_t now = hal_.utcNow();
    std::vector<const Message *> due;
    for (auto &m : messages_)
      if (!m.played && (m.scheduledFor == 0 || now <= 1700000000 || m.scheduledFor <= now))
        due.push_back(&m);
    std::stable_sort(due.begin(), due.end(), [](const Message *a, const Message *b)
                     { return a->deliveredAt < b->deliveredAt; });
    auto queued = [&](const std::string &id)
    {
      if (playing_ == PlayKind::Message && playingId_ == id)
        return true;
      for (auto &q : playlist_)
        if (q.kind == PlayKind::Message && q.id == id)
          return true;
      return false;
    };
    if (playing_ == PlayKind::Message)
    { // already playing messages: the new one follows them
      for (auto *m : due)
        if (!queued(m->id))
          playlist_.push_back({PlayKind::Message, m->id});
      return;
    }
    if (due.empty())
      return;
    park();
    for (auto *m : due)
      playlist_.push_back({PlayKind::Message, m->id});
    playNext();
  }

  bool BoxCore::playById(const std::string &kind, const std::string &id)
  {
    QueueItem item{kind == "message" ? PlayKind::Message : PlayKind::Library, id};
    if (kind == "message" ? !findMessage(id) : !findLibrary(id))
      return false;
    stopPlayback();
    return playItem(item);
  }

  // =================================================================== routines

  const Routine *BoxCore::findRoutine(const std::string &id) const
  {
    for (auto &r : routines_)
      if (r.id == id)
        return &r;
    return nullptr;
  }

  // What a routine plays. The app stores the choice as content_kind +
  // content_label (content_ref stays empty), so labels are matched here.
  std::vector<BoxCore::QueueItem> BoxCore::routineContent(const Routine &r)
  {
    std::vector<QueueItem> items;
    if (r.kind == "message")
    {
      const Message *best = nullptr;
      for (auto &m : messages_)
        if ((!r.ref.empty() && m.id == r.ref) || m.title == r.label)
          if (!best || m.deliveredAt >= best->deliveredAt)
            best = &m;
      if (best)
        items.push_back({PlayKind::Message, best->id});
      return items;
    }
    // category, or playlist: the box doesn't receive playlist contents, so a
    // playlist plays the library items on the box (of the category, if its
    // label names one).
    return libraryItems(categoryFromLabel(r.label));
  }

  // Library items on the box, of one category ("" = all), in playback order.
  std::vector<BoxCore::QueueItem> BoxCore::libraryItems(const std::string &cat)
  {
    std::vector<const LibraryItem *> list;
    for (auto &a : library_)
      if (cat.empty() || a.category == cat)
        list.push_back(&a);
    std::stable_sort(list.begin(), list.end(), [](const LibraryItem *a, const LibraryItem *b)
                     { return a->storedAt < b->storedAt; });
    if (settings_.playbackOrder == "shuffle")
    {
      uint32_t seed = hal_.ms() ^ (uint32_t)hal_.utcNow() ^ 0x9E3779B9u;
      for (size_t i = list.size(); i > 1; i--)
        std::swap(list[i - 1], list[rng(seed) % i]);
    }
    std::vector<QueueItem> items;
    for (auto *a : list)
      items.push_back({PlayKind::Library, a->id});
    return items;
  }

  void BoxCore::startRoutine(const Routine &r)
  {
    routinePending_.clear();
    std::vector<QueueItem> content = routineContent(r);
    JsonDocument ev;
    ev["type"] = "routine_ran";
    ev["routine_id"] = r.id;
    if (timeKnown())
      ev["at"] = formatIso(hal_.utcNow());
    std::string e;
    serializeJson(ev, e);
    queueEvent(e);
    syncDueAt_ = hal_.ms();

    stopPlayback();
    if (content.empty())
    {
      say("routine “" + r.name + "”: nothing for “" + r.label + "” on the box");
      sound(Sound::Neutral);
      return;
    }
    playlist_ = content;
    playlistLoops_ = r.kind != "message"; // music fills the routine's duration; a message plays once
    routineActive_ = r.id;
    routineEndsAt_ = hal_.ms() + (uint32_t)r.durationMin * 60000u;
    say("routine “" + r.name + "” started: " + r.kind + " “" + r.label + "” for " + std::to_string(r.durationMin) + " min");
    sound(Sound::Reminder); // a short chime first; the content follows when it ends
    if (playing_ != PlayKind::Sound)
      playNext();
  }

  void BoxCore::routinesUpdate()
  {
    int64_t now = hal_.utcNow();
    LocalClock c = localClock(now);
    if (!c.known)
      return; // no clock yet: the RTC, NTP or the server will set it
    for (auto &r : routines_)
    {
      if (r.pausedUntil > now)
        continue;
      int late = (c.minute - r.minuteOfDay + 1440) % 1440;
      if (late >= (r.playLate ? 30 : 1))
        continue;                                // BOX_API §4: play_late only within 30 min
      bool yesterday = c.minute < r.minuteOfDay; // e.g. 23:50 routine, now 00:10
      int wd = yesterday ? (c.weekday == 1 ? 7 : c.weekday - 1) : c.weekday;
      int64_t day = yesterday ? c.day - 1 : c.day;
      if (!(r.weekdays & (1 << (wd - 1))))
        continue;
      auto ran = ranDay_.find(r.id);
      if (ran != ranDay_.end() && ran->second == day)
        continue;
      // Only a routine the box already had at its time counts as missed.
      int64_t scheduledAt = now - (now % 60) - (int64_t)late * 60;
      auto known = knownSince_.find(r.id);
      if (late > 0 && known != knownSince_.end() && known->second > scheduledAt + 59)
        continue;

      ranDay_[r.id] = day;
      markDirty();
      if (late > 0)
        say("routine “" + r.name + "” was missed " + std::to_string(late) + " min ago: playing it late");
      if (inQuietHours())
      {
        say("routine “" + r.name + "” skipped (quiet hours)");
        continue;
      }
      if ((playing_ == PlayKind::Message && settings_.messagesFirst) || !cardPlaying_.empty())
      {
        routinePending_ = r.id; // BOX_API §4: family message > NFC card > routine
        say("routine “" + r.name + "” waits for what is playing to finish");
        continue;
      }
      startRoutine(r);
    }
  }

  // =================================================================== messages

  Message *BoxCore::findMessage(const std::string &id)
  {
    for (auto &m : messages_)
      if (m.id == id)
        return &m;
    return nullptr;
  }

  LibraryItem *BoxCore::findLibrary(const std::string &id)
  {
    for (auto &a : library_)
      if (a.id == id)
        return &a;
    return nullptr;
  }

  bool BoxCore::cardPlays(const Message &m) const
  {
    if (!m.nfcCardId.empty())
      return true;
    for (auto &c : cards_)
    {
      if (c.contentKind == "message" && c.contentRef == m.id)
        return true;
      if (c.mode != "category" && c.contentRef.empty() && !c.label.empty() && c.label == m.title)
        return true;
    }
    return false;
  }

  // ================================================================ NFC cards

  namespace
  {
    std::string normalizeUid(const std::string &uid)
    { // "04:a3-5b 1c" -> "04A35B1C"
      std::string out;
      for (char c : uid)
      {
        if (c >= 'a' && c <= 'f')
          out += (char)(c - 32);
        else if ((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F'))
          out += c;
      }
      return out;
    }
  } // namespace

  const Card *BoxCore::findCard(const std::string &uid) const
  {
    std::string n = normalizeUid(uid);
    for (auto &c : cards_)
      if (normalizeUid(c.uid) == n)
        return &c;
    return nullptr;
  }

  // What a card plays. Direct cards carry the title of a library item or a
  // message as content_label (the app leaves content_ref empty); category
  // cards carry the category.
  std::vector<BoxCore::QueueItem> BoxCore::cardContent(const Card &c)
  {
    if (c.mode == "category")
      return libraryItems(c.category.empty() ? categoryFromLabel(c.label) : c.category);
    std::vector<QueueItem> items;
    if (!c.contentRef.empty())
    {
      if (findMessage(c.contentRef))
        items.push_back({PlayKind::Message, c.contentRef});
      else if (findLibrary(c.contentRef))
        items.push_back({PlayKind::Library, c.contentRef});
      if (!items.empty())
        return items;
    }
    if (c.label.empty())
      return items;
    for (auto &a : library_)
      if (a.title == c.label)
      {
        items.push_back({PlayKind::Library, a.id});
        return items;
      }
    const Message *best = nullptr;
    for (auto &m : messages_)
      if (m.title == c.label && (!best || m.deliveredAt >= best->deliveredAt))
        best = &m;
    if (best)
    {
      items.push_back({PlayKind::Message, best->id});
      return items;
    }
    std::string cat = categoryFromLabel(c.label);
    return cat.empty() ? items : libraryItems(cat);
  }

  // The disk's motor spins while the disk on the reader plays: not while it
  // is stopped, while a family message cuts in, or once it has been lifted.
  void BoxCore::motorUpdate()
  {
    const Card *disk = diskOnReader_.empty() ? nullptr : findCard(diskOnReader_);
    bool spin = disk && cardPlaying_ == disk->id && busyWithContent() && !paused_;
    if (spin == motorOn_)
      return;
    motorOn_ = spin;
    hal_.setMotor(spin);
    say(spin ? "disk motor on" : "disk motor off");
  }

  // Lifting the disk pauses its music, like a record; putting it back resumes it.
  void BoxCore::onCardLifted(const std::string &uid)
  {
    if (diskOnReader_ == uid)
      diskOnReader_.clear();
    const Card *c = findCard(uid);
    if (!c)
      return;
    if (!cardPending_.empty() && findCard(cardPending_) == c)
      cardPending_.clear(); // it was waiting for a message to finish: not any more
    if (parked_.active && parked_.card == c->id)
      parked_.paused = true; // set aside by a message: it stays stopped afterwards
    if (cardPlaying_ == c->id && busyWithContent() && !paused_)
    {
      paused_ = true;
      hal_.audioPause(true);
      stoppedBy_ = -1;
      say("disk " + uid + " lifted: paused (put it back to carry on)");
    }
  }

  void BoxCore::onCard(const std::string &uid)
  {
    lastCardUid_ = uid;
    diskOnReader_ = uid;
    JsonDocument ev;
    ev["type"] = "card_read";
    ev["uid"] = uid;
    std::string e;
    serializeJson(ev, e);
    queueEvent(e);
    syncDueAt_ = hal_.ms(); // the app may be waiting to register this card
    const Card *c = findCard(uid);
    if (!c)
    {
      say("card " + uid + " read: not linked to anything (the app can register it)");
      sound(Sound::Neutral);
      return;
    }
    if (cardPlaying_ == c->id && busyWithContent())
    { // put back on the box: carry on
      if (paused_)
      {
        paused_ = false;
        hal_.audioPause(false);
        stoppedBy_ = -1;
        say("disk " + uid + " back: resumed");
      }
      return;
    }
    if (parked_.active && parked_.card == c->id)
    { // set aside by a family message
      parked_.paused = false;
      stoppedBy_ = -1;
      if (playing_ == PlayKind::None)
        restoreParked(); // otherwise it carries on after the messages
      return;
    }
    if (playing_ == PlayKind::Message)
    {
      cardPending_ = uid;
      say("card " + uid + " waits for the family message to finish");
      return;
    }
    startCard(*c);
  }

  void BoxCore::startCard(const Card &c)
  {
    std::vector<QueueItem> items = cardContent(c);
    if (items.empty())
    {
      say("card " + c.uid + ": nothing for it on the box"); // BOX_API §4: a short, neutral sound
      if (busyWithContent())
        return;
      sound(Sound::Neutral);
      return;
    }
    stopPlayback();
    routinePending_.clear();
    playlist_ = items;
    cardPlaying_ = c.id;
    say("card " + c.uid + " plays “" + (c.mode == "category" ? c.category : c.label) + "”");
    playNext();
  }

  void BoxCore::messagesUpdate()
  {
    int64_t now = hal_.utcNow();
    bool known = now > 1700000000;
    waitingCount_ = dueUnplayedCount();

    // BOX_API §4: a played message is deleted 24 h after its first play, even
    // offline. Not while messages play: the playlist points at them.
    if (playing_ != PlayKind::Message && known)
    {
      for (size_t i = 0; i < messages_.size();)
      {
        Message &m = messages_[i];
        if (m.played && m.playedAt == 0)
        {
          m.playedAt = now;
          markDirty();
        } // played before the clock was set
        if (m.played && now - m.playedAt >= (int64_t)cfg_.messageLifetimeS && !cardPlays(m))
        {
          say("message expired and deleted: “" + m.title + "”");
          hal_.removeFile(m.file);
          messages_.erase(messages_.begin() + (long)i);
          markDirty();
          continue;
        }
        i++;
      }
    }

    // New (or newly due) messages: a chime and the blinking LEDs. In quiet hours
    // they wait silently until the morning.
    bool quiet = inQuietHours();
    if (quiet)
      return;
    bool fresh = false;
    for (auto &m : messages_)
    {
      bool due = m.scheduledFor == 0 || !known || m.scheduledFor <= now;
      if (!m.played && due && !m.announced)
      {
        m.announced = true;
        fresh = true;
        markDirty();
      }
    }
    if (!fresh)
      return;
    say(cfg_.autoPlayMessages ? "a family message has arrived: playing it" : "a family message is waiting: press any button to listen");
    if (cfg_.autoPlayMessages)
      playMessagesNow(); // the moment it reaches the box (in quiet hours: in the morning)
    else
      sound(Sound::NewMessage);
  }

  // ================================================================ factory reset

  void BoxCore::factoryReset()
  {
    stopPlayback();
    for (auto &m : messages_)
      hal_.removeFile(m.file);
    for (auto &a : library_)
      hal_.removeFile(a.file);
    wifiSsid_.clear();
    wifiPass_.clear();
    apiUrl_.clear();
    secret_.clear();
    settings_ = Settings{};
    routines_.clear();
    cards_.clear();
    messages_.clear();
    library_.clear();
    queue_.clear();
    moodButton_ = -1;
    cardPending_.clear();
    ranDay_.clear();
    knownSince_.clear();
    downloads_.clear();
    noRoom_.clear();
    dialJson_ = "[]";
    timezone_ = cfg_.defaultTimezone;
    provStatus_ = PROV_NONE;
    pairingUntil_ = 0;
    pairingConfirmed_ = false;
    lastSyncAtMs_ = 0;
    lastSyncOk_ = false;
    lastSyncError_.clear();
    log_.clear();
    logAt_.clear();
    save();
    say("factory reset");
  }

  // ================================================================ /state JSON

  std::string BoxCore::stateJson()
  {
    int64_t now = hal_.utcNow();
    bool known = now > 1700000000;
    LocalClock c = localClock(now);
    JsonDocument d;
    d["serial"] = serial_;
    d["fw"] = cfg_.firmware;
    if (wifiSsid_.empty())
      d["wifi"] = nullptr;
    else
      d["wifi"] = wifiSsid_;
    if (claimed())
    {
      d["cloud"]["api_url"] = apiUrl_;
      d["cloud"]["from_app"] = apiUrl_;
    }
    else
      d["cloud"] = nullptr;
    d["pairing"]["active"] = inPairing();
    d["pairing"]["confirmed"] = pairingConfirmed_;
    d["pairing"]["seconds_left"] = inPairing() ? (pairingUntil_ - hal_.ms()) / 1000 : 0;
    d["provision_status"] = provStatus_;
    if (syncCount_)
    {
      d["last_sync"]["at"] = lastSyncAtMs_;
      d["last_sync"]["ok"] = lastSyncOk_;
      if (!lastSyncOk_)
        d["last_sync"]["error"] = lastSyncError_;
    }
    else
    {
      d["last_sync"] = nullptr;
    }
    d["sync_count"] = syncCount_;
    d["queued_events"] = queue_.size();
    JsonArray qe = d["queue"].to<JsonArray>();
    for (auto &e : queue_)
    {
      JsonDocument ev;
      if (!deserializeJson(ev, e))
        qe.add(ev);
    }

    if (playing_ == PlayKind::Message || playing_ == PlayKind::Library)
    {
      JsonObject p = d["player"].to<JsonObject>();
      p["kind"] = playing_ == PlayKind::Message ? "message" : "audio";
      p["id"] = playingId_;
      if (playing_ == PlayKind::Message)
      {
        if (Message *m = findMessage(playingId_))
          p["title"] = m->title;
      }
      else if (LibraryItem *a = findLibrary(playingId_))
        p["title"] = a->title;
      p["paused"] = paused_;
      if (!routineActive_.empty())
        p["routine_id"] = routineActive_;
    }
    else
    {
      d["player"] = nullptr;
    }
    d["sound_playing"] = playing_ == PlayKind::Sound;
    d["routine_active"] = routineActive_.empty() ? nullptr : routineActive_.c_str();
    d["routine_pending"] = routinePending_.empty() ? nullptr : routinePending_.c_str();
    static const char *const COLORS[] = {"off", "red", "green"};
    JsonArray leds = d["leds"].to<JsonArray>();
    for (LedColor c : leds_)
      leds.add(COLORS[(int)c]);
    d["feeling_knob"] = hal_.feelingKnob();
    if (moodButton_ >= 0)
    {
      d["mood_recording"]["mood"] = cfg_.moodNames[moodButton_];
      d["mood_recording"]["intensity"] = moodIntensity_;
    }
    else
    {
      d["mood_recording"] = nullptr;
    }
    if (lastCardUid_.empty())
      d["last_card"] = nullptr;
    else
      d["last_card"] = lastCardUid_;
    if (stoppedBy_ >= 0 && musicStopped())
    {
      d["stopped_by"]["button"] = stoppedBy_ + 1;
      d["stopped_by"]["mood"] = cfg_.moodNames[stoppedBy_];
    }
    else
      d["stopped_by"] = nullptr;
    if (moodPlaylist_ >= 0)
      d["mood_playlist"] = cfg_.moodNames[moodPlaylist_];
    else
      d["mood_playlist"] = nullptr;
    d["music_waiting"] = parked_.active; // set aside while family messages play
    d["motor"] = motorOn_;
    if (diskOnReader_.empty())
      d["disk_on_reader"] = nullptr;
    else
      d["disk_on_reader"] = diskOnReader_;
    if (cardPlaying_.empty())
      d["card_playing"] = nullptr;
    else
      d["card_playing"] = cardPlaying_;
    JsonArray down = d["buttons_down"].to<JsonArray>();
    for (int i = 0; i < Buttons::COUNT; i++)
      down.add(buttons_.isDown(i));

    JsonObject clock = d["clock"].to<JsonObject>();
    clock["known"] = known;
    clock["utc"] = known ? now : 0;
    clock["iso"] = known ? formatIso(now) : "";
    clock["tz"] = timezone_;
    clock["local_minute"] = c.known ? c.minute : -1;
    char hhmm[16];
    snprintf(hhmm, sizeof(hhmm), "%02d:%02d", c.minute / 60, c.minute % 60);
    clock["local_time"] = c.known ? hhmm : "";
    clock["weekday"] = c.weekday;
    clock["quiet_now"] = inQuietHours();

    if (lastMood_ >= 0)
    {
      d["mood"]["last"] = cfg_.moodNames[lastMood_];
      d["mood"]["button"] = lastMood_ + 1;
      if (lastMoodIntensity_ >= 0)
        d["mood"]["intensity"] = lastMoodIntensity_;
      d["mood"]["at"] = lastMoodAt_ ? formatIso(lastMoodAt_) : "";
    }
    else
    {
      d["mood"] = nullptr;
    }

    JsonArray ms = d["messages"].to<JsonArray>();
    for (auto &m : messages_)
    {
      JsonObject o = ms.add<JsonObject>();
      o["id"] = m.id;
      o["title"] = m.title;
      o["sender_name"] = m.sender;
      o["duration_ms"] = m.durationMs;
      if (m.file.empty())
        o["file"] = nullptr;
      else
        o["file"] = m.file;
      o["played"] = m.played;
      o["scheduled_for"] = m.scheduledFor ? formatIso(m.scheduledFor) : "";
      o["due"] = m.scheduledFor == 0 || !known || m.scheduledFor <= now;
      if (m.played && !cardPlays(m) && m.playedAt)
        o["expires_in_s"] = std::max<int64_t>(0, m.playedAt + cfg_.messageLifetimeS - now);
      else
        o["expires_in_s"] = nullptr;
    }
    JsonArray ls = d["library"].to<JsonArray>();
    for (auto &a : library_)
    {
      JsonObject o = ls.add<JsonObject>();
      o["audio_id"] = a.id;
      o["title"] = a.title;
      o["category"] = a.category;
      o["file"] = a.file;
    }
    JsonObject s = d["settings"].to<JsonObject>();
    s["max_volume"] = settings_.maxVolume;
    s["quiet_hours"] = settings_.quietHours;
    s["quiet_from"] = settings_.quietFrom;
    s["quiet_to"] = settings_.quietTo;
    s["playback_order"] = settings_.playbackOrder;
    s["messages_first"] = settings_.messagesFirst;
    d["volume"] = lastVolume_ == 255 ? settings_.maxVolume : lastVolume_;
    JsonDocument dial;
    if (!deserializeJson(dial, dialJson_))
      d["dial"] = dial;
    JsonArray rs = d["routines"].to<JsonArray>();
    for (auto &r : routines_)
    {
      JsonObject o = rs.add<JsonObject>();
      o["id"] = r.id;
      o["name"] = r.name;
      o["content_kind"] = r.kind;
      o["content_label"] = r.label;
      o["minute_of_day"] = r.minuteOfDay;
      JsonArray wd = o["weekdays"].to<JsonArray>();
      for (int i = 0; i < 7; i++)
        if (r.weekdays & (1 << i))
          wd.add(i + 1);
      o["duration_min"] = r.durationMin;
      o["missed_policy"] = r.playLate ? "play_late" : "skip";
      o["paused_until"] = r.pausedUntil ? formatIso(r.pausedUntil) : "";
      auto ran = ranDay_.find(r.id);
      o["ran_today"] = ran != ranDay_.end() && c.known && ran->second == c.day;
    }
    JsonArray cs = d["cards"].to<JsonArray>();
    for (auto &cd : cards_)
    {
      JsonObject o = cs.add<JsonObject>();
      o["id"] = cd.id;
      o["uid"] = cd.uid;
      o["mode"] = cd.mode;
      o["content_label"] = cd.label;
      o["category"] = cd.category;
      o["content_kind"] = cd.contentKind;
      o["content_ref"] = cd.contentRef;
    }
    JsonObject cfg = d["config"].to<JsonObject>();
    cfg["sync_interval_s"] = cfg_.syncIntervalMs / 1000;
    cfg["message_lifetime_s"] = cfg_.messageLifetimeS;
    cfg["auto_play_messages"] = cfg_.autoPlayMessages;
    JsonArray lg = d["log"].to<JsonArray>();
    for (size_t i = 0; i < log_.size(); i++)
    {
      JsonObject o = lg.add<JsonObject>();
      o["at"] = i < logAt_.size() ? logAt_[i] : 0;
      o["text"] = log_[i];
    }
    std::string out;
    serializeJson(d, out);
    return out;
  }

} // namespace mb
