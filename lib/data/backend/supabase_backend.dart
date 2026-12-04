// Supabase implementation of [Backend]. Table and function names match
// supabase/migrations; row-level security decides what each person may do,
// so errors from here are expected when a role lacks a permission.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/config.dart';
import '../../domain/box.dart';
import '../../domain/family.dart';
import '../../domain/library.dart';
import '../../domain/message.dart';
import '../../domain/routine.dart';
import '../audio/picked_audio.dart';
import '../audio/recording_bytes.dart';
import '../audio/recording_format.dart';
import 'backend.dart';
import 'mappers.dart';

class SupabaseBackend extends Backend {
  SupabaseBackend(this.client);

  final SupabaseClient client;
  static const bucket = 'audio';

  @override
  bool get isRemote => true;
  @override
  bool get hasSession => client.auth.currentSession != null;
  @override
  String? get currentUserId => client.auth.currentUser?.id;

  @override
  String? get currentUserName {
    final meta = client.auth.currentUser?.userMetadata ?? const {};
    for (final key in ['display_name', 'full_name', 'name']) {
      final v = meta[key];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
    return null;
  }

  @override
  String? get currentUserEmail => client.auth.currentUser?.email;

  /// The server didn't answer: with the laptop as the server, it's usually
  /// switched off, asleep, or on another network than the phone.
  static const unreachable =
      'Couldn’t reach the Music Box server. Check that it’s running and that '
      'this phone is on the same network, then try again.';

  /// Turns server errors into sentences people can act on.
  Future<T> _guard<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on AuthRetryableFetchException {
      throw const BackendException(unreachable);
    } on http.ClientException {
      throw const BackendException(unreachable);
    } on AuthException catch (e) {
      throw BackendException(switch (e.message) {
        final m when m.contains('Invalid login') => 'Wrong email or password.',
        final m when m.contains('already registered') =>
          'There is already an account with this email. Sign in instead.',
        final m when m.contains('Email not confirmed') =>
          'Confirm your email first: we sent you a link.',
        final m
            when m.contains('audience') ||
                (m.toLowerCase().contains('provider') && m.contains('not enabled')) =>
          'This sign-in option isn’t set up on the server yet.',
        final m when m.contains('nonce') => 'The sign-in expired. Try again.',
        final m => m,
      });
    } on PostgrestException catch (e) {
      throw BackendException(switch (e.message) {
        final m
            when m.contains('row-level security') ||
                m.contains('permission denied') ||
                m.contains('forbidden') =>
          'You don’t have permission to do this. Ask an administrator.',
        final m when m.contains('last_admin') =>
          'There must always be at least one administrator.',
        final m when m.contains('invalid_claim_code') =>
          'This box couldn’t be verified. Restart it and try again.',
        final m when m.contains('already_claimed') =>
          'This box belongs to another family. They need to remove it from their app first.',
        final m when m.contains('device_not_found') => 'This box was already removed from the family.',
        final m when m.contains('invitation_email_mismatch') =>
          'This invitation was sent to a different email address.',
        final m when m.contains('invitation_not_found') =>
          'This invitation has expired or was already used.',
        final m when m.contains('invitations_open_email_idx') =>
          'An invitation was already sent to this address.',
        final m when m.contains('nfc_cards_device_id_uid_key') =>
          'This card is already registered on this box.',
        _ => 'The server couldn’t save this change. Try again in a moment.',
      });
    } on StorageException catch (e) {
      throw BackendException(switch (e.statusCode) {
        '413' => 'This file is too big. The limit is 50 MB.',
        '415' =>
          'This type of file can’t be stored. Use MP3, M4A, WAV, OGG or FLAC.',
        '403' => 'You don’t have permission to do this. Ask an administrator.',
        _ =>
          'The file couldn’t be uploaded. Check the connection and try again.',
      });
    }
  }

  // ------------------------------------------------------------------- auth --
  /// Where Supabase sends people back from an email confirmation link: the app itself (musicbox://app/login-callback), or the
  /// web build's own /login-callback. Must be in Authentication → URL
  /// Configuration → Redirect URLs, or Supabase falls back to the Site URL.
  static String get _callbackUrl =>
      kIsWeb ? '${Uri.base.origin}/login-callback' : AppConfig.authCallbackLink;

