import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import '../core/track.dart';
import 'user_library.dart';

class Album {
  Album(this.name, this.artist, this.tracks);
  final String name;
  final String artist;
  final List<Track> tracks;
  Uint8List? get artBytes => tracks.map((t) => t.artBytes).whereType<Uint8List>().firstOrNull;
  String? get artUrl => tracks.map((t) => t.artUrl).whereType<String>().firstOrNull;

  /// An online track carrying a source album id, used to fetch the full album.
  Track? get onlineRef => tracks.where((t) => t.albumId != null).firstOrNull;
}

class Artist {
  Artist(this.name, this.tracks);
  final String name;
  final List<Track> tracks;
  int get albumCount => tracks.map((t) => t.albumKey).toSet().length;
  Uint8List? get artBytes => tracks.map((t) => t.artBytes).whereType<Uint8List>().firstOrNull;
  String? get artUrl => tracks.map((t) => t.artUrl).whereType<String>().firstOrNull;
}

enum SongSort { title, artist, album, recentlyAdded, duration }

/// Your library: local files merged with songs you saved from online sources.
class LibraryService extends ChangeNotifier {
  LibraryService(this.user) {
    user.addListener(_invalidate);
  }

  final UserLibrary user;
  List<Track> _local = [];
  List<Track>? _merged;
  Map<String, Track> _localByPath = {};
  Map<String, Track> _localById = {};
  bool _offlineMode = false;

  set offlineMode(bool value) {
    if (_offlineMode == value) return;
    _offlineMode = value;
    _invalidate();
  }

  Track resolve(Track track) {
    final resolved = user.resolve(track);
    final local = _localByPath[resolved.path];
    return local == null ? resolved : (resolved.isLocal ? local : resolved.copyWith(artBytes: local.artBytes));
  }
  bool scanning = false;
  String? error;

  void _invalidate() {
    _merged = null;
    notifyListeners();
  }

  List<Track> get tracks => _merged ??= () {
        final downloaded = user.downloadedPaths;
        final saved = user.savedOnlineTracks;
        final savedIds = saved.map((t) => t.id).toSet();
        return [
          for (final t in _local)
            if (!downloaded.contains(t.path)) t,
          for (final t in saved)
            if (!_offlineMode || user.playableFile(t) != null) resolve(t).withAddedAt(user.likedAt(t)),
          for (final t in user.downloadedTracks)
            if (!savedIds.contains(t.id)) resolve(t),
        ];
      }();

  /// Looks up a track by id, preferring the live local copy (with artwork).
  Track? byId(String id) {
    final local = _localById[id];
    if (local != null) return local;
    final s = user.stored(id);
    return s == null ? null : resolve(s);
  }

  List<Track> get liked => [for (final id in user.likedIds) ?byId(id)];

