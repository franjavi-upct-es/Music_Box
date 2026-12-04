// What a finished recording is, and how to store it so the box can play it.
//
// Phones record AAC in .m4a. Browsers record Opus: Chrome and Edge in a WebM
// container, Firefox in Ogg. The ESP32 picks its decoder from the file
// extension and reads Opus only from Ogg, so a WebM recording is repackaged
// as Ogg here (the same Opus packets, no re-encoding) and every recording is
// stored with the extension and content type that match its bytes.

import 'dart:typed_data';

/// A recording ready to upload.
typedef PreparedRecording = ({Uint8List bytes, String extension, String contentType});

class RecordingFormatException implements Exception {
  const RecordingFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Sniffs [raw] and returns it in a format the box plays.
/// Throws [RecordingFormatException] for a WebM recording that isn't Opus.
PreparedRecording prepareRecording(Uint8List raw) {
  bool at(int offset, List<int> magic) =>
      raw.length >= offset + magic.length && [for (var i = 0; i < magic.length; i++) raw[offset + i]].equals(magic);

  if (at(0, const [0x1A, 0x45, 0xDF, 0xA3])) {
    return (bytes: webmOpusToOgg(raw), extension: 'ogg', contentType: 'audio/ogg');
  }
  if (at(0, 'OggS'.codeUnits)) return (bytes: raw, extension: 'ogg', contentType: 'audio/ogg');
  if (at(0, 'RIFF'.codeUnits)) return (bytes: raw, extension: 'wav', contentType: 'audio/wav');
  // AAC in MP4 (phones, Safari): "ftyp" at offset 4. Also the fallback.
  return (bytes: raw, extension: 'm4a', contentType: 'audio/mp4');
}

extension on List<int> {
  bool equals(List<int> other) {
    if (length != other.length) return false;
    for (var i = 0; i < length; i++) {
      if (this[i] != other[i]) return false;
    }
    return true;
  }
}

// ------------------------------------------------------------ WebM reading --

// Matroska element ids used here.
const _segment = 0x18538067, _tracks = 0x1654AE6B, _trackEntry = 0xAE, _audio = 0xE1;
const _cluster = 0x1F43B675, _blockGroup = 0xA0, _simpleBlock = 0xA3, _block = 0xA1;
const _trackNumber = 0xD7, _codecId = 0x86, _codecPrivate = 0x63A2, _codecDelay = 0x56AA;
const _channels = 0x9F, _samplingFrequency = 0xB5, _discardPadding = 0x75A2;

/// Elements whose children are read in place (their size is ignored, so the
/// "unknown size" that live recorders write for them is fine).
const _containers = {_segment, _tracks, _trackEntry, _audio, _cluster, _blockGroup};

/// Repackages the Opus packets of a WebM recording as an Ogg Opus file
/// (RFC 7845). Throws [RecordingFormatException] if there is no Opus track.
Uint8List webmOpusToOgg(Uint8List webm) {
  final r = _EbmlReader(webm);
  int? opusTrack, currentTrack;
  String? currentCodec;
  var sawOpus = false;
  Uint8List? head;
  var channels = 1, rate = 48000, codecDelayNs = 0, discardNs = 0;
  final packets = <Uint8List>[];

  void noteTrack() {
    if (currentCodec == 'A_OPUS' && currentTrack != null) opusTrack ??= currentTrack;
  }

  // The header (EBML element) comes first; it is skipped like any leaf.
  while (!r.done) {
    final id = r.readId();
    final size = r.readSize();
    if (id == null) break;
    if (id == _trackEntry) {
      currentTrack = null;
      currentCodec = null;
    }
    if (_containers.contains(id)) continue;
    if (size == null || r.pos + size > webm.length) {
      // An unknown-size or truncated leaf: what was read so far is kept.
      break;
    }
    final body = Uint8List.sublistView(webm, r.pos, r.pos + size);
    r.pos += size;
    switch (id) {
      case _trackNumber:
        currentTrack = _uint(body);
        noteTrack();
      case _codecId:
        currentCodec = String.fromCharCodes(body).replaceAll('\u0000', '');
        sawOpus |= currentCodec == 'A_OPUS';
        noteTrack();
      case _codecPrivate when currentCodec == 'A_OPUS' || currentCodec == null:
        if (body.length >= 19 && String.fromCharCodes(body.sublist(0, 8)) == 'OpusHead') head = Uint8List.fromList(body);
      case _codecDelay:
        codecDelayNs = _uint(body);
      case _channels:
        channels = _uint(body);
      case _samplingFrequency:
        rate = body.length == 4
            ? ByteData.sublistView(body).getFloat32(0).round()
            : body.length == 8
            ? ByteData.sublistView(body).getFloat64(0).round()
            : rate;
      case _discardPadding: // encoder padding at the end, to trim
        discardNs = body.isEmpty ? 0 : ByteData.sublistView(Uint8List(8)..setAll(8 - body.length, body)).getInt64(0);
        if (body.isNotEmpty && body[0] & 0x80 != 0) discardNs -= 1 << (8 * body.length);
      case _simpleBlock || _block:
        final packet = _blockPayload(body, (track) => opusTrack == null || track == opusTrack);
        if (packet != null) packets.add(packet);
    }
  }
  if (!sawOpus) {
    throw const RecordingFormatException('This browser recorded in a format the box can’t play. Try another browser.');
  }
  head ??= _opusHead(channels: channels, preSkip: (codecDelayNs * 48000 / 1e9).round(), inputRate: rate);
  return _OggWriter.write(head, packets, trimEnd: (discardNs * 48000 / 1e9).round());
}

/// The frame inside a (Simple)Block, or null if it belongs to another track.
Uint8List? _blockPayload(Uint8List b, bool Function(int track) wanted) {
  final r = _EbmlReader(b);
  final track = r.readSize();
  if (track == null || !wanted(track) || r.pos + 3 > b.length) return null;
  final flags = b[r.pos + 2];
  if (flags & 0x06 != 0) {
    throw const RecordingFormatException('This recording uses a WebM layout the app can’t convert. Try another browser.');
  }
  return Uint8List.fromList(b.sublist(r.pos + 3));
}

int _uint(Uint8List b) {
  var v = 0;
  for (final x in b) {
    v = v * 256 + x;
  }
  return v;
}

class _EbmlReader {
  _EbmlReader(this.b);
  final Uint8List b;
  int pos = 0;
  bool get done => pos >= b.length;

