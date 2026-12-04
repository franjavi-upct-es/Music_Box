// Music Box · .m4a -> ADTS. See m4a_source.h.
#if defined(ARDUINO_ARCH_ESP32)

#include "m4a_source.h"

#include <string.h>

namespace mb
{

  namespace
  {
    uint32_t be32(const uint8_t *b) { return (uint32_t)b[0] << 24 | (uint32_t)b[1] << 16 | (uint32_t)b[2] << 8 | b[3]; }
    bool isContainer(const char *t)
    {
      return !strcmp(t, "moov") || !strcmp(t, "trak") || !strcmp(t, "mdia") || !strcmp(t, "minf") || !strcmp(t, "stbl");
    }
  } // namespace

  M4aSource::M4aSource(fs::FS &fs, const char *path)
  {
    data_ = fs.open(path, FILE_READ);
    table_ = fs.open(path, FILE_READ);
    if (!data_ || !table_)
      return;
    fileSize_ = data_.size();
    bool sound = false;
    ok_ = parse(0, fileSize_, 0, sound) && sampleCount_ && chunkCount_ && stscCount_;
    if (!ok_)
      return;
    chunk_ = 0;
    stscIndex_ = 0;
    enterChunk();
    ok_ = nextSample();
  }

  bool M4aSource::close()
  {
    if (data_)
      data_.close();
    if (table_)
      table_.close();
    return true;
  }

  uint32_t M4aSource::u32(File &f, uint64_t at)
  {
    uint8_t b[4] = {0, 0, 0, 0};
    f.seek(at);
    f.read(b, 4);
    return be32(b);
  }

  uint64_t M4aSource::u64(File &f, uint64_t at) { return (uint64_t)u32(f, at) << 32 | u32(f, at + 4); }

  // Walks the boxes; fills in the tables of the first sound track with AAC.
  bool M4aSource::parse(uint64_t start, uint64_t end, int depth, bool &sound)
  {
    uint64_t at = start;
    while (at + 8 <= end && depth < 8)
    {
      uint64_t size = u32(table_, at);
      char type[5] = {0};
      table_.read((uint8_t *)type, 4);
      uint64_t header = 8;
      if (size == 1)
      {
        size = u64(table_, at + 8);
        header = 16;
      }
      else if (size == 0)
        size = end - at;
      if (size < header || at + size > end)
        return false;
      uint64_t body = at + header, next = at + size;

      if (!strcmp(type, "trak"))
      {
        bool trakSound = false;
        uint32_t before = sampleCount_;
        if (!parse(body, next, depth + 1, trakSound))
          return false;
        if (sampleCount_ != before && trakSound)
          return true;    // got our track
        sampleCount_ = 0; // a video/text track: forget it
      }
      else if (isContainer(type))
      {
        if (!parse(body, next, depth + 1, sound))
          return false;
        if (sampleCount_ && sound && !strcmp(type, "moov"))
          return true;
      }
      else if (!strcmp(type, "hdlr"))
      {
        char handler[5] = {0};
        table_.seek(body + 8);
        table_.read((uint8_t *)handler, 4);
        sound = !strcmp(handler, "soun");
      }
      else if (!strcmp(type, "stsd"))
      {
        if (!parseStsd(body, next))
          sound = false;
      }
      else if (!strcmp(type, "stsz"))
      {
        constSampleSize_ = u32(table_, body + 4);
        sampleCount_ = u32(table_, body + 8);
        stszEntries_ = (uint32_t)(body + 12);
      }
      else if (!strcmp(type, "stsc"))
      {
        stscCount_ = u32(table_, body + 4);
        stscEntries_ = (uint32_t)(body + 8);
      }
      else if (!strcmp(type, "stco") || !strcmp(type, "co64"))
      {
        co64_ = type[1] == 'o';
        chunkCount_ = u32(table_, body + 4);
        chunkEntries_ = (uint32_t)(body + 8);
      }
      at = next;
    }
    return true;
  }

