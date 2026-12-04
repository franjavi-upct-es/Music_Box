// Browser recordings (WebM/Opus) become Ogg/Opus, the format the ESP32 plays;
// every recording is stored with the extension that matches its bytes.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_box/data/audio/recording_format.dart';

import 'support/webm.dart';

// ---------------------------------------------------- reading Ogg pages --
typedef OggPage = ({int flags, int granule, int sequence, List<Uint8List> packets, bool crcOk});

List<OggPage> pages(Uint8List ogg) {
  final out = <OggPage>[];
  var pos = 0;
  while (pos < ogg.length) {
    expect(String.fromCharCodes(ogg.sublist(pos, pos + 4)), 'OggS');
    final d = ByteData.sublistView(ogg, pos);
    final count = ogg[pos + 26];
    final lacing = ogg.sublist(pos + 27, pos + 27 + count);
    var body = pos + 27 + count;
    final start = body;
    final packets = <Uint8List>[];
    var current = <int>[];
    for (final l in lacing) {
      current.addAll(ogg.sublist(body, body + l));
      body += l;
      if (l < 255) {
        packets.add(Uint8List.fromList(current));
        current = [];
      }
    }
    final page = Uint8List.fromList(ogg.sublist(pos, body));
    final stored = ByteData.sublistView(page).getUint32(22, Endian.little);
    ByteData.sublistView(page).setUint32(22, 0, Endian.little);
    out.add((
      flags: ogg[pos + 5],
      granule: d.getInt64(6, Endian.little),
      sequence: d.getUint32(18, Endian.little),
      packets: packets,
      crcOk: oggCrc(page) == stored,
    ));
    expect(start, lessThanOrEqualTo(body));
    pos = body;
  }
  return out;
}

void main() {
  // CELT 20 ms frames (TOC config 31, one frame): 960 samples each.
  final frames = [
    [0xF8, 1, 2, 3],
    [0xF8, 4, 5],
    [0xF8, ...List.filled(300, 7)], // longer than one 255-byte lacing segment
  ];

  test('a WebM/Opus recording becomes Ogg/Opus with the same packets', () {
    final p = prepareRecording(webm(frames: frames));
    expect(p.extension, 'ogg');
    expect(p.contentType, 'audio/ogg');
    final ps = pages(p.bytes);
    expect(ps.every((x) => x.crcOk), isTrue, reason: 'page checksums');
    expect([for (final x in ps) x.sequence], [for (var i = 0; i < ps.length; i++) i]);
    expect(ps.first.flags, 0x02); // beginning of stream
    expect(ps.first.packets.single, opusHead); // the recorder's own OpusHead
    expect(String.fromCharCodes(ps[1].packets.single.sublist(0, 8)), 'OpusTags');
    expect(ps.last.flags & 0x04, 0x04); // end of stream
    expect(ps.last.granule, 3 * 960);
    final audio = [for (final x in ps.skip(2)) ...x.packets];
    expect([for (final a in audio) a.toList()], frames);
  });

  test('DiscardPadding (encoder padding at the end) trims the last page', () {
    // A BlockGroup with the last frame and 13.5 ms (648 samples) of padding.
    final group = el(0xA0, [...el(0xA1, [0x81, 0, 0, 0x00, 0xF8, 9]), ...el(0x75A2, [0x00, 0xCD, 0xFE, 0x60])]);
    final ps = pages(webmOpusToOgg(webm(frames: frames.take(1).toList(), extra: group)));
    expect(ps.last.granule, 2 * 960 - 648);
  });

  test('Opus packet lengths from the TOC byte (RFC 6716 §3.1)', () {
    expect(opusPacketSamples(Uint8List.fromList([0x08])), 960); // SILK 20 ms
    expect(opusPacketSamples(Uint8List.fromList([0x18])), 2880); // SILK 60 ms
    expect(opusPacketSamples(Uint8List.fromList([0x78])), 960); // hybrid 20 ms
    expect(opusPacketSamples(Uint8List.fromList([0xF9, 0])), 1920); // 2 frames
    expect(opusPacketSamples(Uint8List.fromList([0xEB, 0x03])), 3 * 240); // code 3: 3 CELT 5 ms frames
  });

  test('a WebM recording without Opus is refused with a sentence for people', () {
    expect(
      () => prepareRecording(webm(codec: 'A_VORBIS', frames: frames)),
      throwsA(isA<RecordingFormatException>().having((e) => e.message, 'message', contains('browser'))),
    );
  });

  test('phone (AAC/MP4), Firefox (Ogg) and WAV recordings keep their bytes, named for what they are', () {
    final m4a = Uint8List.fromList([0, 0, 0, 0x20, ...'ftypM4A '.codeUnits, 0, 0]);
    final ogg = Uint8List.fromList([...'OggS'.codeUnits, 0, 2]);
    final wav = Uint8List.fromList([...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WAVE'.codeUnits]);
    expect(prepareRecording(m4a), (bytes: m4a, extension: 'm4a', contentType: 'audio/mp4'));
    expect(prepareRecording(ogg), (bytes: ogg, extension: 'ogg', contentType: 'audio/ogg'));
    expect(prepareRecording(wav), (bytes: wav, extension: 'wav', contentType: 'audio/wav'));
  });
}
