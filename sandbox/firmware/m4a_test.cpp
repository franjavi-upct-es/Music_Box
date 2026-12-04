// Host test of the firmware's .m4a -> ADTS source (src/esp32/m4a_source.cpp).
// Usage: m4a-test in.m4a out.aac   (exit 2: not readable)
#include <cstdio>
#include "esp32/m4a_source.h"
int main(int argc, char** argv) {
  if (argc != 3) return 1;
  fs::FS fs;
  mb::M4aSource src(fs, argv[1]);
  if (!src.ok()) { std::fprintf(stderr, "not readable\n"); return 2; }
  FILE* out = fopen(argv[2], "wb");
  uint8_t buf[700];  // odd size: headers and frames straddle reads
  uint32_t n, total = 0;
  while ((n = src.read(buf, sizeof(buf))) > 0) { fwrite(buf, 1, n, out); total += n; }
  fclose(out);
  std::printf("%u bytes\n", total);
  return 0;
}
