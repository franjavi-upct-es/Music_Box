// Music Box · DS3231 real-time clock (I2C, SDA 21 / SCL 22)
//
// Keeps UTC while the box is unplugged (coin cell). Read at boot, written
// whenever NTP or the server corrects the clock. The box converts to local
// time with its time zone.
#pragma once

#if defined(ARDUINO_ARCH_ESP32)

#include <Arduino.h>

namespace mb {

class Ds3231 {
 public:
  bool begin(int sda, int scl);
  bool present() const { return present_; }
  bool lostPower();               // the oscillator stopped (no battery while unpowered)
  bool read(uint32_t& unixUtc);
  bool write(uint32_t unixUtc);   // also clears the "lost power" flag

 private:
  static constexpr uint8_t ADDRESS = 0x68;
  bool present_ = false;
  bool readRegs(uint8_t reg, uint8_t* out, uint8_t n);
  bool writeRegs(uint8_t reg, const uint8_t* data, uint8_t n);
};

}  // namespace mb

#endif
