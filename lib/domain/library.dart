import 'package:flutter/foundation.dart';

/// The four content categories of the library (spec §2.3).
enum LibraryCategory {
  music('Music'),
  radio('Radio & Recordings'),
  memories('Memories'),
  wellbeing('Well-being');

  const LibraryCategory(this.label);
  final String label;

  static LibraryCategory? fromName(String name) => LibraryCategory.values.where((c) => c.name == name).firstOrNull;
}

/// Whether the audio file is physically on the box.
/// Rule from the spec: only `onDevice` content counts as available offline.
enum Availability { onDevice, downloading, notOnDevice }

@immutable
class AudioItem {
  const AudioItem({
    required this.id,
    required this.title,
    required this.artist,
    required this.duration,
    required this.category,
    required this.availability,
    this.year,
    this.downloadProgress = 0,
    this.description = '',
    this.audioPath,
  });

  final String id;
  final String title;
  final String artist;
  final int? year;
  final Duration duration;
  final LibraryCategory category;
  final Availability availability;

  /// 0–1, meaningful while [availability] is `downloading`.
  final double downloadProgress;
  final String description;

  /// Location of the file in cloud storage or on the phone.
  final String? audioPath;

  bool get isOnDevice => availability == Availability.onDevice;

  AudioItem copyWith({Availability? availability, double? downloadProgress, String? audioPath}) => AudioItem(
    id: id,
    title: title,
    artist: artist,
    year: year,
    duration: duration,
    category: category,
    availability: availability ?? this.availability,
    downloadProgress: downloadProgress ?? this.downloadProgress,
    description: description,
    audioPath: audioPath ?? this.audioPath,
  );
}

enum PlaylistMood { morning, decades, night }

@immutable
class Playlist {
  const Playlist({
    required this.id,
    required this.name,
    required this.itemIds,
    required this.onDeviceCount,
    required this.mood,
    this.linkedCardName,
  });

  final String id;
  final String name;
  final List<String> itemIds;
  final int onDeviceCount;
  final PlaylistMood mood;
  final String? linkedCardName;

  int get itemCount => itemIds.length;
  bool get fullyOnDevice => onDeviceCount >= itemCount;

  Playlist copyWith({List<String>? itemIds}) => Playlist(
    id: id,
    name: name,
    itemIds: itemIds ?? this.itemIds,
    onDeviceCount: onDeviceCount,
    mood: mood,
    linkedCardName: linkedCardName,
  );
}
