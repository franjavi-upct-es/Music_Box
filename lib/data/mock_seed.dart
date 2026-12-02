// Sample content for tests.
// Every store in `lib/data` starts from this seed, so the whole app is
// navigable offline. Names and songs match the design canvas.

import '../domain/device.dart';
import '../domain/library.dart';
import '../domain/message.dart';
import '../domain/routine.dart';

abstract final class MockSeed {
  static const currentUserName = 'Anna';

  static List<MusicBoxDevice> devices(DateTime now) => [
    MusicBoxDevice(
      id: 'box-maria',
      name: "Maria's Music Box",
      room: 'Living room',
      serial: 'MB-4F21',
      isOnline: true,
      lastSync: now.subtract(const Duration(minutes: 3)),
      storageUsedGb: 2.1,
      storageTotalGb: 8,
      softwareVersion: '1.4.2',
      wifiName: 'Casa_Maria',
    ),
    MusicBoxDevice(
      id: 'box-jose',
      name: "José's Music Box",
      room: 'Bedroom',
      serial: 'MB-0A77',
      isOnline: false,
      lastSync: now.subtract(const Duration(days: 1, hours: 2)),
      storageUsedGb: 0.8,
      storageTotalGb: 8,
      softwareVersion: '1.4.2',
      wifiName: 'Casa_Jose',
    ),
  ];

  static const profiles = [
    ElderlyProfile(
      id: 'p-maria',
      name: 'Maria',
      deviceId: 'box-maria',
      language: 'Español',
      favouriteGenres: ['Boleros', '60s pop', 'Radio shows'],
    ),
    ElderlyProfile(
      id: 'p-jose',
      name: 'José',
      deviceId: 'box-jose',
      language: 'Español',
      favouriteGenres: ['Flamenco', 'Zarzuela'],
    ),
  ];

  static List<FamilyMessage> messages(DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    return [
      FamilyMessage(
        id: 'm1',
        title: 'Good morning, Mum',
        senderName: 'Anna',
        recipientDeviceId: 'box-maria',
        createdAt: today.add(const Duration(hours: 9, minutes: 42)),
        duration: const Duration(seconds: 48),
        status: DeliveryStatus.played,
        playedAt: today.add(const Duration(hours: 10, minutes: 5)),
      ),
      FamilyMessage(
        id: 'm2',
        title: 'Happy birthday from all of us',
        senderName: 'Javier',
        recipientDeviceId: 'box-maria',
        createdAt: today.add(const Duration(hours: 8, minutes: 10)),
        duration: const Duration(minutes: 1, seconds: 20),
        status: DeliveryStatus.delivered,
      ),
      FamilyMessage(
        id: 'm3',
        title: 'See you on Sunday',
        senderName: 'Lucía',
        recipientDeviceId: 'box-jose',
        createdAt: today.subtract(const Duration(hours: 2, minutes: 30)),
        duration: const Duration(seconds: 35),
        status: DeliveryStatus.pending,
      ),
      FamilyMessage(
        id: 'm4',
        title: 'The story of the village fiesta',
        senderName: 'Anna',
        recipientDeviceId: 'box-jose',
        createdAt: today.subtract(const Duration(days: 2, hours: 6)),
        duration: const Duration(minutes: 2, seconds: 5),
        status: DeliveryStatus.uploaded,
      ),
      FamilyMessage(
        id: 'm5',
        title: 'Your flan recipe',
        senderName: 'Anna',
        recipientDeviceId: 'box-maria',
        createdAt: today.subtract(const Duration(days: 3)),
        duration: const Duration(seconds: 52),
        status: DeliveryStatus.draft,
      ),
    ];
  }

