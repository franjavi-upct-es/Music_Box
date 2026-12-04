# Music Box · one entry point for the server, the box and the phones.
#
#   make run PHONE=<emulator|android|iphone> BOX=<sim|real>
#
# PHONE  emulator  Android emulator on this laptop (no Bluetooth: BOX=sim only)
#        android   Android phone, by USB cable (LINK=usb, default) or on the
#                  same Wi-Fi as this laptop (LINK=wifi)
#        iphone    iPhone by USB cable, built on this laptop with
#                  omarchy-apple-dev (tool/install_ios.sh); the phone reaches
#                  the server over Wi-Fi
# BOX    sim       the virtual box in Docker (sandbox/box), set up over HTTP
#        real      the ESP32 box, set up over Bluetooth
#
# The server (Supabase in Docker) starts on its own when needed. `make` alone
# lists every target. Docs: sandbox/README.md, docs/CONNECTIVITY.md.

SHELL := bash
.SHELLFLAGS := -euo pipefail -c
.ONESHELL:
.SILENT:
.DEFAULT_GOAL := help
MAKEFLAGS += --no-print-directory

PHONE ?= emulator
BOX ?= sim
# Android phones only: usb (adb reverse, works whatever the Wi-Fi) or wifi.
LINK ?= usb
# Android only (an iPhone build from Linux is always release).
MODE ?= debug
AVD ?= Pixel_10_Pro_XL

SERVER := sandbox/server.sh
API_PORT := 54321
SIM_PORT := 8080
PACKAGE := com.musicbox.music_box
SIM := http://127.0.0.1:$(SIM_PORT)

# --------------------------------------------------------------------- help --
.PHONY: help
help:
	sed 's/^|//' <<'EOF'
	|Music Box
	|
	|  Run the app against the laptop server
	|    make run PHONE=emulator BOX=sim        Android emulator + virtual box (default)
	|    make run PHONE=android  BOX=sim        Android phone by USB + virtual box
	|    make run PHONE=android  BOX=real       Android phone by USB + ESP32 over Bluetooth
	|    make run PHONE=android  BOX=sim LINK=wifi   …the phone on the laptop's Wi-Fi instead of USB
	|    make run PHONE=iphone   BOX=sim        iPhone + virtual box
	|    make run PHONE=iphone   BOX=real       iPhone + ESP32 over Bluetooth
	|    make install PHONE=… BOX=…             same, but build + install + open (no hot reload)
	|    make which PHONE=… BOX=…               show what would be used, change nothing
	|    MODE=profile|release (Android), AVD=<name> (emulator)
	|
	|  Server (Supabase + virtual box in Docker, keeps running until down)
	|    make up | status | accounts | logs | down | wipe
	|    make firewall      only port 54321 reachable from the network (sudo)
	|
	|  Virtual box buttons (BOX=sim)
	|    make box-pair      hold Stop 3 s: pairing mode for 5 minutes
	|    make box-play      press Play (confirms pairing, plays new messages)
	|    make box-reset     factory reset (the app re-links it with "Pair again")
	|    make box-state     what the box knows right now
	|
	|  Demo for visitors (browser, sample data, no access to the server)
	|    make demo          clickable screens demo on port 8091 + QR code for its devtunnels link
	|    make demo-app      the same, with the real Flutter app built for the web (sample data)
	|    make demo LAN=1    …QR code for this laptop's Wi-Fi address instead
	|    make demo TUNNEL=1 …through a temporary cloudflared link instead
	|    make demo DEMO_URL=https://…   QR code for another address
	|
	|  Checks
	|    make doctor        server, network, connected phones
	|    make test          analyzer + Flutter tests + database tests
	|    make test-live     app ↔ running server (accounts, sign-in, errors)
	|    make e2e           full box journey (removes the box from its family)
	|    make qa            app ↔ both boxes ↔ server on a separate QA server (faults too; ~10 min)
	EOF

# ------------------------------------------------------------------- server --
.PHONY: up status accounts logs down wipe
up:
	$(SERVER) up
status accounts logs down wipe:
	$(SERVER) $@

