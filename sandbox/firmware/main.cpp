// Music Box sandbox · the ESP32 firmware's box logic, running on the laptop
//
// Same HTTP API as the Deno virtual box (sandbox/box/main.ts), so the app
// (built with BOX_SIM_URL), the Makefile's box-* targets and sandbox/e2e.ts
// work with it unchanged, plus the hardware this firmware adds:
//
//   GET  /                         control page (mood buttons, LEDs, clock, routines, log)
//   GET  /state                    everything the box knows
//   POST /buttons/play             "Play" (= short press of the middle button)
//   POST /buttons/stop             "Stop" (the Deno box's Stop; this box has no hold gesture)
//   POST /buttons/stop-hold        pairing mode right away
//   POST /buttons/mood/{1,2,3}     physical press of a mood button (150 ms)
//   POST /buttons/hold/{1,2,3}     physical press held 1.7 s (still just a press)
//   POST /buttons/pair-combo       physical hold of BT1 + BT3 (3.3 s)
//   POST /sync                     sync now and wait for the answer
//   POST /reset                    factory reset
//   POST /play/{message|audio}/ID  play one item
//   POST /rtc  {"shift_s":N} | {"lost_power":true}
//   POST /knob {"value":0..100|-1}       POT1, volume (-1 = no knob: max_volume)
//   POST /feeling {"value":0..100}       POT2, how strong the feeling is
//   POST /nfc/tap {"uid":"04:A3:5B:1C"}  a card / disk is put on the RC522
//   POST /nfc/lift                       ...and taken off
//   POST /wifi {"up":false}
//   GET  /ble/advert|confirm|identity|wifi_scan|status, POST /ble/provision
//
// Environment: PORT (8081), HOST (0.0.0.0), DATA_DIR (box-data), SERIAL (MB-4F21),
// CLAIM_CODE (CLAIM-1234), CLOUD_URL (http://127.0.0.1:54321),
// SYNC_INTERVAL_SECONDS (10), MESSAGE_LIFETIME_SECONDS (120), PLAYBACK_SPEED (1),
// BOX_TZ (CET-1CEST,M3.5.0,M10.5.0/3), AUTO_PLAY (1: messages play when they arrive), AUDIO_PLAYER, RTC_LOST (0),
// STORAGE_TOTAL_BYTES (8 GiB; 1966080 = the ESP32 LittleFS partition).
#define ARDUINOJSON_ENABLE_STD_STRING 1
#include <ArduinoJson.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

#include "core/box_core.h"
#include "host_hal.h"
#include "page.h"

