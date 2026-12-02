// Conversion between database rows (see supabase/migrations) and domain
// objects. Pure functions, unit-tested in test/mappers_test.dart.

import '../../domain/box.dart';
import '../../domain/device.dart';
import '../../domain/family.dart';
import '../../domain/library.dart';
import '../../domain/message.dart';
import '../../domain/routine.dart';

typedef Row = Map<String, dynamic>;

/// A box counts as online if it reported within this window (as in SQL).
const onlineWindow = Duration(minutes: 2);

DateTime? _date(Object? v) => v == null ? null : DateTime.parse(v as String).toLocal();
String? _iso(DateTime? d) => d?.toUtc().toIso8601String();

T _enum<T extends Enum>(List<T> values, Object? name, T fallback) =>
    values.where((e) => _snake(e.name) == name).firstOrNull ?? fallback;

/// camelCase enum name → snake_case database label (playLate → play_late).
String _snake(String s) => s.replaceAllMapped(RegExp('[A-Z]'), (m) => '_${m[0]!.toLowerCase()}');

String dbName(Enum e) => switch (e) {
  Availability.onDevice => 'on_device',
  Availability.notOnDevice => 'not_on_device',
  PlaybackOrder.inOrder => 'in_order',
  _ => _snake(e.name),
};

abstract final class Mappers {
  // ----------------------------------------------------------------- family --
  static FamilyMember member(Row r, {required String? currentUserId}) => FamilyMember(
    id: r['user_id'] as String,
    name: r['display_name'] as String,
    relation: (r['relation'] as String?) ?? '',
    role: _enum(MemberRole.values, r['role'], MemberRole.family),
    email: r['email'] as String?,
    isYou: r['user_id'] == currentUserId,
  );

  static Invitation invitation(Row r) => Invitation(
    email: r['email'] as String,
    role: _enum(MemberRole.values, r['role'], MemberRole.family),
    sentAt: _date(r['created_at'])!,
    deviceIds: {...((r['device_ids'] as List?) ?? const []).cast<String>()},
  );

  static Row invitationRow(String familyId, Invitation i) => {
    'family_id': familyId,
    'email': i.email,
    'role': dbName(i.role),
    'device_ids': i.deviceIds.toList(),
  };

  static ElderlyProfile profile(Row r, {required String deviceId}) => ElderlyProfile(
    id: r['id'] as String,
    name: r['name'] as String,
    deviceId: deviceId,
    language: (r['language'] as String?) ?? 'Español',
    favouriteGenres: ((r['favourite_genres'] as List?) ?? const []).cast<String>(),
    birthDate: _date(r['birth_date']),
  );

  // ---------------------------------------------------------------- devices --
  static MusicBoxDevice device(Row r, {required DateTime now}) {
    final lastSeen = _date(r['last_seen_at']);
    return MusicBoxDevice(
      id: r['id'] as String,
      name: r['name'] as String,
      room: (r['room'] as String?) ?? '',
      serial: r['serial'] as String,
      isOnline: lastSeen != null && now.difference(lastSeen) < onlineWindow,
      lastSync: lastSeen ?? _date(r['claimed_at']) ?? now,
      storageUsedGb: ((r['storage_used_bytes'] as num?) ?? 0) / 1e9,
      storageTotalGb: ((r['storage_total_bytes'] as num?) ?? 8e9) / 1e9,
      softwareVersion: (r['software_version'] as String?) ?? '—',
      wifiName: (r['wifi_name'] as String?) ?? '—',
    );
  }

  // --------------------------------------------------------------- messages --
  static FamilyMessage message(Row r) => FamilyMessage(
    id: r['id'] as String,
    title: r['title'] as String,
    description: (r['description'] as String?) ?? '',
    senderName: (r['sender_name'] as String?) ?? '',
    recipientDeviceId: r['device_id'] as String,
    createdAt: _date(r['created_at'])!,
    duration: Duration(milliseconds: (r['duration_ms'] as num).toInt()),
    status: _enum(DeliveryStatus.values, r['status'], DeliveryStatus.uploaded),
    scheduledFor: _date(r['scheduled_for']),
    nfcCardId: r['nfc_card_id'] as String?,
    audioPath: r['audio_path'] as String?,
    playedAt: _date(r['played_at']),
  );

