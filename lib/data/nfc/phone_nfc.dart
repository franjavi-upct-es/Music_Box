// Reading NFC cards with the phone, so a card can be registered without the
// box (even while the box is offline). The box keeps reading cards in daily
// use; both report the same UID format, e.g. "04:A3:5B:1C".

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nfc_manager/nfc_manager.dart';
import 'package:nfc_manager/nfc_manager_android.dart';
import 'package:nfc_manager/nfc_manager_ios.dart';

import '../audio/audio_capture.dart' show useRealHardwareProvider;
import '../backend/backend.dart';

const _nfcSigningMessage = 'This iPhone build needs to be signed with Apple’s NFC Tag Reading capability.';

enum PhoneNfcState {
  ready,

  /// The phone has NFC but it’s switched off in the system settings.
  off('Turn on NFC in your phone’s settings, then try again.'),

  /// No NFC on this platform or device.
  unsupported('NFC scanning is unavailable on this device.'),

  /// Core NFC did not expose the reader to this build.
  iosUnavailable('iOS didn’t make the NFC reader available. Check that this build has NFC Tag Reading.'),

  /// The Linux installer signs the app without NFC Tag Reading.
  signingRequired(_nfcSigningMessage),

  /// The platform availability check itself failed.
  failed('Couldn’t check the NFC reader. Close and reopen Music Box, then try again.');

  const PhoneNfcState([this.message]);

  final String? message;
}

/// "04:A3:5B:1C" from raw identifier bytes.
String formatUid(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(':').toUpperCase();

/// Accepts "04a35b1c", "04-A3-5B-1C", "04:a3:5b:1c"… Returns the canonical
/// form, or null if it isn't a 4–10 byte identifier. Mirrors
/// `public.normalize_uid` in supabase/migrations/…05.
String? normalizeUid(String raw) {
  final hex = raw.replaceAll(RegExp('[^0-9a-fA-F]'), '').toUpperCase();
  if (hex.length.isOdd || hex.length < 8 || hex.length > 20) return null;
  return [for (var i = 0; i < hex.length; i += 2) hex.substring(i, i + 2)].join(':');
}

abstract class PhoneNfcReader {
  Future<PhoneNfcState> state();

  /// Waits for a card and returns its UID. Returns null if the person
  /// cancelled; throws [BackendException] with a readable message otherwise.
  Future<String?> readUid({Duration timeout = const Duration(seconds: 60)});

  /// Stops waiting (closes the iOS sheet).
  Future<void> cancel();
}

class NfcManagerReader implements PhoneNfcReader {
  Completer<String?>? _pending;

  @override
  Future<PhoneNfcState> state() async {
    final platform = defaultTargetPlatform;
    if (kIsWeb || (platform != TargetPlatform.iOS && platform != TargetPlatform.android)) {
      return PhoneNfcState.unsupported;
    }
    if (platform == TargetPlatform.iOS && !const bool.fromEnvironment('IOS_NFC_TAG_READING', defaultValue: true)) {
      return PhoneNfcState.signingRequired;
    }
    try {
      return switch (await NfcManager.instance.checkAvailability()) {
        NfcAvailability.enabled => PhoneNfcState.ready,
        NfcAvailability.disabled => PhoneNfcState.off,
        NfcAvailability.unsupported when platform == TargetPlatform.iOS => PhoneNfcState.iosUnavailable,
        NfcAvailability.unsupported => PhoneNfcState.unsupported,
      };
    } on Object catch (error) {
      debugPrint('Music Box NFC availability check failed: ${error.runtimeType}');
      return PhoneNfcState.failed;
    }
  }

  @override
  Future<String?> readUid({Duration timeout = const Duration(seconds: 60)}) async {
    if (_pending != null) throw const BackendException('A card scan is already running.');
    final pending = _pending = Completer<String?>();
    String? result;
    String? invalidTag;
    try {
      final starting = NfcManager.instance.startSession(
        pollingOptions: const {NfcPollingOption.iso14443, NfcPollingOption.iso15693, NfcPollingOption.iso18092},
        alertMessageIos: 'Hold the card near the top of your iPhone.',
        onDiscovered: (tag) {
          if (pending.isCompleted) return;
          final bytes = _identifier(tag);
          final uid = bytes == null ? null : normalizeUid(formatUid(bytes));
          if (uid == null) {
            invalidTag = 'This card can’t be used with the box. Try another one.';
            pending.completeError(BackendException(invalidTag!));
          } else {
            pending.complete(uid);
          }
        },
        onSessionErrorIos: (error) {
          if (pending.isCompleted) return;
          if (error.code == NfcReaderErrorCodeIos.readerSessionInvalidationErrorUserCanceled) {
            pending.complete(null);
          } else if (error.code == NfcReaderErrorCodeIos.readerSessionInvalidationErrorSessionTimeout) {
            pending.completeError(const BackendException('No card was found. Try again and hold it still.'));
          } else if (error.code == NfcReaderErrorCodeIos.readerErrorSecurityViolation) {
            pending.completeError(const BackendException(_nfcSigningMessage));
          } else {
            pending.completeError(const BackendException('The iPhone ended the NFC scan. Try again.'));
          }
        },
      );
      final completed = await Future.wait<String?>([
        starting.then((_) => null),
        pending.future,
      ], eagerError: true).timeout(timeout);
      return result = completed.last;
    } on TimeoutException {
      throw const BackendException('No card was found. Try again and hold it still.');
    } on BackendException {
      rethrow;
    } on Object {
      throw const BackendException('Couldn’t start the NFC reader. Check NFC settings and try again.');
    } finally {
      try {
        await NfcManager.instance.stopSession(
          alertMessageIos: result == null ? null : 'Card read',
          errorMessageIos: invalidTag,
        );
      } on Object {
        // The system may have already closed the session.
      } finally {
        _pending = null;
      }
    }
  }

  /// The card's unique identifier, whatever its technology.
  static List<int>? _identifier(NfcTag tag) {
    if (defaultTargetPlatform == TargetPlatform.android) return NfcTagAndroid.from(tag)?.id;
    return MiFareIos.from(tag)?.identifier ??
        Iso7816Ios.from(tag)?.identifier ??
        Iso15693Ios.from(tag)?.identifier ??
        FeliCaIos.from(tag)?.currentIDm;
  }

  @override
  Future<void> cancel() async {
    final pending = _pending;
    if (pending != null && !pending.isCompleted) pending.complete(null);
  }
}

/// Test reader that returns a sample UID after a short pause.
class FakePhoneNfcReader implements PhoneNfcReader {
  FakePhoneNfcReader({this.available = PhoneNfcState.ready, this.uid});

  PhoneNfcState available;

  /// What the next read returns (a new UID each time when null).
  String? uid;
  int _reads = 0;
  Completer<String?>? _pending;

  @override
  Future<PhoneNfcState> state() async => available;

  @override
  Future<String?> readUid({Duration timeout = const Duration(seconds: 60)}) async {
    final pending = _pending = Completer<String?>();
    _reads++;
    final next = uid ?? formatUid([0x04, 0x5A + _reads, 0xC3, 0x10 + _reads * 7, 0x80]);
    Timer(const Duration(milliseconds: 600), () {
      if (!pending.isCompleted) pending.complete(next);
    });
    return pending.future;
  }

  @override
  Future<void> cancel() async {
    if (!(_pending?.isCompleted ?? true)) _pending!.complete(null);
  }
}

final phoneNfcReaderProvider = Provider<PhoneNfcReader>((ref) {
  return ref.watch(useRealHardwareProvider) ? NfcManagerReader() : FakePhoneNfcReader();
});
