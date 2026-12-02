import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:shared_preferences/shared_preferences.dart';

import 'backend/backend.dart';
import 'backend/mappers.dart';
import 'box_store.dart';
import 'stores.dart';

/// Restores local records and persists edits without requiring an account.
Future<void> openLocalWorkspace(ProviderContainer container) async {
  final prefs = SharedPreferencesAsync();
  const prefix = 'music_box.local.';
  final saved = await prefs.getAll(
    allowList: {
      for (final key in const ['devices', 'messages', 'library', 'routines', 'cards', 'dial', 'settings'])
        '$prefix$key',
    },
  );
  var writes = Future<void>.value();
  final issues = container.read(syncIssuesProvider.notifier);

  void bind<T>(
    String section,
    ProviderListenable<T> provider,
    void Function(T) hydrate,
    T Function(Object?) decode,
    Object Function(T) encode,
  ) {
    final key = '$prefix$section';
    if (saved[key] case final String data) {
      try {
        hydrate(decode(jsonDecode(data)));
      } on Object {
        issues.report(BackendException('Saved $section could not be read on this device.'));
      }
    }
    container.listen(provider, (_, value) {
      final data = jsonEncode(encode(value));
      writes = writes.then((_) => prefs.setString(key, data)).catchError((Object error) {
        issues.report(const BackendException('Couldn’t save the last change on this device.'));
      });
    });
  }

  Iterable<Row> rows(Object? value) => (value as List).cast<Row>();

  bind(
    'devices',
    devicesProvider,
    container.read(devicesProvider.notifier).hydrate,
    (data) => [for (final row in rows(data)) Mappers.device(row, now: DateTime.now())],
    (devices) => [
      for (final device in devices)
        {
          'id': device.id,
          'name': device.name,
          'serial': device.serial,
          'software_version': device.softwareVersion,
          'wifi_name': device.wifiName,
          'claimed_at': device.lastSync.toIso8601String(),
          'storage_total_bytes': 0,
        },
    ],
  );
  bind(
    'messages',
    messagesProvider,
    container.read(messagesProvider.notifier).hydrate,
    (data) => rows(data).map(Mappers.message).toList(),
    (messages) => [
      for (final message in messages)
        {
          ...Mappers.messageRow('', message, audioPath: message.audioPath),
          'id': message.id,
          'created_at': message.createdAt.toIso8601String(),
        },
    ],
  );
  bind(
    'library',
    libraryProvider,
    container.read(libraryProvider.notifier).hydrate,
    (data) => rows(data).map(Mappers.audio).toList(),
    (items) => [for (final item in items) Mappers.audioRow('', item, item.audioPath ?? '')],
  );
  bind(
    'routines',
    routinesProvider,
    container.read(routinesProvider.notifier).hydrate,
    (data) => rows(data).map(Mappers.routine).toList(),
    (routines) => [for (final routine in routines) Mappers.routineRow('', '', routine)],
  );
  bind(
    'cards',
    nfcCardsProvider,
    container.read(nfcCardsProvider.notifier).hydrate,
    (data) => rows(data).map(Mappers.card).toList(),
    (cards) => [
      for (final card in cards) {...Mappers.cardRow(card), 'id': card.id, 'uid': card.uid, 'color': card.colorValue},
    ],
  );
  bind(
    'dial',
    dialProvider,
    container.read(dialProvider.notifier).hydrate,
    (data) => rows(data).map(Mappers.dial).toList(),
    (positions) => [for (final (index, position) in positions.indexed) Mappers.dialRow('', index, position)],
  );
  bind(
    'settings',
    boxSettingsProvider,
    container.read(boxSettingsProvider.notifier).hydrate,
    (data) => Mappers.settings(data as Row),
    Mappers.settingsRow,
  );
}