  // stsd -> mp4a sample entry -> esds -> AudioSpecificConfig
  bool M4aSource::parseStsd(uint64_t start, uint64_t end)
  {
    uint64_t entry = start + 8; // version/flags + entry_count
    char type[5] = {0};
    table_.seek(entry + 4);
    table_.read((uint8_t *)type, 4);
    if (strcmp(type, "mp4a"))
      return false; // not AAC (e.g. ALAC)
    table_.seek(entry + 16);
    uint8_t v[2];
    table_.read(v, 2);
    uint16_t version = (uint16_t)(v[0] << 8 | v[1]); // QuickTime sound description version
    uint64_t child = entry + 36 + (version == 1 ? 16 : version == 2 ? 36
                                                                    : 0);
    uint64_t entryEnd = entry + u32(table_, entry);
    if (entryEnd > end)
      entryEnd = end;
    while (child + 8 <= entryEnd)
    {
      uint32_t size = u32(table_, child);
      char t[5] = {0};
      table_.read((uint8_t *)t, 4);
      if (size < 8)
        return false;
      if (!strcmp(t, "esds"))
      {
        uint8_t buf[64];
        uint32_t n = size - 12 < sizeof(buf) ? size - 12 : sizeof(buf);
        table_.seek(child + 12);
        table_.read(buf, n);
        // descriptors: 03 ES_Descr { 04 DecoderConfig { 05 DecSpecificInfo } }
        for (uint32_t i = 0; i < n; i++)
        {
          if (buf[i] != 0x05)
            continue;
          uint32_t j = i + 1, len = 0;
          for (int k = 0; k < 4 && j < n; k++)
          {
            len = len << 7 | (buf[j] & 0x7F);
            if (!(buf[j++] & 0x80))
              break;
          }
          if (len < 2 || j + 1 >= n)
            continue;
          objectType_ = buf[j] >> 3;
          freqIndex_ = (uint8_t)((buf[j] & 0x07) << 1 | buf[j + 1] >> 7);
          channels_ = (buf[j + 1] >> 3) & 0x0F;
          if (objectType_ == 5 || objectType_ == 29)
            objectType_ = 2; // HE-AAC: the LC core plays
          if (freqIndex_ > 12 || channels_ == 0 || channels_ > 2)
            return false;
          return true;
        }
        return false;
      }
      child += size;
    }
    return false;
  }

  void M4aSource::enterChunk()
  {
    // stsc entries: first_chunk (1-based), samples_per_chunk, description index
    while (stscIndex_ + 1 < stscCount_ && u32(table_, stscEntries_ + (stscIndex_ + 1) * 12) <= chunk_ + 1)
      stscIndex_++;
    samplesPerChunk_ = u32(table_, stscEntries_ + stscIndex_ * 12 + 4);
    offset_ = co64_ ? u64(table_, chunkEntries_ + (uint64_t)chunk_ * 8) : u32(table_, chunkEntries_ + chunk_ * 4);
    sampleInChunk_ = 0;
  }

  bool M4aSource::nextSample()
  {
    if (sample_ >= sampleCount_)
      return false;
    while (sampleInChunk_ >= samplesPerChunk_)
    {
      if (++chunk_ >= chunkCount_)
        return false;
      enterChunk();
    }
    uint32_t size = constSampleSize_ ? constSampleSize_ : u32(table_, stszEntries_ + (uint64_t)sample_ * 4);
    uint32_t frame = size + 7;
    header_[0] = 0xFF;
    header_[1] = 0xF1; // MPEG-4, no CRC
    header_[2] = (uint8_t)(((objectType_ - 1) & 3) << 6 | (freqIndex_ & 0x0F) << 2 | (channels_ >> 2));
    header_[3] = (uint8_t)((channels_ & 3) << 6 | (frame >> 11));
    header_[4] = (uint8_t)(frame >> 3);
    header_[5] = (uint8_t)((frame & 7) << 5 | 0x1F);
    header_[6] = 0xFC;
    headerPos_ = 0;
    sampleLeft_ = size;
    sample_++;
    sampleInChunk_++;
    return true;
  }

  uint32_t M4aSource::read(void *out, uint32_t len)
  {
    uint8_t *dst = (uint8_t *)out;
    uint32_t done = 0;
    while (ok_ && done < len)
    {
      if (headerPos_ < 7)
      {
        dst[done++] = header_[headerPos_++];
        continue;
      }
      if (sampleLeft_ > 0)
      {
        uint32_t want = len - done < sampleLeft_ ? len - done : sampleLeft_;
        data_.seek(offset_);
        uint32_t got = (uint32_t)data_.read(dst + done, want);
        if (got == 0)
        {
          ok_ = false;
          break;
        }
        offset_ += got;
        sampleLeft_ -= got;
        done += got;
        continue;
      }
      if (!nextSample())
        break; // end of the recording
    }
    pos_ += done;
    return done;
  }

} // namespace mb

#endif
