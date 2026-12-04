// A tiny WebM writer: recordings shaped like Chrome's MediaRecorder output
// (Segment and Cluster of unknown size, one Opus track), for tests.

import 'dart:typed_data';

List<int> _id(int id) => [
  for (var shift = 24; shift >= 0; shift -= 8)
    if (id >> shift != 0 || shift == 0) (id >> shift) & 0xFF,
];
List<int> _size(int n) => [0x40 | (n >> 8), n & 0xFF]; // 2-byte size
const _unknownSize = [0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF];

/// An EBML element with a known size.
List<int> el(int id, List<int> body) => [..._id(id), ..._size(body.length), ...body];

/// An EBML element of unknown size (as live recorders write Segment and Cluster).
List<int> elUnknown(int id, List<int> children) => [..._id(id), ..._unknownSize, ...children];
List<int> uint(int id, int v) => el(id, [v]);
List<int> simpleBlock(List<int> frame, {int track = 1}) => el(0xA3, [0x80 | track, 0, 0, 0x80, ...frame]);

/// Mono, 48 kHz input, 312 samples of pre-skip.
final opusHead = [...'OpusHead'.codeUnits, 1, 1, 0x38, 0x01, 0x80, 0xBB, 0, 0, 0, 0, 0];

/// CELT 20 ms frames (TOC config 31, one frame each): 960 samples per frame.
List<List<int>> celtFrames(int count) => [
  for (var i = 0; i < count; i++) [0xF8, ...List.filled(40 + i % 7, i & 0xFF)],
];

Uint8List webm({String codec = 'A_OPUS', List<List<int>> frames = const [], List<int> extra = const []}) =>
    Uint8List.fromList([
      ...el(0x1A45DFA3, el(0x4282, 'webm'.codeUnits)),
      ...elUnknown(0x18538067, [
        ...el(0x1549A966, uint(0x2AD7B1, 0x0F)), // Info (skipped)
        ...el(0x1654AE6B, [
          ...el(0xAE, [
            ...uint(0xD7, 1),
            ...el(0x86, codec.codeUnits),
            ...el(0x63A2, opusHead),
            ...el(0xE1, uint(0x9F, 1)),
          ]),
        ]),
        ...elUnknown(0x1F43B675, [...uint(0xE7, 0), for (final f in frames) ...simpleBlock(f), ...extra]),
      ]),
    ]);