# Starts the server unless it already answers and the app configs exist.
.PHONY: server
server:
	gateway=$$(curl -s -m 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:$(API_PORT)/auth/v1/health || true)
	if [[ "$$gateway" != 000 && -f config/supabase_lan.json && -f config/supabase_tunnel.json ]] \
	   && curl -fsS -m 3 -o /dev/null $(SIM)/state; then
	  exit 0
	fi
	echo "Starting the server (sandbox/server.sh up)…"
	$(SERVER) up >/dev/null
	echo "Server ready."

# The laptop's Wi-Fi address, as written by sandbox/server.sh.
lan_ip = $$(sed -n 's|.*"SUPABASE_URL": "http://\([^:"]*\).*|\1|p' config/supabase_lan.json)

.PHONY: _check
_check:
	case "$(PHONE)" in emulator|android|iphone) ;; *) echo "PHONE must be emulator, android or iphone (got '$(PHONE)')" >&2; exit 2 ;; esac
	case "$(BOX)" in sim|real) ;; *) echo "BOX must be sim or real (got '$(BOX)')" >&2; exit 2 ;; esac
	case "$(LINK)" in usb|wifi) ;; *) echo "LINK must be usb or wifi (got '$(LINK)')" >&2; exit 2 ;; esac
	if [[ "$(PHONE)" == emulator && "$(BOX)" == real ]]; then
	  echo "The Android emulator has no Bluetooth, so it can't set up a real box." >&2
	  echo "Use PHONE=android or PHONE=iphone with BOX=real, or BOX=sim on the emulator." >&2
	  exit 2
	fi
	if [[ "$(BOX)" == real ]]; then
	  echo "Note: the ESP32 firmware must implement docs/BOX_API.md (Bluetooth setup + device-sync);"
	  echo "      arduino/CodWifiSunet.ino doesn't yet (docs/CONNECTIVITY.md §3.5)."
	fi

# --------------------------------------------------------------------- run --
.PHONY: run install which
run: ACTION := run
install: ACTION := install
run install: _check server
	$(MAKE) _$(PHONE) ACTION=$(ACTION)

which: _check
	$(MAKE) _$(PHONE) ACTION=which

# Android emulator: 10.0.2.2 is this laptop.
.PHONY: _emulator
_emulator:
	dev=$$(adb devices | awk '$$1 ~ /^emulator-/ && $$2 == "device" {print $$1; exit}')
	if [[ -z "$$dev" && "$(ACTION)" != which ]]; then
	  $(MAKE) emulator
	  dev=$$(adb devices | awk '$$1 ~ /^emulator-/ && $$2 == "device" {print $$1; exit}')
	fi
	$(MAKE) _android_app DEV="$${dev:-<emulator $(AVD), started on demand>}" \
	  CONFIG=config/supabase_emulator.json SIM_URL=$(if $(filter sim,$(BOX)),http://10.0.2.2:$(SIM_PORT))

# Android phone: by USB, adb reverse makes the phone's 127.0.0.1 this laptop,
# so it works on any network (and with the firewall on). By Wi-Fi it uses
# the laptop's address.
.PHONY: _android
_android:
	dev=$$(adb devices | awk 'NR > 1 && $$2 == "device" && $$1 !~ /^emulator-/ {print $$1; exit}')
	if [[ -z "$$dev" ]]; then
	  if [[ "$(ACTION)" == which ]]; then dev="<no Android phone connected>"
	  else
	    echo "No Android phone found. Plug it in with USB debugging on (Settings → Developer options)" >&2
	    echo "and accept the prompt on the phone, then check with: adb devices" >&2
	    exit 1
	  fi
	fi
	if [[ "$(LINK)" == usb ]]; then
	  if [[ "$(ACTION)" != which ]]; then
	    adb -s "$$dev" reverse tcp:$(API_PORT) tcp:$(API_PORT) >/dev/null
	    [[ "$(BOX)" == sim ]] && adb -s "$$dev" reverse tcp:$(SIM_PORT) tcp:$(SIM_PORT) >/dev/null
	    echo "adb reverse: the phone's 127.0.0.1:$(API_PORT)$(if $(filter sim,$(BOX)), and :$(SIM_PORT)) lead to this laptop"
	  fi
	  config=config/supabase_tunnel.json; sim=http://127.0.0.1:$(SIM_PORT)
	else
	  config=config/supabase_lan.json; sim="http://$(lan_ip):$(SIM_PORT)"
	fi
	[[ "$(BOX)" == sim ]] || sim=
	$(MAKE) _android_app DEV="$$dev" CONFIG=$$config SIM_URL="$$sim"

.PHONY: _android_app
_android_app:
	defines=(--dart-define-from-file=$(CONFIG))
	[[ -n "$(SIM_URL)" ]] && defines+=(--dart-define=BOX_SIM_URL=$(SIM_URL))
	$(MAKE) _summary DEV="$(DEV)" CONFIG=$(CONFIG) SETUP="$(if $(SIM_URL),virtual box at $(SIM_URL) (HTTP instead of Bluetooth),Bluetooth)"
	case "$(ACTION)" in
	  which) ;;
	  run) flutter run -d "$(DEV)" --$(MODE) "$${defines[@]}" ;;
	  install)
	    flutter build apk --$(MODE) "$${defines[@]}"
	    adb -s "$(DEV)" install -r build/app/outputs/flutter-apk/app-$(MODE).apk
	    adb -s "$(DEV)" shell monkey -p $(PACKAGE) -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
	    echo "Installed and opened on $(DEV)." ;;
	esac

