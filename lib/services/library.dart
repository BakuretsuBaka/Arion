import 'dart:io';
import 'dart:isolate';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import '../core/track.dart';

class Album {
  Album(this.name, this.artist, this.tracks);
  final String name;
  final String artist;
  final List<Track> tracks;
  Uint8List? get artBytes => tracks.map((t) => t.artBytes).whereType<Uint8List>().firstOrNull;
}

class Artist {
  Artist(this.name, this.tracks);
  final String name;
  final List<Track> tracks;
  int get albumCount => tracks.map((t) => t.album).toSet().length;
  Uint8List? get artBytes => tracks.map((t) => t.artBytes).whereType<Uint8List>().firstOrNull;
}

enum SongSort { title, artist, album, recentlyAdded, duration }

class LibraryService extends ChangeNotifier {
  List<Track> _tracks = [];
  bool scanning = false;
  String? error;

  List<Track> get tracks => _tracks;

  List<Album> get albums {
    final map = <String, List<Track>>{};
    for (final t in _tracks) {
      map.putIfAbsent('${t.album}\u0000${t.artist}', () => []).add(t);
    }
    final list = [
      for (final e in map.entries)
        Album(e.key.split('\u0000').first, e.key.split('\u0000').last,
            e.value..sort((a, b) => (a.trackNumber ?? 0).compareTo(b.trackNumber ?? 0))),
    ];
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  List<Artist> get artists {
    final map = <String, List<Track>>{};
    for (final t in _tracks) {
      map.putIfAbsent(t.artist, () => []).add(t);
    }
    return [for (final e in map.entries) Artist(e.key, e.value)]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  List<Track> sorted(SongSort sort, {bool reverse = false}) {
    int cmp(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());
    final list = [..._tracks];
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
    return _tracks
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

  Future<void> scan(List<String> folders) async {
    if (scanning) return;
    scanning = true;
    error = null;
    notifyListeners();
    try {
      await ensurePermission();
      final raw = await Isolate.run(() => _scanFolders(folders));
      _tracks = [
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
    } catch (e) {
      error = '$e';
    } finally {
      scanning = false;
      notifyListeners();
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

const audioExtensions = {'.mp3', '.m4a', '.aac', '.flac', '.ogg', '.opus', '.wav', '.wma', '.alac', '.aiff', '.mp4'};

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
        if ((m.title ?? '').trim().isNotEmpty) title = m.title!.trim();
        if ((m.artist ?? '').trim().isNotEmpty) artist = m.artist!.trim();
        if ((m.album ?? '').trim().isNotEmpty) album = m.album!.trim();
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
