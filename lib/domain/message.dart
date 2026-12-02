import 'package:flutter/foundation.dart';

/// Delivery lifecycle of a family message (spec §2.4).
///
/// `delivered` means the audio is **stored on the box**, not merely received
/// by the server. `played` only appears if the box reports the playback event.
enum DeliveryStatus {
  draft('Draft'),
  uploaded('Uploaded'),
  pending('Pending'),
  delivered('Delivered'),
  played('Played');

  const DeliveryStatus(this.label);
  final String label;

  /// Still on its way to the box (server has it, box doesn't yet).
  bool get isWaiting => this == uploaded || this == pending;
}

/// How the sender wants a message to reach the box (spec §2.4, screen 04).
enum DeliveryOption {
  sendNow('Send now', 'Send now'),
  schedule('Schedule', 'Schedule message'),
  linkCard('Link to an NFC card', 'Send and link card'),
  draft('Save as draft', 'Save draft');

  const DeliveryOption(this.title, this.cta);
  final String title;
  final String cta;
}

@immutable
class FamilyMessage {
  const FamilyMessage({
    required this.id,
    required this.title,
    required this.senderName,
    required this.recipientDeviceId,
    required this.createdAt,
    required this.duration,
    required this.status,
    this.description = '',
    this.scheduledFor,
    this.nfcCardId,
    this.audioPath,
    this.playedAt,
  });

  /// Voice messages are short-lived: the box and the server delete them this
  /// long after they're first played. Recordings to keep belong in the
  /// library's Memories category instead.
  static const lifetimeAfterPlay = Duration(hours: 24);

  final String id;
  final String title;
  final String senderName;
  final String recipientDeviceId;
  final DateTime createdAt;
  final Duration duration;
  final DeliveryStatus status;
  final String description;

  /// When set, the box should not play it before this moment.
  final DateTime? scheduledFor;

  /// When set, the message is reachable with this NFC card.
  final String? nfcCardId;

  /// Location of the recording in cloud storage or on the phone.
  final String? audioPath;

  /// When the box first played it (reported by the box).
  final DateTime? playedAt;

  /// When it disappears from the box and the app. Null while unplayed, and
  /// for messages linked to an NFC card (the card is there to replay them).
  DateTime? get expiresAt => nfcCardId == null ? playedAt?.add(lifetimeAfterPlay) : null;

  bool isExpired(DateTime now) => expiresAt?.isAfter(now) == false;

  String get senderInitial => senderName.isEmpty ? '?' : senderName.substring(0, 1).toUpperCase();

  FamilyMessage copyWith({String? id, DeliveryStatus? status, String? audioPath}) => FamilyMessage(
    id: id ?? this.id,
    title: title,
    senderName: senderName,
    recipientDeviceId: recipientDeviceId,
    createdAt: createdAt,
    duration: duration,
    status: status ?? this.status,
    description: description,
    scheduledFor: scheduledFor,
    nfcCardId: nfcCardId,
    audioPath: audioPath ?? this.audioPath,
    playedAt: playedAt,
  );
}

/// A message being composed in the Record → Preview → Delivery flow.
@immutable
class MessageDraft {
  const MessageDraft({
    this.existingId,
    this.title = '',
    this.description = '',
    this.duration = Duration.zero,
    this.recipientDeviceId,
    this.option = DeliveryOption.sendNow,
    this.scheduledFor,
    this.nfcCardId,
    this.localAudioPath,
  });

  /// Set when resuming a saved draft.
  final String? existingId;
  final String title;
  final String description;
  final Duration duration;
  final String? recipientDeviceId;
  final DeliveryOption option;
  final DateTime? scheduledFor;
  final String? nfcCardId;

  /// The recording on this phone (file path, or a blob URL on the web).
  /// Null when the recorder has produced no file.
  final String? localAudioPath;

  bool get hasRecording => duration > Duration.zero;

  MessageDraft copyWith({
    String? title,
    String? description,
    Duration? duration,
    String? recipientDeviceId,
    DeliveryOption? option,
    DateTime? scheduledFor,
    String? nfcCardId,
    String? localAudioPath,
  }) => MessageDraft(
    existingId: existingId,
    title: title ?? this.title,
    description: description ?? this.description,
    duration: duration ?? this.duration,
    recipientDeviceId: recipientDeviceId ?? this.recipientDeviceId,
    option: option ?? this.option,
    scheduledFor: scheduledFor ?? this.scheduledFor,
    nfcCardId: nfcCardId ?? this.nfcCardId,
    localAudioPath: localAudioPath ?? this.localAudioPath,
  );
}