# iPhone: no adb reverse on iOS, so it always uses the laptop's Wi-Fi
# address. Built in release mode on Linux and installed with xtool.
.PHONY: _iphone
_iphone:
	dev=$$(idevice_id -l 2>/dev/null | head -n 1 || true)
	if [[ -z "$$dev" ]]; then
	  if [[ "$(ACTION)" == which ]]; then dev="<no iPhone connected>"
	  else
	    echo "No iPhone found. Plug it in by USB, unlock it and tap Trust, then check with: idevice_id -l" >&2
	    exit 1
	  fi
	fi
	sim=; [[ "$(BOX)" == sim ]] && sim="http://$(lan_ip):$(SIM_PORT)"
	$(MAKE) _summary DEV="$$dev" CONFIG=config/supabase_lan.json \
	  SETUP="$$([[ -n $$sim ]] && echo "virtual box at $$sim (HTTP instead of Bluetooth)" || echo Bluetooth)"
	[[ "$(ACTION)" == which ]] && exit 0
	echo "The iPhone must be on the same Wi-Fi as this laptop ($(lan_ip)). Allow \"Local Network\" when the app asks."
	[[ -n "$$sim" ]] && echo "With the firewall on, port $(SIM_PORT) must stay open: make firewall BOX=sim PHONE=iphone"
	CONFIG=config/supabase_lan.json tool/install_ios.sh $${sim:+BOX_SIM_URL=$$sim}

.PHONY: _summary
_summary:
	box_url=$$(sed -n 's|.*"BOX_SERVER_URL": "\([^"]*\)".*|\1|p' $(CONFIG) 2>/dev/null || true)
	app_url=$$(sed -n 's|.*"SUPABASE_URL": "\([^"]*\)".*|\1|p' $(CONFIG) 2>/dev/null || true)
	echo "Phone       $(PHONE): $(DEV)"
	echo "App server  $${app_url:-?} ($(CONFIG))"
	echo "Box server  $${box_url:-?} (sent to the box during setup)"
	echo "Box setup   $(SETUP)"

