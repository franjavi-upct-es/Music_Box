// Music Box sandbox · simulated hardware. See host_hal.h.
#include "host_hal.h"

#include <curl/curl.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <sstream>

namespace fs = std::filesystem;

namespace mb {

namespace {

const auto START = std::chrono::steady_clock::now();

int64_t realMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::system_clock::now().time_since_epoch()).count();
}

const char* const SOUND_NAMES[] = {"boot", "mood 1 (BT1)", "mood 2 (BT2)", "mood 3 (BT3)", "new message",
                                   "pairing", "confirm", "neutral", "reminder chime"};

size_t appendBody(char* p, size_t size, size_t n, void* out) {
  static_cast<std::string*>(out)->append(p, size * n);
  return size * n;
}

size_t writeFile(char* p, size_t size, size_t n, void* f) {
  return fwrite(p, size, n, static_cast<FILE*>(f)) * size;
}

std::string readAll(const std::string& path) {
  std::ifstream in(path, std::ios::binary);
  std::stringstream ss;
  ss << in.rdbuf();
  return ss.str();
}

}  // namespace

HostHal::HostHal(const HostOptions& o) : opt_(o) {
  fs::create_directories(opt_.dataDir + "/media/msg");
  fs::create_directories(opt_.dataDir + "/media/lib");
  curl_global_init(CURL_GLOBAL_DEFAULT);
  // The RTC: the offset between the box's clock and the real one survives
  // restarts, like a DS3231 with its coin cell.
  std::string rtc = readAll(opt_.dataDir + "/rtc.txt");
  if (opt_.rtcLost) {
    fs::remove(opt_.dataDir + "/rtc.txt");
    log("[rtc] battery flat (RTC_LOST=1): no time until the server or NTP sets it");
  } else if (!rtc.empty()) {
    clockOffsetMs_ = std::atoll(rtc.c_str());
    clockKnown_ = true;
    char line[96];
    snprintf(line, sizeof(line), "[rtc] clock read from the RTC (offset %+lld ms from real time)", (long long)clockOffsetMs_);
    log(line);
  } else {
    log("[rtc] no RTC time yet (first start): waiting for the server");
  }
  worker_ = std::thread([this] { workerMain(); });
}

HostHal::~HostHal() {
  quit_ = true;
  stopPlayer();
  if (worker_.joinable()) worker_.detach();
}

void HostHal::loop() {
  // A real player process: its exit is the end of the file.
  if (playerPid_ > 0) {
    int st;
    if (waitpid(playerPid_, &st, WNOHANG) == playerPid_) {
      playerPid_ = 0;
      playing_ = false;
    }
  }
}

// ==================================================================== time

uint32_t HostHal::ms() {
  return (uint32_t)std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - START).count();
}

int64_t HostHal::utcNow() { return clockKnown_ ? (realMs() + clockOffsetMs_) / 1000 : 0; }

void HostHal::setUtc(int64_t utc) {
  clockOffsetMs_ = utc * 1000 - realMs();
  clockKnown_ = true;
  saveRtc();
}

void HostHal::shiftClock(int64_t seconds) {
  if (!clockKnown_) { clockOffsetMs_ = 0; clockKnown_ = true; }
  clockOffsetMs_ += seconds * 1000;
  saveRtc();
}

void HostHal::rtcLoseBattery() { fs::remove(opt_.dataDir + "/rtc.txt"); }

void HostHal::saveRtc() {
  std::ofstream(opt_.dataDir + "/rtc.txt") << clockOffsetMs_;
}

void HostHal::setTimezone(const std::string& posixTz) {
  setenv("TZ", posixTz.c_str(), 1);
  tzset();
}

// ================================================================= buttons

bool HostHal::buttonDown(int i) { return (int32_t)(pressUntil_[i] - ms()) > 0; }

void HostHal::press(int i, uint32_t forMs) {
  if (i >= 0 && i < 3) pressUntil_[i] = ms() + forMs;
}

// =================================================================== audio