  static const audio = [
    AudioItem(
      id: 'a1',
      title: 'Moon River',
      artist: 'Andy Williams',
      year: 1962,
      duration: Duration(minutes: 2, seconds: 43),
      category: LibraryCategory.music,
      availability: Availability.onDevice,
      description: "Added by Anna · One of Maria's favourites from the 60s.",
    ),
    AudioItem(
      id: 'a2',
      title: 'Bésame mucho',
      artist: 'Trío Los Panchos',
      year: 1951,
      duration: Duration(minutes: 3, seconds: 5),
      category: LibraryCategory.music,
      availability: Availability.onDevice,
    ),
    AudioItem(
      id: 'a3',
      title: 'Stand by Me',
      artist: 'Ben E. King',
      year: 1961,
      duration: Duration(minutes: 2, seconds: 58),
      category: LibraryCategory.music,
      availability: Availability.onDevice,
    ),
    AudioItem(
      id: 'a4',
      title: 'Cuando calienta el sol',
      artist: 'Los Hermanos Rigual',
      year: 1961,
      duration: Duration(minutes: 3, seconds: 12),
      category: LibraryCategory.music,
      availability: Availability.downloading,
      downloadProgress: 0.62,
    ),
    AudioItem(
      id: 'a5',
      title: 'Put Your Head on My Shoulder',
      artist: 'Paul Anka',
      year: 1959,
      duration: Duration(minutes: 2, seconds: 36),
      category: LibraryCategory.music,
      availability: Availability.notOnDevice,
    ),
    AudioItem(
      id: 'a6',
      title: 'La bamba',
      artist: 'Ritchie Valens',
      year: 1958,
      duration: Duration(minutes: 2, seconds: 4),
      category: LibraryCategory.music,
      availability: Availability.onDevice,
    ),
    AudioItem(
      id: 'a7',
      title: 'Unchained Melody',
      artist: 'The Righteous Brothers',
      year: 1965,
      duration: Duration(minutes: 3, seconds: 36),
      category: LibraryCategory.music,
      availability: Availability.onDevice,
    ),
    AudioItem(
      id: 'a8',
      title: 'Sunday request show, 1972',
      artist: 'Radio Nacional',
      duration: Duration(minutes: 28),
      category: LibraryCategory.radio,
      availability: Availability.onDevice,
    ),
    AudioItem(
      id: 'a9',
      title: 'Football final commentary',
      artist: 'Radio archive',
      duration: Duration(minutes: 12, seconds: 40),
      category: LibraryCategory.radio,
      availability: Availability.onDevice,
    ),
    AudioItem(
      id: 'a10',
      title: 'Wedding day, told by José',
      artist: 'Family recording',
      duration: Duration(minutes: 6, seconds: 15),
      category: LibraryCategory.memories,
      availability: Availability.onDevice,
    ),
    AudioItem(
      id: 'a11',
      title: 'Summer in the village',
      artist: 'Family recording',
      duration: Duration(minutes: 4, seconds: 50),
      category: LibraryCategory.memories,
      availability: Availability.notOnDevice,
    ),
    AudioItem(
      id: 'a12',
      title: 'Gentle rain',
      artist: 'Nature sounds',
      duration: Duration(minutes: 20),
      category: LibraryCategory.wellbeing,
      availability: Availability.onDevice,
    ),
    AudioItem(
      id: 'a13',
      title: 'Breathing, slowly',
      artist: 'Guided relaxation',
      duration: Duration(minutes: 8),
      category: LibraryCategory.wellbeing,
      availability: Availability.onDevice,
    ),
  ];

  static const playlists = [
    Playlist(
      id: 'pl1',
      name: 'Sunday mornings',
      itemIds: ['a1', 'a2', 'a3', 'a6', 'a7'],
      onDeviceCount: 5,
      mood: PlaylistMood.morning,
    ),
    Playlist(
      id: 'pl2',
      name: 'The 60s',
      itemIds: ['a1', 'a3', 'a4', 'a7'],
      onDeviceCount: 4,
      mood: PlaylistMood.decades,
      linkedCardName: 'The 60s',
    ),
    Playlist(
      id: 'pl3',
      name: 'Bedtime calm',
      itemIds: ['a12', 'a13', 'a5', 'a11'],
      onDeviceCount: 2,
      mood: PlaylistMood.night,
    ),
  ];

  static const routines = [
    Routine(
      id: 'r1',
      name: 'Morning music',
      hour: 9,
      minute: 0,
      weekdays: {1, 2, 3, 4, 5, 6, 7},
      contentLabel: 'Sunday mornings',
      duration: Duration(minutes: 30),
      isActive: true,
    ),
    Routine(
      id: 'r2',
      name: 'Sunday radio',
      hour: 11,
      minute: 0,
      weekdays: {7},
      contentLabel: 'Radio & Recordings',
      duration: Duration(minutes: 45),
      isActive: false,
    ),
    Routine(
      id: 'r3',
      name: 'Lunchtime reminder',
      hour: 13,
      minute: 30,
      weekdays: {1, 2, 3, 4, 5},
      contentLabel: "Anna's voice note",
      duration: Duration(minutes: 1),
      isActive: true,
    ),
    Routine(
      id: 'r4',
      name: 'Afternoon calm',
      hour: 16,
      minute: 30,
      weekdays: {1, 2, 3, 4, 5, 6, 7},
      contentLabel: 'Well-being',
      duration: Duration(minutes: 30),
      isActive: true,
    ),
    Routine(
      id: 'r5',
      name: 'Bedtime calm',
      hour: 21,
      minute: 30,
      weekdays: {1, 2, 3, 4, 5, 6, 7},
      contentLabel: 'Bedtime calm',
      duration: Duration(minutes: 30),
      isActive: true,
    ),
  ];
}
