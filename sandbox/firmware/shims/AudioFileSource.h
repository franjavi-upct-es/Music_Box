// Host shim of ESP8266Audio's AudioFileSource (the same virtual interface).
#pragma once
#include <cstdint>
class AudioFileSource {
 public:
  virtual ~AudioFileSource() {}
  virtual uint32_t read(void*, uint32_t) { return 0; }
  virtual bool seek(int32_t, int) { return false; }
  virtual bool close() { return false; }
  virtual bool isOpen() { return false; }
  virtual uint32_t getSize() { return 0; }
  virtual uint32_t getPos() { return 0; }
};
