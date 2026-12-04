# Music Box sandbox · build the ESP32 firmware's box logic for this laptop
#
#   make -C sandbox/firmware            simulator (build/box-sim) + unit tests (build/unit-tests)
#   make -C sandbox/firmware test       run the unit tests (and the .m4a check, if ffmpeg is installed)
#   make -C sandbox/firmware run        run the simulator on :8081 (data in sandbox/firmware/box-data)
#   make -C sandbox/firmware esp32      compile the real firmware for the ESP32 (arduino-cli)
#
# Needs g++ (C++17), libcurl and ArduinoJson 7 (arduino-cli lib install ArduinoJson).

FIRMWARE := ../../arduino/ESP32MusicBox
ARDUINOJSON ?= $(HOME)/Arduino/libraries/ArduinoJson/src
CXXFLAGS ?= -std=c++17 -O1 -g -Wall -Wextra -Wno-unused-parameter
INCLUDES := -I$(FIRMWARE)/src -I$(ARDUINOJSON) -I.
CORE := $(FIRMWARE)/src/core/box_core.cpp
CORE_H := $(wildcard $(FIRMWARE)/src/core/*.h)
FQBN ?= esp32:esp32:esp32:PartitionScheme=no_ota

.PHONY: all test run esp32 clean
all: build/box-sim build/unit-tests build/m4a-test

build/box-sim: main.cpp host_hal.cpp host_hal.h page.h $(CORE) $(CORE_H) | build
	$(CXX) $(CXXFLAGS) $(INCLUDES) main.cpp host_hal.cpp $(CORE) -o $@ $$(pkg-config --libs libcurl) -lpthread

build/unit-tests: unit_tests.cpp $(CORE) $(CORE_H) | build
	$(CXX) $(CXXFLAGS) $(INCLUDES) unit_tests.cpp $(CORE) -o $@

# The ESP32's .m4a reader, built against small stand-ins for the Arduino file classes (shims/).
build/m4a-test: m4a_test.cpp $(FIRMWARE)/src/esp32/m4a_source.cpp $(FIRMWARE)/src/esp32/m4a_source.h | build
	$(CXX) $(CXXFLAGS) -DARDUINO_ARCH_ESP32 -Ishims -I$(FIRMWARE)/src m4a_test.cpp $(FIRMWARE)/src/esp32/m4a_source.cpp -o $@

build:
	mkdir -p build

test: build/unit-tests build/m4a-test
	./build/unit-tests
	@if command -v ffmpeg >/dev/null; then ./m4a_check.sh; else echo "(ffmpeg not installed: .m4a check skipped)"; fi

run: build/box-sim
	DATA_DIR=box-data ./build/box-sim

esp32:
	arduino-cli compile --fqbn $(FQBN) $(FIRMWARE)

clean:
	rm -rf build