# Starts the Android emulator and waits until it has booted.
.PHONY: emulator
emulator:
	if adb devices | grep -q '^emulator-.*device$$'; then echo "Emulator already running."; exit 0; fi
	echo "Starting the $(AVD) emulator…"
	flutter emulators --launch $(AVD) >/dev/null
	adb wait-for-device
	until [[ "$$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == 1 ]]; do sleep 2; done
	echo "Emulator ready."

# ------------------------------------------------------------- virtual box --
.PHONY: box-pair box-play box-reset box-state
box-pair:
	curl -fsS -X POST $(SIM)/buttons/stop-hold; echo
box-play:
	curl -fsS -X POST $(SIM)/buttons/play; echo
box-reset:
	curl -fsS -X POST $(SIM)/reset; echo
	echo "Box wiped. In the app: More → Connection → Pair again (then make box-pair, make box-play)."
box-state:
	curl -fsS $(SIM)/state | python3 -c '
	import json, sys
	d = json.load(sys.stdin)
	cloud = d.get("cloud") or {}
	print("setup status :", d.get("provision_status"), "(5 = ready)")
	print("wifi         :", d.get("wifi"))
	print("server       :", cloud.get("from_app") or "not linked")
	print("last sync    :", d.get("last_sync"))
	print("messages     :", [(m["title"], "played" if m["played"] else "new") for m in d.get("messages", [])])'

# ---------------------------------------------------------------- firewall --
# Port 8080 (virtual box) stays open only when a phone reaches it over Wi-Fi.
.PHONY: firewall firewall-off
firewall:
	block="54320:54329 8080"
	if [[ "$(BOX)" == sim && ( "$(PHONE)" == iphone || ( "$(PHONE)" == android && "$(LINK)" == wifi ) ) ]]; then
	  block="54320:54329"
	fi
	sudo env BLOCK_PORTS="$$block" sandbox/lan-firewall.sh apply
firewall-off:
	sudo sandbox/lan-firewall.sh remove

# -------------------------------------------------------------------- demo --
# The design's screens in a phone shell (demo/, from demo/design.html), or
# with demo-app the Flutter app with sample data. Served read-only, with a
# QR code (build/demo_qr.png); neither contacts the server: tool/demo.sh.
# DEMO_URL is the forwarded address of DEMO_PORT (VS Code → Ports). Its
# visibility must be Public, or visitors are asked to sign in.
DEMO_PORT ?= 8091
DEMO_URL ?= https://d43qzvw7-8091.eun1.devtunnels.ms/
.PHONY: demo demo-app
demo:
	url="$(DEMO_URL)"
	[[ "$${LAN:-}" == 1 || "$${TUNNEL:-}" == 1 ]] && url=
	DEMO_PORT=$(DEMO_PORT) DEMO_URL="$$url" tool/demo.sh
demo-app:
	$(MAKE) demo APP=flutter

# ------------------------------------------------------------------ checks --
.PHONY: doctor test test-live e2e qa
doctor:
	echo "== Server"
	if [[ -f config/supabase_lan.json ]]; then
	  ip=$(lan_ip)
	  now=$$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($$i == "src") print $$(i + 1)}')
	  echo "  laptop address in the configs: $$ip (now: $${now:-offline})"
	  [[ -n "$$now" && "$$now" != "$$ip" ]] && echo "  ! the address changed: run make up to rewrite the configs, then rebuild the app"
	fi
	$(SERVER) status 2>&1 | sed -n '/Where to reach it/,/Studio/p' || echo "  stopped (make up)"
	echo "== Virtual box"
	curl -fsS -m 3 $(SIM)/state >/dev/null 2>&1 && $(MAKE) box-state | sed 's/^/  /' || echo "  not running"
	echo "== Phones"
	adb devices | awk 'NR > 1 && NF {print "  android " $$1 " (" $$2 ")"}'
	idevice_id -l 2>/dev/null | sed 's/^/  iphone  /' || true
	command -v idevice_id >/dev/null || echo "  (install libimobiledevice to detect iPhones)"

test:
	flutter analyze --no-fatal-infos lib test
	flutter test
	[[ -d supabase/tests/node_modules ]] || (cd supabase/tests && npm ci --silent)
	cd supabase/tests && npm test

test-live: server
	flutter test --run-skipped --tags live --dart-define-from-file=config/supabase_lan.json test/live_server_test.dart

e2e: server
	echo "sandbox/e2e.ts resets the virtual box and deletes box MB-4F21 from whichever family has it,"
	echo "with its messages and settings."
	if [[ "$${YES:-}" != 1 ]]; then read -r -p "Continue? [y/N] " ok; [[ "$$ok" == [yY] ]] || exit 1; fi
	deno run -A sandbox/e2e.ts

# Its own Supabase stack on 56321 (sandbox/qa/README.md): the main server is untouched.
qa:
	sandbox/qa/run.sh all
