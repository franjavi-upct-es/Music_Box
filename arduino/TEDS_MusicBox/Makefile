# TEDS Music Box firmware · build, flash and watch the ESP32 with arduino-cli
#
#   make -C arduino/TEDS_MusicBox libs              install the ESP32 core + libraries (once)
#   make -C arduino/TEDS_MusicBox                   compile the Wi-Fi firmware (default MODE=wifi)
#   make -C arduino/TEDS_MusicBox build-all         compile both firmwares
#   make -C arduino/TEDS_MusicBox flash             compile + upload (PORT=/dev/ttyUSB0, found if omitted)
#   make -C arduino/TEDS_MusicBox flash FORMAT_FS=1 first Wi-Fi flash on a board: format the MP3 storage
#   make -C arduino/TEDS_MusicBox monitor           Serial Monitor at 115200 (Ctrl-C to quit)
#   make -C arduino/TEDS_MusicBox test              check the app terminal's command parser on this PC (g++)
#   MODE=bluetooth  the A2DP speaker firmware instead of Wi-Fi (no box_secrets.h needed)
#
# The Arduino IDE builds the same sketch: set TEDS_BLUETOOTH at the top of
# TEDS_MusicBox.ino and pick the partition scheme it names.

MODE ?= wifi
FORMAT_FS ?= 0
PORT ?= $(firstword $(wildcard /dev/ttyUSB* /dev/ttyACM*))
CORE := esp32:esp32@3.3.12
A2DP_TAG := v.1.8.2

ifeq ($(MODE),wifi)
  BLUETOOTH := 0
  PARTITIONS := no_ota
else ifeq ($(MODE),bluetooth)
  BLUETOOTH := 1
  PARTITIONS := huge_app
else
  $(error MODE must be wifi or bluetooth (got '$(MODE)'))
endif

FQBN := esp32:esp32:esp32:PartitionScheme=$(PARTITIONS)
BUILD := $(CURDIR)/../../build/teds_box/$(MODE)
FLAGS := compiler.cpp.extra_flags=-DTEDS_BLUETOOTH=$(BLUETOOTH) -DTEDS_FORMAT_FS=$(FORMAT_FS)

.PHONY: build build-all flash monitor libs test clean
build:
	@if [ "$(MODE)" = wifi ] && ! grep -qE '^#define BOX_WIFI_SSID "[^"]+"' box_secrets.h 2>/dev/null; then \
	  echo "Note: no Wi-Fi name in box_secrets.h, so this box will boot offline (copy box_secrets.example.h)."; fi
	arduino-cli compile --fqbn $(FQBN) --build-path $(BUILD) --build-property "$(FLAGS)" .

build-all:
	$(MAKE) build MODE=wifi
	$(MAKE) build MODE=bluetooth

flash: build
	@[ -n "$(PORT)" ] || { echo "No ESP32 found on /dev/ttyUSB* or /dev/ttyACM*: plug it in, or pass PORT=..." >&2; exit 1; }
	arduino-cli upload --fqbn $(FQBN) --input-dir $(BUILD) --port $(PORT)

monitor:
	@[ -n "$(PORT)" ] || { echo "No ESP32 found on /dev/ttyUSB* or /dev/ttyACM*: plug it in, or pass PORT=..." >&2; exit 1; }
	arduino-cli monitor --port $(PORT) --config baudrate=115200

libs:
	arduino-cli core install $(CORE)
	arduino-cli lib install ESP32Servo@6.0.0 MFRC522@1.4.12 RTClib@2.1.4 ESP8266Audio@2.4.3
	@[ -d $(HOME)/Arduino/libraries/ESP32-A2DP ] || git clone --depth 1 --branch $(A2DP_TAG) \
	  https://github.com/pschatzmann/ESP32-A2DP $(HOME)/Arduino/libraries/ESP32-A2DP

test:
	@mkdir -p $(CURDIR)/../../build/teds_box
	$(CXX) -std=c++17 -Wall -Wextra -Werror -o $(CURDIR)/../../build/teds_box/box_command_test test/box_command_test.cpp
	$(CURDIR)/../../build/teds_box/box_command_test

clean:
	rm -rf $(CURDIR)/../../build/teds_box