bool HostHal::audioPlay(const std::string& path, uint32_t durationHintMs) {
  stopPlayer();
  if (!path.empty() && !fs::exists(mediaPath(path))) return false;
  paused_ = false;
  playing_ = true;
  if (!opt_.audioPlayer.empty() && !path.empty()) {
    pid_t pid = fork();
    if (pid == 0) {
      std::string cmd = opt_.audioPlayer + " '" + mediaPath(path) + "' >/dev/null 2>&1";
      execl("/bin/sh", "sh", "-c", cmd.c_str(), (char*)nullptr);
      _exit(127);
    }
    playerPid_ = pid;
    return true;
  }
  uint32_t len = durationHintMs ? durationHintMs : 5000;  // library items: 5 s, like the virtual box
  remaining_ = (uint32_t)std::max(200.0, len / opt_.playbackSpeed);
  endsAt_ = ms() + remaining_;
  return true;
}

void HostHal::audioPause(bool paused) {
  if (paused == paused_ || !playing_) return;
  paused_ = paused;
  if (playerPid_ > 0) {
    kill(-playerPid_, paused ? SIGSTOP : SIGCONT);
    kill(playerPid_, paused ? SIGSTOP : SIGCONT);
  } else if (paused) {
    remaining_ = (int32_t)(endsAt_ - ms()) > 0 ? endsAt_ - ms() : 0;
  } else {
    endsAt_ = ms() + remaining_;
  }
}

void HostHal::stopPlayer() {
  if (playerPid_ > 0) {
    kill(playerPid_, SIGCONT);
    kill(playerPid_, SIGTERM);
    waitpid(playerPid_, nullptr, 0);
    playerPid_ = 0;
  }
}

void HostHal::audioStop() {
  stopPlayer();
  playing_ = paused_ = false;
}

bool HostHal::audioBusy() {
  if (playing_ && !paused_ && playerPid_ == 0 && (int32_t)(ms() - endsAt_) >= 0) playing_ = false;
  return playing_ || paused_;
}

bool HostHal::playSound(Sound s) {
  stopPlayer();
  char line[64];
  snprintf(line, sizeof(line), "    ♪ %s", SOUND_NAMES[(int)s]);
  log(line);
  playing_ = true;
  paused_ = false;
  remaining_ = 400;
  endsAt_ = ms() + remaining_;
  return true;
}

// ================================================================= storage

bool HostHal::removeFile(const std::string& path) {
  if (path.empty()) return false;
  std::error_code ec;
  return fs::remove(mediaPath(path), ec);
}

bool HostHal::fileExists(const std::string& path) { return !path.empty() && fs::exists(mediaPath(path)); }

uint64_t HostHal::storageUsed() {
  uint64_t n = 0;
  std::error_code ec;
  for (auto& e : fs::recursive_directory_iterator(opt_.dataDir + "/media", ec))
    if (e.is_regular_file(ec)) n += e.file_size(ec);
  return n;
}

bool HostHal::loadState(std::string& json) {
  if (!fs::exists(opt_.dataDir + "/box.json")) return false;
  json = readAll(opt_.dataDir + "/box.json");
  return true;
}

bool HostHal::saveState(const std::string& json) {
  std::string tmp = opt_.dataDir + "/box.json.tmp";
  {
    std::ofstream out(tmp, std::ios::binary);
    out << json;
    if (!out) return false;
  }
  fs::rename(tmp, opt_.dataDir + "/box.json");
  return true;
}

// ================================================================= network

void HostHal::wifiJoin(const std::string& ssid, const std::string& pass) {
  ssid_ = ssid;
  joining_ = true;
  joinDoneAt_ = ms() + 600;
  joinOk_ = !ssid.empty() && pass.size() >= 8;  // same rule as the virtual box: WPA2 needs 8+ characters
}

WifiState HostHal::wifiState() {
  if (ssid_.empty()) return WifiState::Off;
  if (wifiForcedDown_) return WifiState::Failed;
  if (joining_ && (int32_t)(ms() - joinDoneAt_) < 0) return WifiState::Joining;
  joining_ = false;
  return joinOk_ ? WifiState::Connected : WifiState::Failed;
}