  /// An element id, marker bits kept (1–4 bytes).
  int? readId() {
    if (done) return null;
    final first = b[pos];
    final len = first >= 0x80 ? 1 : first >= 0x40 ? 2 : first >= 0x20 ? 3 : first >= 0x10 ? 4 : 0;
    if (len == 0 || pos + len > b.length) return null;
    var v = 0;
    for (var i = 0; i < len; i++) {
      v = v << 8 | b[pos + i];
    }
    pos += len;
    return v;
  }

  /// A size (or track number), marker bit removed; null when "unknown".
  int? readSize() {
    if (done) return null;
    final first = b[pos];
    var len = 1;
    while (len <= 8 && first & (0x80 >> (len - 1)) == 0) {
      len++;
    }
    if (len > 8 || pos + len > b.length) {
      pos = b.length;
      return null;
    }
    var v = first & (0xFF >> len);
    var allOnes = v == (0xFF >> len);
    for (var i = 1; i < len; i++) {
      v = v * 256 + b[pos + i];
      allOnes &= b[pos + i] == 0xFF;
    }
    pos += len;
    return allOnes ? null : v;
  }
}

// ------------------------------------------------------------- Ogg writing --

Uint8List _opusHead({required int channels, required int preSkip, required int inputRate}) {
  final d = ByteData(19);
  final out = d.buffer.asUint8List();
  out.setAll(0, 'OpusHead'.codeUnits);
  d.setUint8(8, 1); // version
  d.setUint8(9, channels.clamp(1, 2));
  d.setUint16(10, preSkip, Endian.little);
  d.setUint32(12, inputRate, Endian.little);
  d.setInt16(16, 0, Endian.little); // output gain
  d.setUint8(18, 0); // channel mapping family 0 (mono / stereo)
  return out;
}

Uint8List _opusTags() {
  const vendor = 'music_box';
  final d = ByteData(8 + 4 + vendor.length + 4);
  final out = d.buffer.asUint8List();
  out.setAll(0, 'OpusTags'.codeUnits);
  d.setUint32(8, vendor.length, Endian.little);
  out.setAll(12, vendor.codeUnits);
  d.setUint32(12 + vendor.length, 0, Endian.little); // no comments
  return out;
}

/// Samples (at 48 kHz) in an Opus packet, from its TOC byte (RFC 6716 §3.1).
int opusPacketSamples(Uint8List p) {
  if (p.isEmpty) return 0;
  final config = p[0] >> 3;
  final int frame;
  if (config < 12) {
    frame = const [480, 960, 1920, 2880][config & 3]; // SILK 10/20/40/60 ms
  } else if (config < 16) {
    frame = const [480, 960][config & 1]; // hybrid 10/20 ms
  } else {
    frame = const [120, 240, 480, 960][config & 3]; // CELT 2.5/5/10/20 ms
  }
  final frames = switch (p[0] & 3) {
    0 => 1,
    1 || 2 => 2,
    _ => p.length > 1 ? p[1] & 0x3F : 0,
  };
  return frame * frames;
}

class _OggWriter {
  _OggWriter(this.serial);
  final int serial;
  final out = BytesBuilder(copy: false);
  int sequence = 0;

