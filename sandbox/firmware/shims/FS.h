// Host shim of the ESP32 core's fs::FS / File on top of stdio.
#pragma once
#include <cstdint>
#include <cstdio>
#include <string>
#define FILE_READ "r"
namespace fs {
class File {
 public:
  File() {}
  explicit File(FILE* f) : f_(f) {}
  File(const File&) = delete;
  File& operator=(const File&) = delete;
  File(File&& o) noexcept : f_(o.f_) { o.f_ = nullptr; }
  File& operator=(File&& o) noexcept { close(); f_ = o.f_; o.f_ = nullptr; return *this; }
  ~File() { close(); }
  explicit operator bool() const { return f_ != nullptr; }
  size_t size() { long p = ftell(f_); fseek(f_, 0, SEEK_END); long s = ftell(f_); fseek(f_, p, SEEK_SET); return (size_t)s; }
  bool seek(uint64_t at) { return fseeko(f_, (off_t)at, SEEK_SET) == 0; }
  size_t read(uint8_t* b, size_t n) { return fread(b, 1, n, f_); }
  void close() { if (f_) fclose(f_); f_ = nullptr; }
 private:
  FILE* f_ = nullptr;
};
class FS {
 public:
  File open(const char* path, const char* mode) { return File(fopen((root + path).c_str(), "rb")); (void)mode; }
  std::string root;
};
}  // namespace fs
using fs::File;