  static Row messageRow(String familyId, FamilyMessage m, {String? audioPath}) => {
    if (_isUuid(m.id)) 'id': m.id,
    'family_id': familyId,
    'device_id': m.recipientDeviceId,
    'title': m.title,
    'description': m.description,
    'duration_ms': m.duration.inMilliseconds.clamp(1, 300000),
    'status': m.status == DeliveryStatus.draft ? 'draft' : 'uploaded',
    'scheduled_for': _iso(m.scheduledFor),
    'audio_path': audioPath,
    // nfc_card_id is a uuid in the database; the app links by card name
    // until cards are loaded from the server, so only send real ids.
    if (m.nfcCardId != null && _isUuid(m.nfcCardId!)) 'nfc_card_id': m.nfcCardId,
  };

  // ---------------------------------------------------------------- library --
  static AudioItem audio(Row r, {Row? availability}) => AudioItem(
    id: r['id'] as String,
    title: r['title'] as String,
    artist: (r['artist'] as String?) ?? '',
    year: (r['year'] as num?)?.toInt(),
    duration: Duration(milliseconds: (r['duration_ms'] as num).toInt()),
    category: _enum(LibraryCategory.values, r['category'], LibraryCategory.music),
    availability: _enum(Availability.values, availability?['state'], Availability.notOnDevice),
    downloadProgress: ((availability?['progress'] as num?) ?? 0).toDouble(),
    description: (r['description'] as String?) ?? '',
    audioPath: r['audio_path'] as String?,
  );

  static Row audioRow(String familyId, AudioItem a, String audioPath) => {
    if (_isUuid(a.id)) 'id': a.id,
    'family_id': familyId,
    'title': a.title.trim(),
    'artist': a.artist.trim(),
    'year': a.year,
    'category': dbName(a.category),
    'duration_ms': a.duration.inMilliseconds.clamp(1, 2147483647),
    'audio_path': audioPath,
    'description': a.description.trim(),
  };

  static Availability availability(Object? state) => _enum(Availability.values, state, Availability.notOnDevice);

  static Playlist playlist(
    Row r, {
    required List<String> itemIds,
    required int onDeviceCount,
    String? linkedCardName,
  }) => Playlist(
    id: r['id'] as String,
    name: r['name'] as String,
    itemIds: itemIds,
    onDeviceCount: onDeviceCount,
    mood: _enum(PlaylistMood.values, r['mood'], PlaylistMood.morning),
    linkedCardName: linkedCardName,
  );

  // --------------------------------------------------------------- routines --
  static Routine routine(Row r) {
    final minuteOfDay = (r['minute_of_day'] as num).toInt();
    return Routine(
      id: r['id'] as String,
      name: r['name'] as String,
      hour: minuteOfDay ~/ 60,
      minute: minuteOfDay % 60,
      weekdays: {...((r['weekdays'] as List).map((d) => (d as num).toInt()))},
      contentLabel: r['content_label'] as String,
      contentKind: _enum(RoutineContentKind.values, r['content_kind'], RoutineContentKind.playlist),
      duration: Duration(minutes: (r['duration_min'] as num).toInt()),
      isActive: r['is_active'] as bool,
      missedPolicy: _enum(MissedPolicy.values, r['missed_policy'], MissedPolicy.skip),
      pausedUntil: _date(r['paused_until']),
      lastRun: _date(r['last_run_at']),
    );
  }