namespace {

std::string env(const char* k, const char* d) {
  const char* v = getenv(k);
  return v && *v ? v : d;
}

mb::HostHal* hal = nullptr;
mb::BoxCore* box = nullptr;
volatile sig_atomic_t running = 1;

struct Request {
  std::string method, path, body;
};

struct Response {
  int status = 200;
  std::string type = "application/json";
  std::string body;
};

Response json(const std::string& body, int status = 200) { return {status, "application/json", body}; }
Response jerror(const char* msg, int status) {
  return json(std::string("{\"error\":\"") + msg + "\"}", status);
}

void pump(uint32_t ms) {
  uint32_t end = hal->ms() + ms;
  while ((int32_t)(end - hal->ms()) > 0) {
    hal->loop();
    box->update();
    usleep(2000);
  }
}

std::string stateWithHost() {
  JsonDocument d;
  deserializeJson(d, box->stateJson());
  d["config"]["playback_speed"] = hal->options().playbackSpeed;
  d["config"]["cloud_url"] = hal->options().cloudUrl;
  d["config"]["audio_player"] = hal->options().audioPlayer;
  d["host"]["advertising"] = hal->advertising();
  d["host"]["knob"] = hal->volumeKnob();
  d["host"]["feeling_knob"] = hal->feelingKnob();
  d["host"]["motor"] = hal->motor();
  d["host"]["volume_out"] = hal->volume();
  d["host"]["wifi_state"] = (int)hal->wifiState();
  std::string out;
  serializeJson(d, out);
  return out;
}

Response route(const Request& rq) {
  const std::string& p = rq.path;
  const bool get = rq.method == "GET", post = rq.method == "POST";
  JsonDocument body;
  if (!rq.body.empty()) deserializeJson(body, rq.body);

  if (get && p == "/") return {200, "text/html; charset=utf-8", PAGE};
  if (get && p == "/state") return json(stateWithHost());

  // ------------------------------------------------------------- buttons --
  if (post && p == "/buttons/play") { box->onShort(1); return json("{\"ok\":true}"); }
  if (post && p == "/buttons/stop") { box->onLong(1); return json("{\"ok\":true}"); }
  if (post && p == "/buttons/stop-hold") { box->startPairing(); return json("{\"ok\":true}"); }
  if (post && p.rfind("/buttons/mood/", 0) == 0) {
    int n = atoi(p.c_str() + 14);
    if (n < 1 || n > 3) return jerror("button 1..3", 400);
    hal->press(n - 1, 150);
    pump(260);  // let the debouncer see the press and the release
    return json("{\"ok\":true}");
  }
  if (post && p.rfind("/buttons/hold/", 0) == 0) {
    int n = atoi(p.c_str() + 14);
    if (n < 1 || n > 3) return jerror("button 1..3", 400);
    hal->press(n - 1, 1700);
    pump(1800);
    return json("{\"ok\":true}");
  }
  if (post && p == "/buttons/pair-combo") {
    hal->press(0, 3300);
    hal->press(2, 3300);
    pump(3400);
    return json("{\"ok\":true}");
  }
  if (post && p == "/sync") {
    uint32_t before = box->syncCount();
    box->requestSync();
    uint32_t end = hal->ms() + 20000;
    while (box->syncCount() == before && (int32_t)(end - hal->ms()) > 0) pump(10);
    JsonDocument s;
    deserializeJson(s, box->stateJson());
    JsonDocument out;
    out["ok"] = s["last_sync"]["ok"] | false;
    out["last_sync"] = s["last_sync"];
    std::string o;
    serializeJson(out, o);
    return json(o);
  }
  if (post && p == "/reset") { box->factoryReset(); return json("{\"ok\":true}"); }
  if (post && p.rfind("/play/", 0) == 0) {
    std::string rest = p.substr(6);
    size_t slash = rest.find('/');
    if (slash == std::string::npos) return jerror("not found", 404);
    std::string kind = rest.substr(0, slash), id = rest.substr(slash + 1);
    return box->playById(kind, id) ? json("{\"ok\":true}") : jerror("not on the box", 404);
  }

  // ------------------------------------------------ simulated hardware --
  if (post && p == "/rtc") {
    if (body["lost_power"] | false) hal->rtcLoseBattery();
    if (body["shift_s"].is<long long>()) hal->shiftClock(body["shift_s"].as<long long>());
    return json(stateWithHost());
  }
  if (post && p == "/knob") { hal->setKnob(body["value"] | -1); return json("{\"ok\":true}"); }
  if (post && p == "/feeling") {
    hal->setFeeling(body["value"] | 50);
    pump(50);
    return json("{\"ok\":true}");
  }
  if (post && p == "/nfc/lift") {
    if (!hal->liftCard()) return jerror("nothing on the reader", 409);
    pump(50);
    return json(stateWithHost());
  }
  if (post && p == "/nfc/tap") {
    std::string uid = body["uid"] | "";
    if (uid.empty()) return jerror("uid", 400);
    hal->tapCard(uid);
    pump(50);
    return json(stateWithHost());
  }
  if (post && p == "/wifi") { hal->setWifiUp(body["up"] | true); return json("{\"ok\":true}"); }

  // -------------------------------------- Bluetooth setup, over HTTP --
  if (get && p == "/ble/advert") {
    if (!box->inPairing()) return jerror("not_advertising", 404);
    JsonDocument d;
    d["name"] = "Music Box " + box->serial();
    d["serial"] = box->serial();
    d["claimed"] = box->claimed();
    d["rssi"] = -50;
    std::string o;
    serializeJson(d, o);
    return json(o);
  }
  if (get && p == "/ble/confirm")
    return json(std::string("{\"confirmed\":") + (box->inPairing() && box->pairingConfirmed() ? "true" : "false") + "}");
  if (get && p == "/ble/identity") {
    if (!box->inPairing() || !box->pairingConfirmed()) return jerror("press a button on the box to confirm", 403);
    return json(box->identityJson());
  }
  if (get && p == "/ble/wifi_scan")
    return json("[{\"ssid\":\"Casa_Maria\",\"rssi\":-48,\"secure\":true},{\"ssid\":\"Casa_Maria_5G\",\"rssi\":-63,"
                "\"secure\":true},{\"ssid\":\"Vecinos_2G\",\"rssi\":-82,\"secure\":true}]");
  if (post && p == "/ble/provision") {
    if (!box->inPairing() || !box->pairingConfirmed()) return jerror("not paired", 403);
    box->provision(rq.body);
    return json("{\"ok\":true}");
  }
  if (get && p == "/ble/status") return json("{\"code\":" + std::to_string(box->provisionStatus()) + "}");

  return jerror("not found", 404);
}

// ------------------------------------------------------- tiny HTTP server --

bool readRequest(int fd, Request& rq) {
  std::string data;
  char buf[4096];
  size_t headerEnd = std::string::npos;
  size_t want = 0;
  for (int spins = 0; spins < 400; spins++) {
    ssize_t n = recv(fd, buf, sizeof(buf), 0);
    if (n > 0) {
      data.append(buf, (size_t)n);
      if (headerEnd == std::string::npos && (headerEnd = data.find("\r\n\r\n")) != std::string::npos) {
        std::string lower = data.substr(0, headerEnd);
        for (auto& c : lower) c = (char)tolower((unsigned char)c);
        size_t cl = lower.find("content-length:");
        want = headerEnd + 4 + (cl == std::string::npos ? 0 : (size_t)atol(lower.c_str() + cl + 15));
      }
      if (headerEnd != std::string::npos && data.size() >= want) break;
    } else if (n == 0) {
      break;
    } else {
      usleep(5000);
    }
  }
  if (headerEnd == std::string::npos) return false;
  size_t sp1 = data.find(' '), sp2 = data.find(' ', sp1 + 1);
  if (sp1 == std::string::npos || sp2 == std::string::npos) return false;
  rq.method = data.substr(0, sp1);
  rq.path = data.substr(sp1 + 1, sp2 - sp1 - 1);
  rq.path = rq.path.substr(0, rq.path.find('?'));
  rq.body = data.substr(headerEnd + 4);
  return true;
}

void sendResponse(int fd, const Response& r) {
  const char* reason = r.status == 200 ? "OK" : r.status == 404 ? "Not Found" : r.status == 403 ? "Forbidden" : "Error";
  std::string head = "HTTP/1.1 " + std::to_string(r.status) + " " + reason + "\r\nContent-Type: " + r.type +
                     "\r\nContent-Length: " + std::to_string(r.body.size()) +
                     "\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: content-type\r\n"
                     "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\nConnection: close\r\n\r\n";
  std::string all = head + r.body;
  size_t off = 0;
  while (off < all.size()) {
    ssize_t n = send(fd, all.data() + off, all.size() - off, MSG_NOSIGNAL);
    if (n <= 0) break;
    off += (size_t)n;
  }
}

}  // namespace

