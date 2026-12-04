// Music Box · DS3231 driver (Wire). See ds3231.h.
#if defined(ARDUINO_ARCH_ESP32)

#include "ds3231.h"

#include <Wire.h>

#include "../core/box_core.h"  // daysFromCivil

namespace mb {

namespace {
uint8_t bcd(uint8_t v) { return (uint8_t)((v / 10) << 4 | (v % 10)); }
uint8_t unbcd(uint8_t v) { return (uint8_t)((v >> 4) * 10 + (v & 0x0F)); }
}  // namespace

bool Ds3231::readRegs(uint8_t reg, uint8_t* out, uint8_t n) {
  Wire.beginTransmission(ADDRESS);
  Wire.write(reg);
  if (Wire.endTransmission(false) != 0) return false;
  if (Wire.requestFrom((int)ADDRESS, (int)n) != n) return false;
  for (uint8_t i = 0; i < n; i++) out[i] = (uint8_t)Wire.read();
  return true;
}

bool Ds3231::writeRegs(uint8_t reg, const uint8_t* data, uint8_t n) {
  Wire.beginTransmission(ADDRESS);
  Wire.write(reg);
  Wire.write(data, n);
  return Wire.endTransmission() == 0;
}

bool Ds3231::begin(int sda, int scl) {
  if (sda < 0 || scl < 0) return present_ = false;
  Wire.begin(sda, scl, 100000);
  uint8_t status;
  present_ = readRegs(0x0F, &status, 1);
  return present_;
}

bool Ds3231::lostPower() {
  uint8_t status = 0;
  if (!present_ || !readRegs(0x0F, &status, 1)) return true;
  return status & 0x80;  // OSF: the oscillator stopped at some point
}

bool Ds3231::read(uint32_t& unixUtc) {
  uint8_t r[7];
  if (!present_ || !readRegs(0x00, r, 7)) return false;
  int sec = unbcd(r[0] & 0x7F), min = unbcd(r[1] & 0x7F), hour;
  if (r[2] & 0x40) {  // 12-hour mode (never set by us, but be safe)
    hour = unbcd(r[2] & 0x1F) % 12 + ((r[2] & 0x20) ? 12 : 0);
  } else {
    hour = unbcd(r[2] & 0x3F);
  }
  int day = unbcd(r[4] & 0x3F), month = unbcd(r[5] & 0x1F), year = 2000 + unbcd(r[6]) + ((r[5] & 0x80) ? 100 : 0);
  if (month < 1 || month > 12 || day < 1 || day > 31) return false;
  int64_t t = BoxCore::daysFromCivil(year, (unsigned)month, (unsigned)day) * 86400 + hour * 3600 + min * 60 + sec;
  unixUtc = (uint32_t)t;
  return true;
}

bool Ds3231::write(uint32_t unixUtc) {
  if (!present_) return false;
  int64_t days = unixUtc / 86400;
  uint32_t secs = unixUtc % 86400;
  // civil date from days (same algorithm as BoxCore::formatIso)
  int64_t z = days + 719468;
  int64_t era = z / 146097;
  unsigned doe = (unsigned)(z - era * 146097);
  unsigned yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
  int year = (int)(yoe + era * 400);
  unsigned doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
  unsigned mp = (5 * doy + 2) / 153;
  unsigned d = doy - (153 * mp + 2) / 5 + 1;
  unsigned m = mp < 10 ? mp + 3 : mp - 9;
  year += m <= 2;
  uint8_t weekday = (uint8_t)((days + 4) % 7 + 1);  // 1970-01-01 was a Thursday; DS3231 wants 1..7
  uint8_t r[7] = {bcd(secs % 60), bcd(secs / 60 % 60), bcd(secs / 3600), weekday, bcd((uint8_t)d),
                  (uint8_t)(bcd((uint8_t)m) | (year >= 2100 ? 0x80 : 0)), bcd((uint8_t)(year % 100))};
  if (!writeRegs(0x00, r, 7)) return false;
  uint8_t status = 0;
  if (readRegs(0x0F, &status, 1)) {
    status &= (uint8_t)~0x80;  // clear OSF: the time is valid again
    writeRegs(0x0F, &status, 1);
  }
  return true;
}

}  // namespace mb

#endif