  static Row routineRow(String familyId, String deviceId, Routine r) => {
    if (_isUuid(r.id)) 'id': r.id,
    'family_id': familyId,
    'device_id': deviceId,
    'name': r.name,
    'minute_of_day': r.hour * 60 + r.minute,
    'weekdays': (r.weekdays.toList()..sort()),
    'content_kind': dbName(r.contentKind),
    'content_label': r.contentLabel,
    'duration_min': r.duration.inMinutes,
    'is_active': r.isActive,
    'missed_policy': dbName(r.missedPolicy),
    'paused_until': _iso(r.pausedUntil),
  };

  // ----------------------------------------------------------- cards, dial --
  static NfcCard card(Row r) => NfcCard(
    id: r['id'] as String,
    uid: r['uid'] as String,
    name: r['name'] as String,
    colorValue: (r['color'] as num).toInt(),
    isActive: r['is_active'] as bool,
    mode: _enum(CardMode.values, r['mode'], CardMode.direct),
    contentLabel: r['content_label'] as String?,
    category: r['category'] == null ? null : _enum(LibraryCategory.values, r['category'], LibraryCategory.music),
  );

  static Row cardRow(NfcCard c) => {
    'name': c.name,
    'is_active': c.isActive,
    'mode': dbName(c.mode),
    'content_label': c.mode == CardMode.direct ? c.contentLabel : null,
    'category': c.mode == CardMode.category && c.category != null ? dbName(c.category!) : null,
  };

  static DialPosition dial(Row r) {
    final label = r['label'] as String;
    return DialPosition(
      label: label,
      shortLabel: switch (label) {
        'Family messages' => 'Messages',
        'Radio & Recordings' => 'Radio',
        _ => label,
      },
      meta: switch (r['kind']) {
        'family_messages' => 'Newest first',
        _ => switch (r['category']) {
          'music' => 'All music',
          'radio' => 'Old shows and broadcasts',
          'memories' => 'Family recordings',
          'wellbeing' => 'Calm and relaxation',
          _ => '',
        },
      },
    );
  }

  static Row dialRow(String deviceId, int position, DialPosition p) {
    final category = switch (p.label) {
      'Music' => 'music',
      'Radio & Recordings' => 'radio',
      'Memories' => 'memories',
      'Well-being' => 'wellbeing',
      _ => null,
    };
    return {
      'device_id': deviceId,
      'position': position,
      'label': p.label,
      'kind': category == null ? 'family_messages' : 'category',
      'category': category,
    };
  }

  static BoxSettings settings(Row r) => BoxSettings(
    maxVolume: (r['max_volume'] as num).toInt(),
    spokenHints: r['spoken_hints'] as bool,
    quietHours: r['quiet_hours'] as bool,
    quietFromMinutes: (r['quiet_from'] as num).toInt(),
    quietToMinutes: (r['quiet_to'] as num).toInt(),
    playbackOrder: _enum(PlaybackOrder.values, r['playback_order'], PlaybackOrder.inOrder),
    missedRoutines: _enum(MissedPolicy.values, r['missed_policy'], MissedPolicy.skip),
    messagesFirst: r['messages_first'] as bool,
    autoUpdates: r['auto_updates'] as bool,
  );

  static Row settingsRow(BoxSettings s) => {
    'max_volume': s.maxVolume,
    'spoken_hints': s.spokenHints,
    'quiet_hours': s.quietHours,
    'quiet_from': s.quietFromMinutes,
    'quiet_to': s.quietToMinutes,
    'playback_order': dbName(s.playbackOrder),
    'missed_policy': dbName(s.missedRoutines),
    'messages_first': s.messagesFirst,
    'auto_updates': s.autoUpdates,
  };

  static Map<(MemberRole, PermissionAction), bool> permissionOverrides(List<Row> rows) => {
    for (final r in rows)
      (
        _enum(MemberRole.values, r['role'], MemberRole.family),
        _enum(PermissionAction.values, r['action'], PermissionAction.addMessages),
      ): r['allowed'] as bool,
  };

  static bool _isUuid(String s) =>
      RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', caseSensitive: false).hasMatch(s);
  static bool isUuid(String s) => _isUuid(s);
}