  @override
  Future<void> signUp({
    required String email,
    required String password,
    required String name,
  }) => _guard(
    () => client.auth.signUp(
      email: email,
      password: password,
      data: {'display_name': name},
      // The confirmation link opens the app, which finishes the sign-in.
      emailRedirectTo: _callbackUrl,
    ),
  );

  @override
  Future<void> signIn({required String email, required String password}) =>
      _guard(
        () => client.auth.signInWithPassword(email: email, password: password),
      );

  @override
  Future<void> signOut() => _guard(() => client.auth.signOut());

  @override
  Future<bool> waitForSession({
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (hasSession) return true;
    try {
      await client.auth.onAuthStateChange
          .firstWhere((s) => s.session != null)
          .timeout(timeout);
      return true;
    } on TimeoutException {
      return false;
    }
  }

  // ------------------------------------------------------------- onboarding --
  @override
  Future<({String familyId, String profileId})> createFamily({
    required String displayName,
    required String profileName,
    required String language,
    required List<String> genres,
    DateTime? birthDate,
  }) => _guard(() async {
    final r = await client.rpc(
      'create_family',
      params: {
        'p_display_name': displayName,
        'p_relation': '',
        'p_profile_name': profileName,
        'p_language': language,
        'p_genres': genres,
        'p_birth_date': birthDate?.toIso8601String().substring(0, 10),
      },
    ) as Map<String, dynamic>;
    return (
      familyId: r['family_id'] as String,
      profileId: r['profile_id'] as String,
    );
  });

  @override
  Future<ClaimResult> claimDevice({
    required String familyId,
    required String profileId,
    required String serial,
    required String claimCode,
    required String name,
    String? wifiName,
  }) => _guard(() async {
    final r = await client.rpc(
      'claim_device',
      params: {
        'p_family': familyId,
        'p_serial': serial,
        'p_claim_code': claimCode,
        'p_profile': profileId,
        'p_name': name,
        'p_room': '',
        'p_wifi_name': wifiName,
      },
    ) as Map<String, dynamic>;
    return ClaimResult(
      deviceId: r['device_id'] as String,
      deviceSecret: r['device_secret'] as String,
    );
  });

  @override
  Future<String> acceptInvitation({
    required String token,
    required String displayName,
  }) => _guard(
    () async => await client.rpc(
      'accept_invitation',
      params: {'p_token': token, 'p_display_name': displayName},
    ) as String,
  );

  // --------------------------------------------------------------- snapshot --
  @override
  Future<FamilySnapshot?> loadSnapshot() => _guard(() async {
    final uid = currentUserId;
    if (uid == null) return null;
    final mine = await client
        .from('members')
        .select()
        .eq('user_id', uid)
        .limit(1);
    if (mine.isEmpty) return null; // signed up but no family yet → onboarding
    final familyId = mine.first['family_id'] as String;
    final now = DateTime.now();

    final results = await Future.wait([
      client.from('members').select().eq('family_id', familyId), // 0
      client
          .from('elderly_profiles')
          .select()
          .eq('family_id', familyId)
          .order('created_at'), // 1
      client
          .from('devices')
          .select()
          .eq('family_id', familyId)
          .order('claimed_at'), // 2
      client
          .from('messages')
          .select()
          .eq('family_id', familyId)
          .order('created_at', ascending: false)
          .limit(200), // 3
      client
          .from('audio_items')
          .select()
          .eq('family_id', familyId)
          .order('created_at'), // 4
      client
          .from('playlists')
          .select('*, playlist_items(audio_id, position)')
          .eq('family_id', familyId), // 5
      client.from('routines').select().eq('family_id', familyId), // 6
      client
          .from('nfc_cards')
          .select()
          .eq('family_id', familyId)
          .order('registered_at'), // 7
      client.from('role_permissions').select().eq('family_id', familyId), // 8
    ]);
    // Admin-only data: an empty list for everyone else (RLS), not an error.
    final invitations = await client
        .from('invitations')
        .select()
        .eq('family_id', familyId)
        .isFilter('accepted_at', null);

    final devices = [for (final r in results[2]) Mappers.device(r, now: now)];
    final deviceOfProfile = {
      for (final r in results[2])
        if (r['profile_id'] != null)
          r['profile_id'] as String: r['id'] as String,
    };
    final firstDevice = devices.isEmpty ? null : devices.first.id;

    List<Map<String, dynamic>> deviceAudio = const [];
    List<Map<String, dynamic>> dial = const [];
    Map<String, dynamic>? settings;
    if (firstDevice != null) {
      deviceAudio = await client
          .from('device_audio')
          .select()
          .eq('device_id', firstDevice);
      dial = await client
          .from('dial_positions')
          .select()
          .eq('device_id', firstDevice)
          .order('position');
      settings = await client
          .from('box_settings')
          .select()
          .eq('device_id', firstDevice)
          .maybeSingle();
    }
    final availabilityByAudio = {
      for (final r in deviceAudio) r['audio_id'] as String: r,
    };
    final audio = [
      for (final r in results[4])
        Mappers.audio(r, availability: availabilityByAudio[r['id']]),
    ];
    final onDevice = {
      for (final a in audio)
        if (a.isOnDevice) a.id,
    };
    final cards = [for (final r in results[7]) Mappers.card(r)];

    final members = [
      for (final r in results[0]) Mappers.member(r, currentUserId: uid),
    ];
    return FamilySnapshot(
      familyId: familyId,
      me: members.firstWhere((m) => m.isYou),
      members: members,
      invitations: [for (final r in invitations) Mappers.invitation(r)],
      permissionOverrides: Mappers.permissionOverrides(results[8]),
      profiles: [
        for (final r in results[1])
          Mappers.profile(
            r,
            deviceId: deviceOfProfile[r['id']] ?? firstDevice ?? '',
          ),
      ],
      devices: devices,
      messages: [for (final r in results[3]) Mappers.message(r)],
      audio: audio,
      playlists: [
        for (final r in results[5])
          () {
            final items =
                ((r['playlist_items'] as List?) ?? const [])
                    .cast<Map<String, dynamic>>()
                  ..sort(
                    (a, b) =>
                        (a['position'] as num).compareTo(b['position'] as num),
                  );
            final ids = [for (final i in items) i['audio_id'] as String];
            return Mappers.playlist(
              r,
              itemIds: ids,
              onDeviceCount: ids.where(onDevice.contains).length,
              linkedCardName: cards
                  .where((c) => c.contentLabel == r['name'])
                  .firstOrNull
                  ?.name,
            );
          }(),
      ],
      routines: [for (final r in results[6]) Mappers.routine(r)],
      cards: cards,
      dial: [for (final r in dial) Mappers.dial(r)],
      settings: settings == null ? null : Mappers.settings(settings),
    );
  });

  @override
  Stream<RemoteChange> watch(String familyId) {
    late final StreamController<RemoteChange> out;
    RealtimeChannel? channel;
    PostgresChangeFilter byFamily() => PostgresChangeFilter(
      type: PostgresChangeFilterType.eq,
      column: 'family_id',
      value: familyId,
    );

    out = StreamController<RemoteChange>(
      onListen: () {
        channel = client
            .channel('family-$familyId')
            .onPostgresChanges(
              event: PostgresChangeEvent.all,
              schema: 'public',
              table: 'messages',
              filter: byFamily(),
              callback: (p) {
                if (p.newRecord.isNotEmpty) out.add(MessageChanged(Mappers.message(p.newRecord)));
              },
            )
            .onPostgresChanges(
              event: PostgresChangeEvent.all,
              schema: 'public',
              table: 'devices',
              filter: byFamily(),
              callback: (p) {
                if (p.newRecord.isNotEmpty) out.add(DeviceChanged(Mappers.device(p.newRecord, now: DateTime.now())));
              },
            )
            .onPostgresChanges(
              event: PostgresChangeEvent.all,
              schema: 'public',
              table: 'nfc_cards',
              filter: byFamily(),
              callback: (p) {
                if (p.newRecord.isNotEmpty)
                  out.add(CardChanged(Mappers.card(p.newRecord)));
              },
            )
            .onPostgresChanges(
              event: PostgresChangeEvent.all,
              schema: 'public',
              table: 'device_audio',
              callback: (p) {
                final r = p.newRecord;
                if (r.isEmpty) return;
                out.add(
                  AudioAvailabilityChanged(
                    r['audio_id'] as String,
                    Mappers.availability(r['state']),
                    ((r['progress'] as num?) ?? 0).toDouble(),
                  ),
                );
              },
            )
            // Deletions: a message deleted by the family or expired (24 h
            // after it was played), a box removed from the family. Realtime
            // can't filter deletions or check them against row security (the
            // row is gone), so these come unfiltered, for every family, with
            // only the row's id; the stores ignore ids they don't hold.
            .onPostgresChanges(
              event: PostgresChangeEvent.delete,
              schema: 'public',
              table: 'messages',
              callback: (p) {
                if (p.oldRecord['id'] case final String id) out.add(MessageRemoved(id));
              },
            )
            .onPostgresChanges(
              event: PostgresChangeEvent.delete,
              schema: 'public',
              table: 'devices',
              callback: (p) {
                if (p.oldRecord['id'] case final String id) out.add(DeviceRemoved(id));
              },
            )
            .subscribe();
      },
      onCancel: () async {
        if (channel != null) await client.removeChannel(channel!);
      },
    );
    return out.stream;
  }

  // --------------------------------------------------------------- messages --
  @override
  Future<FamilyMessage> sendMessage({
    required String familyId,
    required FamilyMessage message,
    String? localAudioPath,
  }) => _guard(() async {
    // New messages get their id on the phone, so a UUID alone doesn't mean
    // the row exists: only a draft saved earlier is already on the server.
    final existing = Mappers.isUuid(message.id)
        ? await client.from('messages').select('id').eq('id', message.id).maybeSingle()
        : null;
    if (existing != null) {
      // Its audio is already stored, and after creation the database only
      // lets the app change these columns (supabase/migrations/…_permissions).
      final row = Mappers.messageRow(familyId, message);
      final saved = await client
          .from('messages')
          .update({
            for (final k in const ['title', 'description', 'status', 'scheduled_for']) k: row[k],
            'nfc_card_id': row['nfc_card_id'],
          })
          .eq('id', message.id)
          .select()
          .single();
      return Mappers.message(saved);
    }

    String? path;
    if (localAudioPath != null) {
      // Stored in a format the box plays, named after what it really is
      // (the ESP32 picks its decoder from the extension).
      final PreparedRecording audio;
      try {
        audio = prepareRecording(await readRecording(localAudioPath));
      } on RecordingFormatException catch (e) {
        throw BackendException(e.message);
      }
      path =
          '$familyId/messages/${DateTime.now().toUtc().microsecondsSinceEpoch}.${audio.extension}';
      await client.storage
          .from(bucket)
          .uploadBinary(
            path,
            audio.bytes,
            fileOptions: FileOptions(contentType: audio.contentType),
          );
    }
    final saved = await client
        .from('messages')
        .insert(Mappers.messageRow(familyId, message, audioPath: path))
        .select()
        .single();
    return Mappers.message(saved);
  });

  @override
  Future<void> deleteMessage(String id) =>
      _guard(() => client.from('messages').delete().eq('id', id));

  @override
  Future<String?> audioUrl(String storagePath) => _guard(
    () => client.storage.from(bucket).createSignedUrl(storagePath, 60 * 30),
  );

  // ---------------------------------------------------------------- library --
  @override
  Future<void> requestOnDevice({
    required String deviceId,
    required String audioId,
  }) => _guard(
    () => client.from('device_audio').upsert({
      'device_id': deviceId,
      'audio_id': audioId,
    }, ignoreDuplicates: true),
  );

  @override
  Future<void> deleteAudio(String id) => _guard(() async {
    final rows = await client
        .from('audio_items')
        .delete()
        .eq('id', id)
        .select('audio_path');
    final path = rows.isEmpty ? null : rows.first['audio_path'] as String?;
    if (path != null) {
      // The row is gone; a leftover file is harmless, so don't fail on it.
      await client.storage
          .from(bucket)
          .remove([path])
          .catchError((_) => <FileObject>[]);
    }
  });

  @override
  Future<AudioItem> uploadAudio({
    required String familyId,
    required AudioItem item,
    required PickedAudio file,
  }) => _guard(() async {
    final path = '$familyId/library/${item.id}.${file.extension}';
    final bytes = await file.readBytes();
    await client.storage
        .from(bucket)
        .uploadBinary(
          path,
          bytes,
          fileOptions: FileOptions(contentType: file.contentType),
        );
    try {
      final saved = await client
          .from('audio_items')
          .insert(Mappers.audioRow(familyId, item, path))
          .select()
          .single();
      return Mappers.audio(saved);
    } on Object {
      await client.storage
          .from(bucket)
          .remove([path])
          .catchError((_) => <FileObject>[]);
      rethrow;
    }
  });

  @override
  Future<void> addToPlaylist({
    required String playlistId,
    required String audioId,
  }) => _guard(
    () => client.from('playlist_items').upsert({
      'playlist_id': playlistId,
      'audio_id': audioId,
      'position': DateTime.now().millisecondsSinceEpoch ~/ 1000,
    }),
  );

  // --------------------------------------------------------------- routines --
  @override
  Future<void> saveRoutine({
    required String familyId,
    required String deviceId,
    required Routine routine,
  }) => _guard(
    () => client
        .from('routines')
        .upsert(Mappers.routineRow(familyId, deviceId, routine)),
  );

  @override
  Future<void> deleteRoutine(String id) =>
      _guard(() => client.from('routines').delete().eq('id', id));

  // -------------------------------------------------------------------- box --
  @override
  Future<void> renameDevice(String deviceId, String name) => _guard(
    () => client.from('devices').update({'name': name}).eq('id', deviceId),
  );

  @override
  Future<void> removeDevice(String deviceId) => _guard(() async {
    // The server returns the files of the box's messages: Storage only
    // deletes through its API. A leftover file is harmless.
    final paths = await client.rpc('remove_device', params: {'p_device': deviceId}) as List<dynamic>?;
    final files = [for (final p in paths ?? const <dynamic>[]) p as String];
    if (files.isNotEmpty) {
      await client.storage.from(bucket).remove(files).catchError((_) => <FileObject>[]);
    }
  });

  @override
  Future<void> updateCard(NfcCard card) => _guard(
    () => client
        .from('nfc_cards')
        .update(Mappers.cardRow(card))
        .eq('id', card.id),
  );

  @override
  Future<void> addCard({
    required String familyId,
    required String deviceId,
    required NfcCard card,
  }) => _guard(
    () => client.from('nfc_cards').insert({
      'id': card.id,
      'family_id': familyId,
      'device_id': deviceId,
      'uid': card.uid,
      'color': card.colorValue,
      ...Mappers.cardRow(card),
    }),
  );

  @override
  Future<void> deleteCard(String id) =>
      _guard(() => client.from('nfc_cards').delete().eq('id', id));

  @override
  Future<void> startCardRegistration(String deviceId) => _guard(
    () => client.rpc('start_card_registration', params: {'p_device': deviceId}),
  );

  @override
  Future<void> updateDial(String deviceId, int position, DialPosition p) =>
      _guard(
        () => client
            .from('dial_positions')
            .update(Mappers.dialRow(deviceId, position, p))
            .eq('device_id', deviceId)
            .eq('position', position),
      );

  @override
  Future<void> updateSettings(String deviceId, BoxSettings s) => _guard(
    () => client
        .from('box_settings')
        .update(Mappers.settingsRow(s))
        .eq('device_id', deviceId),
  );

  // ----------------------------------------------------------------- family --
  @override
  Future<void> setMemberRole({
    required String familyId,
    required String userId,
    required MemberRole role,
  }) => _guard(
    () => client
        .from('members')
        .update({'role': dbName(role)})
        .eq('family_id', familyId)
        .eq('user_id', userId),
  );

  @override
  Future<void> removeMember({
    required String familyId,
    required String userId,
  }) => _guard(
    () => client
        .from('members')
        .delete()
        .eq('family_id', familyId)
        .eq('user_id', userId),
  );

  @override
  Future<void> invite({
    required String familyId,
    required Invitation invitation,
  }) => _guard(() async {
    final row = await client
        .from('invitations')
        .insert(Mappers.invitationRow(familyId, invitation))
        .select('id')
        .single();
    await client.functions.invoke(
      'send-invitation',
      body: {'invitation_id': row['id']},
    );
  });

  @override
  Future<void> cancelInvitation({
    required String familyId,
    required String email,
  }) => _guard(
    () => client
        .from('invitations')
        .delete()
        .eq('family_id', familyId)
        .ilike('email', email)
        .isFilter('accepted_at', null),
  );

  @override
  Future<void> setPermission({
    required String familyId,
    required MemberRole role,
    required PermissionAction action,
    required bool allowed,
  }) => _guard(
    () => client.from('role_permissions').upsert({
      'family_id': familyId,
      'role': dbName(role),
      'action': dbName(action),
      'allowed': allowed,
    }),
  );
}