  List<Album> get albums {
    final map = <String, List<Track>>{};
    for (final t in tracks) {
      map.putIfAbsent(t.albumKey, () => []).add(t);
    }
    final list = [
      for (final e in map.values)
        Album(e.first.origin != TrackOrigin.local && e.first.album == 'Unknown album' ? e.first.title : e.first.album, e.first.artist.split(',').first.trim(),
            e..sort((a, b) => (a.trackNumber ?? 0).compareTo(b.trackNumber ?? 0))),
    ];
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  List<Artist> get artists {
    // Group case-insensitively ("ZillaKami" == "Zillakami"); show the most common spelling.
    final map = <String, List<Track>>{};
    final spellings = <String, Map<String, int>>{};
    for (final t in tracks) {
      for (final raw in t.artist.split(',')) {
        final a = raw.trim();
        if (a.isEmpty) continue;
        final key = a.toLowerCase();
        map.putIfAbsent(key, () => []).add(t);
        final counts = spellings.putIfAbsent(key, () => {});
        counts[a] = (counts[a] ?? 0) + 1;
      }
    }
    String name(String key) => spellings[key]!.entries.reduce((x, y) => y.value > x.value ? y : x).key;
    return [for (final e in map.entries) Artist(name(e.key), e.value)]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  List<Track> sorted(SongSort sort, {bool reverse = false}) {
    int cmp(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());
    final list = [...tracks];
    switch (sort) {
      case SongSort.title:
        list.sort((a, b) => cmp(a.title, b.title));
      case SongSort.artist:
        list.sort((a, b) => cmp(a.artist, b.artist));
      case SongSort.album:
        list.sort((a, b) => cmp(a.album, b.album));
      case SongSort.recentlyAdded:
        list.sort((a, b) => (b.addedAt ?? DateTime(0)).compareTo(a.addedAt ?? DateTime(0)));
      case SongSort.duration:
        list.sort((a, b) => (a.duration ?? Duration.zero).compareTo(b.duration ?? Duration.zero));
    }
    return reverse ? list.reversed.toList() : list;
  }

  List<Track> search(String q) {
    final s = q.toLowerCase().trim();
    if (s.isEmpty) return const [];
    return tracks
        .where((t) =>
            t.title.toLowerCase().contains(s) || t.artist.toLowerCase().contains(s) || t.album.toLowerCase().contains(s))
        .toList();
  }

  Future<bool> ensurePermission() async {
    if (!Platform.isAndroid) return true;
    final audio = await Permission.audio.request();
    if (audio.isGranted) return true;
    final storage = await Permission.storage.request();
    return storage.isGranted;
  }

  /// Folders to scan again once the scan that's running ends.
  List<String>? _rescan;

  Future<void> scan(List<String> folders) async {
    if (scanning) {
      _rescan = folders; // e.g. a download finished meanwhile
      return;
    }
    scanning = true;
    error = null;
    notifyListeners();
    try {
      await ensurePermission();
      final raw = await Isolate.run(() => _scanFolders(folders));
      _local = [
        for (final r in raw)
          Track(
            id: 'local:${r.path}',
            title: r.title,
            artist: r.artist,
            album: r.album,
            origin: TrackOrigin.local,
            artBytes: r.art,
            duration: r.durationMs == null ? null : Duration(milliseconds: r.durationMs!),
            uri: r.path,
            path: r.path,
            year: r.year,
            trackNumber: r.trackNumber,
            addedAt: DateTime.fromMillisecondsSinceEpoch(r.modifiedMs),
          ),
      ];
      _localByPath = {for (final t in _local) t.path!: t};
      _localById = {for (final t in _local) t.id: t};
    } catch (e) {
      error = '$e';
    } finally {
      scanning = false;
      _merged = null;
      notifyListeners();
      final again = _rescan;
      _rescan = null;
      if (again != null) unawaited(scan(again));
    }
  }
}

class _RawTrack {
  _RawTrack(this.path, this.title, this.artist, this.album, this.art, this.durationMs, this.year, this.trackNumber,
      this.modifiedMs);
  final String path, title, artist, album;
  final Uint8List? art;
  final int? durationMs, year, trackNumber;
  final int modifiedMs;
}

const audioExtensions = {'.mp3', '.m4a', '.aac', '.flac', '.ogg', '.opus', '.wav', '.wma', '.alac', '.aiff', '.mp4', '.webm'};

List<_RawTrack> _scanFolders(List<String> folders) {
  final out = <_RawTrack>[];
  final seen = <String>{};
  for (final folder in folders) {
    final dir = Directory(folder);
    if (!dir.existsSync()) continue;
    Iterable<FileSystemEntity> entries;
    try {
      entries = dir.listSync(recursive: true, followLinks: false);
    } catch (_) {
      continue;
    }
    for (final e in entries) {
      if (e is! File) continue;
      final ext = p.extension(e.path).toLowerCase();
      if (!audioExtensions.contains(ext) || !seen.add(e.path)) continue;
      final base = p.basenameWithoutExtension(e.path);
      String title = base, artist = 'Unknown artist', album = p.basename(p.dirname(e.path));
      Uint8List? art;
      int? durationMs, year, trackNumber;
      try {
        final m = readMetadata(e, getImage: true);
        if ((m.title ?? '').trim().isNotEmpty) title = cleanTag(m.title!);
        if ((m.artist ?? '').trim().isNotEmpty) artist = cleanTag(m.artist!);
        if ((m.album ?? '').trim().isNotEmpty) album = cleanTag(m.album!);
        if (m.pictures.isNotEmpty) art = m.pictures.first.bytes;
        durationMs = m.duration?.inMilliseconds;
        year = m.year?.year;
        trackNumber = m.trackNumber;
      } catch (_) {
        // Fall back to "Artist - Title" file names.
        final parts = base.split(' - ');
        if (parts.length >= 2) {
          artist = parts.first.trim();
          title = parts.sublist(1).join(' - ').trim();
        }
      }
      int modified = 0;
      try {
        modified = e.lastModifiedSync().millisecondsSinceEpoch;
      } catch (_) {}
      out.add(_RawTrack(e.path, title, artist, album, art, durationMs, year, trackNumber, modified));
    }
  }
  return out;
}