  static Uint8List write(Uint8List head, List<Uint8List> packets, {int trimEnd = 0}) {
    final w = _OggWriter(0x4D42 ^ packets.length); // any number; one stream
    w.page([head], granule: 0, flags: 0x02); // beginning of stream
    w.page([_opusTags()], granule: 0, flags: 0);
    var granule = 0;
    var batch = <Uint8List>[];
    var segments = 0;
    for (var i = 0; i < packets.length; i++) {
      final p = packets[i];
      final need = p.length ~/ 255 + 1;
      if (batch.isNotEmpty && (segments + need > 255 || batch.length >= 50)) {
        w.page(batch, granule: granule, flags: 0);
        batch = [];
        segments = 0;
      }
      batch.add(p);
      segments += need;
      granule += opusPacketSamples(p);
    }
    // The last page's granule may stop short of its packets: the decoder
    // drops the samples after it (RFC 7845 §4.4).
    w.page(batch, granule: granule - trimEnd.clamp(0, granule), flags: 0x04); // end of stream
    return w.out.toBytes();
  }

  void page(List<Uint8List> packets, {required int granule, required int flags}) {
    final lacing = <int>[];
    for (final p in packets) {
      for (var n = p.length; ; n -= 255) {
        if (n >= 255) {
          lacing.add(255);
        } else {
          lacing.add(n);
          break;
        }
      }
    }
    final header = ByteData(27 + lacing.length);
    final h = header.buffer.asUint8List();
    h.setAll(0, 'OggS'.codeUnits);
    header.setUint8(4, 0); // version
    header.setUint8(5, flags);
    header.setInt64(6, granule, Endian.little);
    header.setUint32(14, serial, Endian.little);
    header.setUint32(18, sequence++, Endian.little);
    header.setUint32(22, 0, Endian.little); // CRC, filled in below
    header.setUint8(26, lacing.length);
    h.setAll(27, lacing);
    final page = BytesBuilder(copy: false)
      ..add(h)
      ..add([for (final p in packets) ...p]);
    final bytes = page.toBytes();
    ByteData.sublistView(bytes).setUint32(22, oggCrc(bytes), Endian.little);
    out.add(bytes);
  }
}

final _crcTable = List<int>.generate(256, (i) {
  var r = i << 24;
  for (var k = 0; k < 8; k++) {
    r = r & 0x80000000 != 0 ? ((r << 1) ^ 0x04C11DB7) & 0xFFFFFFFF : (r << 1) & 0xFFFFFFFF;
  }
  return r;
});

/// The Ogg page checksum (CRC-32, polynomial 0x04C11DB7, no reflection).
int oggCrc(Uint8List bytes) {
  var crc = 0;
  for (final b in bytes) {
    crc = ((crc << 8) & 0xFFFFFFFF) ^ _crcTable[((crc >> 24) & 0xFF) ^ b];
  }
  return crc;
}
