import 'package:flutter/foundation.dart';

/// A physical Music Box. The box has no screen: it is driven by NFC cards,
/// a dial and buttons, and keeps its own copy of content and routines.
@immutable
class MusicBoxDevice {
  const MusicBoxDevice({
    required this.id,
    required this.name,
    required this.room,
    required this.serial,
    required this.isOnline,
    required this.lastSync,
    required this.storageUsedGb,
    required this.storageTotalGb,
    required this.softwareVersion,
    required this.wifiName,
  });

  final String id;
  final String name;
  final String room;
  final String serial;
  final bool isOnline;

  /// Last successful sync while online; "last seen" when offline.
  final DateTime lastSync;
  final double storageUsedGb;
  final double storageTotalGb;
  final String softwareVersion;
  final String wifiName;

  double get storageRatio => storageTotalGb == 0 ? 0 : storageUsedGb / storageTotalGb;

  MusicBoxDevice copyWith({String? name, bool? isOnline, DateTime? lastSync, double? storageUsedGb}) => MusicBoxDevice(
    id: id,
    name: name ?? this.name,
    room: room,
    serial: serial,
    isOnline: isOnline ?? this.isOnline,
    lastSync: lastSync ?? this.lastSync,
    storageUsedGb: storageUsedGb ?? this.storageUsedGb,
    storageTotalGb: storageTotalGb,
    softwareVersion: softwareVersion,
    wifiName: wifiName,
  );
}

/// The older person a box belongs to.
@immutable
class ElderlyProfile {
  const ElderlyProfile({
    required this.id,
    required this.name,
    required this.deviceId,
    required this.language,
    required this.favouriteGenres,
    this.birthDate,
  });

  final String id;
  final String name;
  final String deviceId;
  final String language;
  final List<String> favouriteGenres;
  final DateTime? birthDate;

  String get initial => name.isEmpty ? '?' : name.substring(0, 1).toUpperCase();
  String get boxName => name.isEmpty ? 'Music Box' : "$name's Music Box";

  ElderlyProfile copyWith({String? name, String? language, List<String>? favouriteGenres, DateTime? birthDate}) =>
      ElderlyProfile(
        id: id,
        name: name ?? this.name,
        deviceId: deviceId,
        language: language ?? this.language,
        favouriteGenres: favouriteGenres ?? this.favouriteGenres,
        birthDate: birthDate ?? this.birthDate,
      );
}