std::string HostHal::rewrite(const std::string& url) const {
  if (opt_.cloudUrl.empty()) return url;
  size_t scheme = url.find("://");
  if (scheme == std::string::npos) return url;
  size_t path = url.find('/', scheme + 3);
  return opt_.cloudUrl + (path == std::string::npos ? "" : url.substr(path));
}

bool HostHal::netSubmit(const NetJob& job) {
  if (netState_.load() != 0) return false;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    job_ = job;
  }
  netState_ = 1;
  return true;
}

bool HostHal::netPoll(NetResult& out) {
  if (netState_.load() != 2) return false;
  std::lock_guard<std::mutex> lock(mutex_);
  out = std::move(result_);
  result_ = NetResult{};
  netState_ = 0;
  return true;
}

void HostHal::workerMain() {
  while (!quit_) {
    if (netState_.load() != 1) { usleep(2000); continue; }
    NetJob job;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      job = job_;
    }
    NetResult r;
    CURL* c = curl_easy_init();
    std::string url = job.kind == NetJob::Post ? rewrite(job.url) : job.url;
    curl_easy_setopt(c, CURLOPT_URL, url.c_str());
    curl_easy_setopt(c, CURLOPT_CONNECTTIMEOUT, 5L);
    curl_easy_setopt(c, CURLOPT_TIMEOUT, 30L);
    curl_easy_setopt(c, CURLOPT_USERAGENT, "MusicBox-sandbox");
    curl_slist* headers = nullptr;
    FILE* f = nullptr;
    std::string tmp = mediaPath(job.path) + ".part";
    if (job.kind == NetJob::Post) {
      headers = curl_slist_append(headers, "Content-Type: application/json");
      curl_easy_setopt(c, CURLOPT_HTTPHEADER, headers);
      curl_easy_setopt(c, CURLOPT_POSTFIELDS, job.body.c_str());
      curl_easy_setopt(c, CURLOPT_POSTFIELDSIZE, (long)job.body.size());
      curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, appendBody);
      curl_easy_setopt(c, CURLOPT_WRITEDATA, &r.body);
    } else {
      f = fopen(tmp.c_str(), "wb");
      curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, writeFile);
      curl_easy_setopt(c, CURLOPT_WRITEDATA, f);
    }
    CURLcode rc = f || job.kind == NetJob::Post ? curl_easy_perform(c) : CURLE_WRITE_ERROR;
    long status = 0;
    curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, &status);
    r.status = rc == CURLE_OK ? (int)status : -(int)rc;
    if (f) {
      fclose(f);
      std::error_code ec;
      if (r.status == 200) {
        r.bytes = (uint32_t)fs::file_size(tmp, ec);
        fs::rename(tmp, mediaPath(job.path), ec);
      } else {
        fs::remove(tmp, ec);
      }
    }
    curl_slist_free_all(headers);
    curl_easy_cleanup(c);
    {
      std::lock_guard<std::mutex> lock(mutex_);
      result_ = std::move(r);
    }
    netState_ = 2;
  }
}

// =============================================================== Bluetooth

void HostHal::bleAdvertise(bool on, bool claimed) {
  advertising_ = on;
  char line[96];
  snprintf(line, sizeof(line), "    [ble] advertising %s%s", on ? "on" : "off", on ? (claimed ? " (claimed)" : " (new box)") : "");
  log(line);
}

void HostHal::bleNotifyConfirm() { log("    [ble] notify confirm [0x01]"); }

void HostHal::bleNotifyStatus(uint8_t code) {
  char line[48];
  snprintf(line, sizeof(line), "    [ble] notify status [0x%02X]", code);
  log(line);
}

// ==================================================================== misc

void HostHal::log(const char* line) {
  time_t t = time(nullptr);
  struct tm lt;
  localtime_r(&t, &lt);
  printf("%02d:%02d:%02d %s\n", lt.tm_hour, lt.tm_min, lt.tm_sec, line);
  fflush(stdout);
}

void HostHal::restart() { std::exit(3); }

}  // namespace mb
