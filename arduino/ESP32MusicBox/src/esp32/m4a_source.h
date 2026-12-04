// Music Box · .m4a (MP4 container) -> ADTS AAC stream
//
// The app records voice messages as AAC-LC inside an MP4 container (.m4a).
// ESP8266Audio's AAC decoder (Helix) only reads ADTS streams, so this source
// reads the MP4's sample tables (stsd/esds, stsz, stsc, stco/co64) and hands
// the decoder each AAC frame with an ADTS header in front. It reads the
// tables from the file as it goes, so long recordings need no extra RAM.
#pragma once

#if defined(ARDUINO_ARCH_ESP32)

#include <AudioFileSource.h>
#include <FS.h>

namespace mb
{

  class M4aSource : public AudioFileSource
  {
  public:
    M4aSource(fs::FS &fs, const char *path);
    ~M4aSource() override { close(); }

    bool ok() const { return ok_; } // false: not an AAC .m4a we can read

    uint32_t read(void *data, uint32_t len) override;
    bool seek(int32_t, int) override { return false; }
    bool close() override;
    bool isOpen() override { return ok_ && data_; }
    uint32_t getSize() override { return fileSize_; }
    uint32_t getPos() override { return pos_; }

  private:
    File data_, table_;
    bool ok_ = false;
    uint32_t fileSize_ = 0, pos_ = 0;

    // AudioSpecificConfig
    uint8_t objectType_ = 2, freqIndex_ = 4, channels_ = 1;

    // sample tables (file offsets of their entries)
    uint32_t sampleCount_ = 0, constSampleSize_ = 0, stszEntries_ = 0;
    uint32_t stscCount_ = 0, stscEntries_ = 0;
    uint32_t chunkCount_ = 0, chunkEntries_ = 0;
    bool co64_ = false;

    // where we are
    uint32_t sample_ = 0, chunk_ = 0, sampleInChunk_ = 0, samplesPerChunk_ = 0, stscIndex_ = 0;
    uint64_t offset_ = 0; // file offset of the next sample's bytes
    uint8_t header_[7];
    uint8_t headerPos_ = 7;   // 7 = header sent
    uint32_t sampleLeft_ = 0; // bytes of the current sample still to send

    uint32_t u32(File &f, uint64_t at);
    uint64_t u64(File &f, uint64_t at);
    bool parse(uint64_t start, uint64_t end, int depth, bool &sound);
    bool parseStsd(uint64_t start, uint64_t end);
    bool nextSample();
    void enterChunk();
  };

} // namespace mb

#endif
