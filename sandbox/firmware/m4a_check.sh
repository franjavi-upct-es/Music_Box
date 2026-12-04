#!/usr/bin/env bash
# Checks the firmware's .m4a reader (src/esp32/m4a_source.cpp) on this laptop:
# recordings like the app's (AAC-LC in MP4) must come out byte-for-byte as
# ffmpeg's own ADTS stream, which is what the box's AAC decoder reads.
set -u
tool="$(dirname "$0")/build/m4a-test"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
fail=0
check() {  # name channels rate duration [ffmpeg flags]
  local f="$dir/$1.m4a"
  ffmpeg -loglevel error -y -f lavfi -i "sine=frequency=440:duration=$4" -ac "$2" -ar "$3" -c:a aac -b:a 64k ${5:-} "$f"
  ffmpeg -loglevel error -y -i "$f" -c:a copy -f adts "$dir/ref.aac"
  if "$tool" "$f" "$dir/ours.aac" >/dev/null && cmp -s "$dir/ours.aac" "$dir/ref.aac"; then
    echo "ok   $1"
  else
    echo "FAIL $1"; fail=1
  fi
}
check app-voice-44k-mono 1 44100 4
check moov-first-16k 1 16000 3 "-movflags +faststart"
check stereo-48k 2 48000 5
check long-70s-22k 1 22050 70
ffmpeg -loglevel error -y -f lavfi -i "sine=duration=2" -c:a alac "$dir/alac.m4a"
if "$tool" "$dir/alac.m4a" "$dir/x.aac" >/dev/null 2>&1; then echo "FAIL alac accepted"; fail=1; else echo "ok   alac refused"; fi
exit $fail