int main() {
  signal(SIGINT, [](int) { running = 0; });
  signal(SIGTERM, [](int) { running = 0; });
  setvbuf(stdout, nullptr, _IOLBF, 0);

  mb::HostOptions opt;
  opt.dataDir = env("DATA_DIR", "box-data");
  opt.cloudUrl = env("CLOUD_URL", "http://127.0.0.1:54321");
  if (!env("STORAGE_TOTAL_BYTES", "").empty()) opt.storageTotal = strtoull(env("STORAGE_TOTAL_BYTES", "").c_str(), nullptr, 10);
  opt.playbackSpeed = atof(env("PLAYBACK_SPEED", "1").c_str());
  opt.audioPlayer = env("AUDIO_PLAYER", "");
  opt.rtcLost = env("RTC_LOST", "0") == "1";
  hal = new mb::HostHal(opt);

  static std::string tz = env("BOX_TZ", "CET-1CEST,M3.5.0,M10.5.0/3");
  mb::CoreConfig cfg;
  cfg.firmware = "esp32-1.0.0-sandbox";
  cfg.defaultTimezone = tz.c_str();
  cfg.syncIntervalMs = (uint32_t)atoi(env("SYNC_INTERVAL_SECONDS", "10").c_str()) * 1000;
  cfg.messageLifetimeS = (uint32_t)atoi(env("MESSAGE_LIFETIME_SECONDS", "120").c_str());
  cfg.autoPlayMessages = env("AUTO_PLAY", "1") == "1";
  box = new mb::BoxCore(*hal, cfg, env("SERIAL", "MB-4F21"), env("CLAIM_CODE", "CLAIM-1234"));
  box->begin();

  int port = atoi(env("PORT", "8081").c_str());
  int srv = socket(AF_INET, SOCK_STREAM, 0);
  int one = 1;
  setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
  sockaddr_in addr{};
  addr.sin_family = AF_INET;
  addr.sin_port = htons((uint16_t)port);
  inet_pton(AF_INET, env("HOST", "0.0.0.0").c_str(), &addr.sin_addr);
  if (bind(srv, (sockaddr*)&addr, sizeof(addr)) != 0 || listen(srv, 16) != 0) {
    perror("listen");
    return 1;
  }
  fcntl(srv, F_SETFL, O_NONBLOCK);
  printf("firmware sandbox: box %s on http://%s:%d · cloud %s · data %s\n", box->serial().c_str(),
         env("HOST", "0.0.0.0").c_str(), port, opt.cloudUrl.c_str(), opt.dataDir.c_str());

  while (running) {
    hal->loop();
    box->update();
    pollfd pfd{srv, POLLIN, 0};
    if (poll(&pfd, 1, 5) > 0) {
      int fd = accept(srv, nullptr, nullptr);
      if (fd >= 0) {
        fcntl(fd, F_SETFL, O_NONBLOCK);
        Request rq;
        if (readRequest(fd, rq)) {
          Response r = rq.method == "OPTIONS" ? Response{200, "text/plain", ""} : route(rq);
          sendResponse(fd, r);
        }
        close(fd);
      }
    }
  }
  printf("firmware sandbox: stopping\n");
  return 0;
}
