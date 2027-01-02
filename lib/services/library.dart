import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import '../core/featured.dart';
import '../core/credits.dart';
import '../core/names.dart';
import '../core/remix.dart';
import '../core/track.dart';
import '../core/track_query.dart';
import 'lyrics.dart' show searchableWords;
import 'year_lookup.dart';
import 'downloads.dart' show DownloadService;
import 'export_track_identity.dart';
import 'genre_lookup.dart';
import 'song_match.dart';
import 'track_metadata.dart';
import 'user_library.dart';
import '../core/errors.dart';
import '../l10n/tr.dart';
import 'snapshot_writer.dart';

class Album {
  Album(this.name, this.artist, this.tracks);
  final String name;
  final String artist;
  final List<Track> tracks;
  late final String? artPath = tracks
      .map((t) => t.artPath)
      .whereType<String>()
      .firstOrNull;
  late final Uint8List? artBytes = tracks
      .map((t) => t.artBytes)
      .whereType<Uint8List>()
      .firstOrNull;
  late final String? artUrl = tracks
      .map((t) => t.artUrl)
      .whereType<String>()
      .firstOrNull;

  /// A release named a single, or one song under its own name. One song of a
  /// release with another name is an album you have little of.
  late final bool isSingle = _namedSingle.hasMatch(name) ||
      tracks.length == 1 && (tracks.first.album == 'Unknown album' || normalizeName(bareTitle(tracks.first.album)) == normalizeName(bareTitle(tracks.first.rawTitle)));
  static final _namedSingle = RegExp(r'(\s[-–—]\s*single|[(\[]\s*single\s*[)\]])\s*$', caseSensitive: false);
}

class Artist {
  Artist(this.name, this.tracks);
  final String name;
  final List<Track> tracks;
  late final int albumCount = tracks.map((t) => t.albumKey).toSet().length;
  late final String? artPath = tracks
      .map((t) => t.artPath)
      .whereType<String>()
      .firstOrNull;
  late final Uint8List? artBytes = tracks
      .map((t) => t.artBytes)
      .whereType<Uint8List>()
      .firstOrNull;
  late final String? artUrl = tracks
      .map((t) => t.artUrl)
      .whereType<String>()
      .firstOrNull;
}

/// Your songs of one genre.
class Genre {
  Genre(this.name, this.tracks);
  final String name;
  final List<Track> tracks;
}

enum SongSort { title, artist, album, recentlyAdded, duration }

/// Your library: local files merged with songs you saved from online sources.
class LibraryService extends ChangeNotifier {
  LibraryService(this.user, {this.artworkDirectory})
    : _tracksRevision = user.tracksRevision,
      _availabilityRevision = user.availabilityRevision,
      _downloadsRevision = user.downloadsRevision {
    user.addListener(_userChanged);
    user.findByFingerprint = _byFingerprint;
  }

  final UserLibrary user;
  final Directory? artworkDirectory;
  bool _disposed = false;
  List<Track> _local = [];
  Iterable<Track> get localTracks sync* {
    yield* _local;
  }

  /// Every file in your folders, downloads too, as its own tags have it.
  Iterable<Track> get files => _local;

  /// The files you have yourself: not the copies Arion downloaded, which
  /// belong to the songs they were downloaded for.
  Iterable<Track> get ownFiles {
    final downloaded = user.downloadedPaths;
    return _local.where((t) => !downloaded.contains(t.path));
  }

  List<Track>? _merged;
  List<Track>? _liked;
  List<Album>? _albums;
  List<Artist>? _artists;
  List<Genre>? _genres;
  final _sorted = <(SongSort, bool), List<Track>>{};
  List<(Track, String, String, String)>? _searchIndex;
  int _tracksRevision;
  int _availabilityRevision;
  int _downloadsRevision;
  int _metadataRevision = 0;
  int get metadataRevision => _metadataRevision;
  List<Track>? _likedForView;
  List<Track> get likedForView => _likedForView ??= List.unmodifiable([
    for (final id in user.likedIds)
      if (_ownFile(id) ?? user.stored(id) case final track?) user.withOwnEdits(track),
  ]);
  Track? _ownFile(String id) => switch (_localById[id]) { final local? => user.withOwnEdits(local), _ => null };

  final _downloadArt = <String, (String?, Uint8List?)>{};
  int _contentRevision = 0;
  int get contentRevision => _contentRevision;
  Map<String, _FileStamp> _stamps = {};
  Map<String, Track> _localByPath = {};
  Map<String, Track> _localById = {};
  bool _offlineMode = false;

  set offlineMode(bool value) {
    if (_offlineMode == value) return;
    _offlineMode = value;
    _invalidate();
  }

  Track resolve(Track track) => user.withAlbumCover(_withLocalArtwork(user.resolve(track)));

  Track resolveForDisplay(Track track) =>
      user.withAlbumCover(_withLocalArtwork(user.resolveForDisplay(track)));

  Track _withLocalArtwork(Track resolved) {
    // A remix without a picture of its own wears its original's.
    if (resolved.remix case final remix?) {
      final original = resolved.artUrl == null && resolved.artBytes == null && resolved.artPath == null ? _localById[remix.source.id] : null;
      return original == null ? resolved : resolved.copyWith(artBytes: original.artBytes, artPath: original.artPath);
    }
    final downloaded = _downloadArt[resolved.path];
    if (downloaded != null) {
      return resolved.copyWith(artPath: downloaded.$1, artBytes: downloaded.$2);
    }
    final local = _localByPath[resolved.path];
    return local == null
        ? resolved
        : (resolved.isLocal
              ? user.withOwnEdits(local)
              : resolved.copyWith(
                  artBytes: local.artBytes,
                  artPath: local.artPath,
                ));
  }

  bool scanning = false;

  /// Your folders have been read at least once since Arion started.
  bool hasScanned = false;
  String? error;

  void _userChanged() {
    final revision = user.tracksRevision;
    final availability = user.availabilityRevision;
    final downloads = user.downloadsRevision;
    if (_tracksRevision == revision &&
        _availabilityRevision == availability &&
        _downloadsRevision == downloads) {
      return;
    }
    final metadataChanged = _tracksRevision != revision || _offlineMode;
    _availabilityRevision = availability;
    _tracksRevision = revision;
    _downloadsRevision = downloads;
    _forgetDeleted();
    _invalidate(metadataChanged: metadataChanged);
  }

  /// A deleted download leaves the list at once, not at the next scan: with
  /// no song to belong to any more, it would show as a file of your own.
  void _forgetDeleted() {
    final gone = user.deletedDownloads.difference(user.downloadedPaths);
    if (gone.isEmpty || !_local.any((t) => gone.contains(t.path))) return;
    _local = [for (final t in _local) if (!gone.contains(t.path)) t];
    _localByPath = {for (final t in _local) t.path!: t};
    _localById = {for (final t in _local) t.id: t};
    _stamps = {for (final e in _stamps.entries) if (!gone.contains(e.key)) e.key: e.value};
  }

  /// Your songs by genre, the biggest first. A song counts under each of its
  /// genres; those whose genre isn't known (yet) are under none.
  List<Genre> get genres => _genres ??= _groupGenres();

  List<Genre> _groupGenres() {
    final map = <String, List<Track>>{};
    for (final t in tracks) {
      if (t.isPodcast || t.isRadio) continue;
      for (final g in GenreLookup.genresOf(t)) {
        map.putIfAbsent(g, () => []).add(t);
      }
    }
    final list = [for (final e in map.entries) Genre(e.key, List.unmodifiable(e.value))]
      ..sort((a, b) {
        final bySize = b.tracks.length.compareTo(a.tracks.length);
        return bySize != 0 ? bySize : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    return List.unmodifiable(list);
  }

  /// Genres were found for songs: the list is made again.
  void genresChanged() {
    if (_disposed) return;
    _genres = null;
    notifyListeners();
  }

  /// A name with "&" or "," in it turned out to be one artist (or not): the
  /// list of artists is made again.
  void artistNamesChanged() {
    if (_disposed) return;
    _artists = null;
    notifyListeners();
  }

  void _invalidate({bool notify = true, bool metadataChanged = true}) {
    if (metadataChanged) {
      _metadataRevision++;
      _likedForView = null;
    }
    _contentRevision++;
    _merged = null;
    _liked = null;
    _albums = null;
    _artists = null;
    _genres = null;
    _sorted.clear();
    _searchIndex = null;
    if (notify) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _rescan = null;
    user.removeListener(_userChanged);
    super.dispose();
  }

  final _fingerprints = <String, String>{};

  /// Your files by fingerprint, made again after a scan finds changes.
  Map<String, Track>? _byPrint;
  List<Track>? _printed;

  /// Your scanned file behind a [Remix.fingerprint].
  Track? _byFingerprint(String wanted) {
    if (_byPrint == null || !identical(_printed, _local)) {
      _printed = _local;
      _byPrint = {};
      for (final t in _local) {
        _byPrint!.putIfAbsent(_fingerprints[t.id] ??= Remix.fingerprint(t.id), () => t);
      }
    }
    final found = _byPrint![wanted];
    return found == null ? null : user.withOwnEdits(found);
  }

  List<Track> get tracks => _merged ??= () {
    final downloaded = user.downloadedPaths;
    final saved = user.savedOnlineTracks;
    final savedIds = saved.map((t) => t.id).toSet();
    return [
      for (final t in _local)
        if (!downloaded.contains(t.path)) user.withOwnEdits(t),
      for (final t in saved)
        if (!_offlineMode || user.playableFileForDisplay(t) != null)
          resolveForDisplay(t).withAddedAt(user.likedAt(t)),
      for (final t in user.downloadedTracksForDisplay)
        if (!savedIds.contains(t.id) && !t.isPodcast) resolveForDisplay(t),
      // Remixes are songs of yours whether or not they are liked.
      for (final t in user.remixes)
        if (!savedIds.contains(t.id) && (!_offlineMode || user.playableFileForDisplay(t) != null)) resolveForDisplay(t),
    ];
  }();

  LibrarySongLookup songLookup() => librarySongLookup(
    tracks,
    hasFile: (track) => user.playableFile(track) != null,
    isLiked: user.isLiked,
    offline: _offlineMode,
  );

  /// Looks up a track by id, preferring the live local copy (with artwork).
  Track? byId(String id) {
    final local = _localById[id];
    if (local != null) return _withLocalArtwork(local);
    final s = user.stored(id);
    return s == null ? null : resolveForDisplay(s);
  }

  List<Track> get liked =>
      _liked ??= List.unmodifiable([for (final id in user.likedIds) ?byId(id)]);

  List<Album> get albums => _albums ??= _groupAlbums();

  List<Album> _groupAlbums() {
    final map = <String, List<Track>>{};
    for (final t in tracks) {
      map.putIfAbsent(t.albumKey, () => []).add(t);
    }
    final list = [
      for (final e in map.values)
        Album(
          e.first.origin != TrackOrigin.local &&
                  e.first.album == 'Unknown album'
              ? e.first.title
              : e.first.shownAlbum,
          e.first.artist.split(',').first.trim(),
          List.unmodifiable(e..sort(Track.compareAlbumOrder)),
        ),
    ];
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return List.unmodifiable(list);
  }

  List<Artist> get artists => _artists ??= _groupArtists();

  List<Artist> _groupArtists() {
    // Group case-insensitively ("ZillaKami" == "Zillakami"); show the most common spelling.
    final map = <String, List<Track>>{};
    final spellings = <String, Map<String, int>>{};
    for (final t in tracks) {
      // The same names the song's credit links to: "A & B", "A feat. B", "A, B".
      for (final part in creditParts(t.credit)) {
        if (!part.isName) continue;
        final a = part.text.trim();
        if (a.isEmpty) continue;
        final key = a.toLowerCase();
        map.putIfAbsent(key, () => []).add(t);
        final counts = spellings.putIfAbsent(key, () => {});
        counts[a] = (counts[a] ?? 0) + 1;
      }
    }
    String name(String key) =>
        spellings[key]!.entries.reduce((x, y) => y.value > x.value ? y : x).key;
    final list = [
      for (final e in map.entries)
        Artist(name(e.key), List.unmodifiable(e.value)),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return List.unmodifiable(list);
  }

  /// The sources your songs by [artist] come from, the one with most of them
  /// first. Files of your own and remixes come from none.
  List<String> sourcesOf(String artist) {
    final wanted = normalizeName(artist);
    final counts = <TrackOrigin, int>{};
    for (final a in artists) {
      if (normalizeName(a.name) != wanted) continue;
      for (final t in a.tracks) {
        if (t.origin == TrackOrigin.local || t.origin == TrackOrigin.remix) continue;
        counts[t.origin] = (counts[t.origin] ?? 0) + 1;
      }
    }
    final found = counts.keys.toList()..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    return [for (final origin in found) origin.name];
  }

  List<Track> sorted(SongSort sort, {bool reverse = false}) =>
      _sorted.putIfAbsent(
        (sort, reverse),
        () => reverse
            ? List.unmodifiable(
                (_sorted[(sort, false)] ??= _sortTracks(sort)).reversed,
              )
            : _sortTracks(sort),
      );

  List<Track> _sortTracks(SongSort sort) {
    final lower = <String, String>{};
    int cmp(String a, String b) => lower
        .putIfAbsent(a, a.toLowerCase)
        .compareTo(lower.putIfAbsent(b, b.toLowerCase));
    final list = [...tracks];
    switch (sort) {
      case SongSort.title:
        list.sort((a, b) => cmp(a.title, b.title));
      case SongSort.artist:
        list.sort((a, b) => cmp(a.artist, b.artist));
      case SongSort.album:
        list.sort((a, b) => cmp(a.shownAlbum, b.shownAlbum));
      case SongSort.recentlyAdded:
        list.sort(
          (a, b) =>
              (b.addedAt ?? DateTime(0)).compareTo(a.addedAt ?? DateTime(0)),
        );
      case SongSort.duration:
        list.sort(
          (a, b) => (a.duration ?? Duration.zero).compareTo(
            b.duration ?? Duration.zero,
          ),
        );
    }
    return List.unmodifiable(list);
  }

  List<Track> search(String q) {
    final s = q.toLowerCase().trim();
    if (s.isEmpty) return const [];
    final fields = FieldQuery(q);
    if (!fields.isEmpty) {
      if (fields.years.isNotEmpty) YearLookup.shared?.want(tracks);
      if (fields.genres.isNotEmpty) GenreLookup.shared?.want(tracks);
      return tracks.where(trackMatcher(q, genresOf: GenreLookup.genresOf, yearOf: YearLookup.yearFor)).toList();
    }
    final index = _searchIndex ??= [
      for (final t in tracks)
        (
          t,
          t.title.toLowerCase(),
          t.artist.toLowerCase(),
          t.album.toLowerCase(),
        ),
    ];
    final phrase = searchableWords(s);
    return [
      for (final (track, title, artist, album) in index)
        if (title.contains(s) || artist.contains(s) || album.contains(s) || (FieldQuery.sung?.call(track, phrase) ?? false)) track,
    ];
  }

  /// Android keeps the device's music from Arion.
  bool notAllowed = false;

  AppLifecycleListener? _back;

  /// Opens Arion's page in Android's settings, and looks for music again on
  /// the way back.
  Future<void> openPermissions(List<String> folders) async {
    _back?.dispose();
    _back = AppLifecycleListener(onResume: () {
      _back?.dispose();
      _back = null;
      unawaited(scan(folders));
    });
    await openAppSettings();
  }

  Future<bool> ensurePermission() async {
    if (!Platform.isAndroid) return true;
    final audio = await Permission.audio.request();
    if (audio.isGranted) return true;
    final storage = await Permission.storage.request();
    return storage.isGranted;
  }

  /// Newly downloaded tracks already belong to the user library. Index their
  /// embedded picture directly instead of walking the music folders again.
  Future<void> indexDownloadArtwork(String path) async {
    final covers = artworkDirectory?.path;
    if (covers == null) return;
    final track = await Isolate.run(
      () => _scanFolders(const [], const {}, covers, onlyPath: path)[path]?.$2,
    );
    if (!_disposed &&
        track != null &&
        (track.artPath != null || track.art != null)) {
      _downloadArt[path] = (track.artPath, track.art);
    }
  }

  /// Resolves a file selected for playback to its existing library track.
  static Future<String> fileDigest(String path) async => '${await sha256.bind(File(path).openRead()).first}';

  Future<Track?> resolveOpenedFile(String path) async {
    if (!audioExtensions.contains(p.extension(path).toLowerCase()) ||
        !await File(path).exists()) {
      return null;
    }
    final download = user.trackForDownload(path);
    if (download != null) return resolve(download);

    // A file that was copied when you liked it is that copy, while it is
    // still the file that was copied.
    if (user.keptCopy('local:$path') case (final id, final digest)) {
      final copy = File(id.substring(6));
      if (await copy.exists() && await fileDigest(path) == (digest ?? await fileDigest(copy.path))) {
        if (byId(id) case final kept?) return kept;
      }
    }

    if (ExportTrackIdentity.supports(path)) {
      final key = await Isolate.run(() => ExportTrackIdentity.read(path));
      final original = key == null ? null : user.trackForExport(key);
      if (original != null) {
        return resolve(original.copyWith(openedFile: path));
      }
    }
    return readOpenedFile(path);
  }

  /// Reads a standalone file from its tags without adding it to the library.
  Future<Track?> readOpenedFile(String path) async {
    final covers = artworkDirectory?.path;
    final raw = await Isolate.run(
      () => _scanFolders(const [], const {}, covers, onlyPath: path)[path]?.$2,
    );
    if (raw == null) return null;
    return Track(
      id: 'local:${raw.path}',
      title: raw.title,
      artist: raw.artist,
      album: raw.album,
      origin: TrackOrigin.local,
      artBytes: raw.art,
      artPath: raw.artPath,
      duration: raw.durationMs == null
          ? null
          : Duration(milliseconds: raw.durationMs!),
      uri: raw.path,
      path: raw.path,
      year: raw.year,
      genres: raw.genres,
      trackNumber: raw.trackNumber,
      discNumber: raw.discNumber,
      addedAt: DateTime.fromMillisecondsSinceEpoch(raw.modifiedMs),
    );
  }

  /// Publish a newly added cover without walking or regrouping the library.
  Future<void> refreshEmbeddedArtwork(String path) async {
    await indexDownloadArtwork(path);
    if (!_disposed && _downloadArt.containsKey(path)) notifyListeners();
  }

  /// Folders to scan again once the scan that's running ends.
  List<String>? _rescan;

  /// When each of your files turned up, by path (milliseconds). A file keeps
  /// its own date when you copy it in, which says nothing about when that was.
  Map<String, int>? _added;
  File? get _addedFile => artworkDirectory == null ? null : File(p.join(artworkDirectory!.path, 'added.json'));

  Map<String, int> _readAdded() {
    try {
      final data = jsonDecode(savedText(_addedFile?.readAsStringSync() ?? '{}')) as Map;
      return {
        for (final MapEntry(:key, :value) in data.entries)
          if (value is int) key as String: value,
      };
    } catch (_) {
      // None yet, or unreadable: start over from the files' own dates.
      return {};
    }
  }

  /// Dates the files not seen before. The first time, by when each last
  /// changed on this device; after that, now.
  void _dateNewFiles(Map<String, (_FileStamp, _RawTrack?)> raw) {
    final added = _added ??= _readAdded();
    final first = added.isEmpty;
    final now = DateTime.now().millisecondsSinceEpoch;
    var changed = false;
    for (final MapEntry(key: path, value: ((_, modified, touched), _)) in raw.entries) {
      if (added.containsKey(path)) continue;
      added[path] = first ? max(modified, touched) ~/ 1000 : now;
      changed = true;
    }
    final file = _addedFile;
    if (!changed || file == null) return;
    try {
      file.parent.createSync(recursive: true);
      File('${file.path}.part')
        ..writeAsStringSync(jsonEncode(added))
        ..renameSync(file.path);
    } on FileSystemException {
      // Kept for this run.
    }
  }

  Future<void> scan(List<String> folders) async {
    if (_disposed) return;
    if (scanning) {
      _rescan = folders; // e.g. a download finished meanwhile
      return;
    }
    scanning = true;
    error = null;
    notAllowed = false;
    notifyListeners();
    try {
      if (!await ensurePermission()) {
        // Still scan: folders Arion owns stay readable. But say why the
        // device's music may be missing instead of showing an empty list.
        notAllowed = true;
        error = tr('Arion isn’t allowed to read music on this device. Allow it in Android settings → Apps → Arion → Permissions.');
      }
      final stamps = _stamps;
      final covers = artworkDirectory?.path;
      final raw = await Isolate.run(
        () => _scanFolders(folders, stamps, covers),
      );
      if (_disposed) return;
      final unchanged =
          raw.length == stamps.length &&
          raw.values.every((entry) => entry.$2 == null);
      if (unchanged) return;
      _dateNewFiles(raw);
      _local = [
        for (final MapEntry(key: path, value: (_, data)) in raw.entries)
          if (data case final r?)
            Track(
              id: 'local:${r.path}',
              title: r.title,
              artist: r.artist,
              album: r.album,
              origin: TrackOrigin.local,
              artBytes: r.art,
              artPath: r.artPath,
              duration: r.durationMs == null
                  ? null
                  : Duration(milliseconds: r.durationMs!),
              uri: r.path,
              path: r.path,
              year: r.year,
              genres: r.genres,
              trackNumber: r.trackNumber,
              discNumber: r.discNumber,
              addedAt: DateTime.fromMillisecondsSinceEpoch(_added![path]!),
            )
          // (Gone from the list if it was deleted while the scan ran.)
          else
            ?_localByPath[path],
      ];
      _localByPath = {for (final t in _local) t.path!: t};
      _localById = {for (final t in _local) t.id: t};
      for (final entry in raw.entries) {
        if (entry.value.$2 != null) _downloadArt.remove(entry.key);
      }
      _stamps = {for (final entry in raw.entries) entry.key: entry.value.$1};
      // The scan may have listed a download that was deleted meanwhile.
      _forgetDeleted();
      _invalidate(notify: false);
    } catch (e) {
      error = friendlyError(e);
    } finally {
      scanning = false;
      hasScanned = true;
      if (!_disposed) notifyListeners();
      final again = _rescan;
      _rescan = null;
      if (again != null) unawaited(scan(again));
    }
  }
}

class _RawTrack {
  _RawTrack(
    this.path,
    this.title,
    this.artist,
    this.album,
    this.art,
    this.artPath,
    this.durationMs,
    this.year,
    this.trackNumber,
    this.discNumber,
    this.modifiedMs, [
    this.genres = const [],
  ]);
  final String path, title, artist, album;
  final Uint8List? art;
  final String? artPath;
  final int? durationMs, year, trackNumber, discNumber;
  final int modifiedMs;
  final List<String> genres;

  Map<String, Object?> toCache() => {
    'title': title,
    'artist': artist,
    'album': album,
    'art': artPath,
    'durationMs': durationMs,
    'year': year,
    'trackNumber': trackNumber,
    'discNumber': discNumber,
    'modifiedMs': modifiedMs,
    'genres': genres,
  };

  factory _RawTrack.fromCache(String path, Map<dynamic, dynamic> data) =>
      _RawTrack(
        path,
        data['title'] as String,
        data['artist'] as String,
        data['album'] as String,
        null,
        data['art'] as String?,
        data['durationMs'] as int?,
        data['year'] as int?,
        data['trackNumber'] as int?,
        data['discNumber'] as int?,
        data['modifiedMs'] as int,
        [for (final g in (data['genres'] as List? ?? const [])) if (g is String) g],
      );
}

const audioExtensions = {
  '.mp3',
  '.m4a',
  '.m4b',
  '.aac',
  '.flac',
  '.ogg',
  '.opus',
  '.wav',
  '.wma',
  '.alac',
  '.aif',
  '.aiff',
  '.mp4',
  '.webm',
};

typedef _FileStamp = (int size, int modified, int changed);

Map<String, (_FileStamp, _RawTrack?)> _scanFolders(
  List<String> folders,
  Map<String, _FileStamp> stamps,
  String? covers, {
  String? onlyPath,
}) {
  final out = <String, (_FileStamp, _RawTrack?)>{};
  final seen = <String>{};
  if (covers != null) {
    try {
      Directory(covers).createSync(recursive: true);
    } on FileSystemException {
      covers = null;
    }
  }
  final indexFile = covers == null || onlyPath != null
      ? null
      // v2 added disc numbers and v3 genres; files are read once more to
      // fill them in.
      : File(p.join(covers, 'metadata-v5.json'));
  if (indexFile != null) {
    for (final old in const ['metadata-v1.json', 'metadata-v2.json', 'metadata-v3.json', 'metadata-v4.json']) {
      try {
        File(p.join(covers!, old)).deleteSync();
      } on FileSystemException {
        // Already gone.
      }
    }
  }
  final cached = stamps.isEmpty
      ? _readScanCache(indexFile)
      : const <String, dynamic>{};
  var readNewMetadata = false;
  final entries = onlyPath == null ? filesUnder(folders) : [File(onlyPath)];
  for (final e in entries) {
    final ext = p.extension(e.path).toLowerCase();
    if (!audioExtensions.contains(ext) || !seen.add(e.path)) continue;
    final FileStat stat;
    try {
      stat = e.statSync();
    } on FileSystemException {
      continue;
    }
    if (stat.type != FileSystemEntityType.file) continue;
    final stamp = (
      stat.size,
      stat.modified.microsecondsSinceEpoch,
      stat.changed.microsecondsSinceEpoch,
    );
    if (stamps[e.path] == stamp) {
      out[e.path] = (stamp, null);
      continue;
    }
    final entry = cached[e.path];
    if (entry case {
      'stamp': [final int size, final int modified, final int changed],
      'track': final Map data,
    } when stamp == (size, modified, changed)) {
      try {
        final track = _RawTrack.fromCache(e.path, data);
        if (track.artPath == null || File(track.artPath!).existsSync()) {
          out[e.path] = (stamp, track);
          continue;
        }
      } catch (_) {
        // A stale or incomplete cache entry can always be read from audio again.
      }
    }
    readNewMetadata = true;
    final base = p.basenameWithoutExtension(e.path);
    String title = base,
        artist = 'Unknown artist',
        album = p.basename(p.dirname(e.path));
    Uint8List? art;
    String? artPath;
    int? durationMs, year, trackNumber, discNumber;
    var genres = const <String>[];
    try {
      final m = readMetadata(e, getImage: true);
      if ((m.title ?? '').trim().isNotEmpty) title = cleanTag(m.title!);
      if ((m.artist ?? '').trim().isNotEmpty) artist = cleanTag(m.artist!);
      if ((m.album ?? '').trim().isNotEmpty) album = cleanTag(m.album!);
      if (m.pictures.isNotEmpty) art = m.pictures.first.bytes;
      durationMs = m.duration?.inMilliseconds;
      year = m.year?.year;
      trackNumber = m.trackNumber;
      discNumber = m.discNumber;
      genres = _genresIn(e);
    } catch (_) {
      // Fall back to "Artist - Title" file names.
      final parts = base.split(' - ');
      if (parts.length >= 2) {
        artist = parts.first.trim();
        title = parts.sublist(1).join(' - ').trim();
      }
    }
    if (art != null && covers != null) {
      try {
        final stored = File(p.join(covers, sha256.convert(art).toString()));
        if (!stored.existsSync()) {
          final work = Directory(covers).createTempSync('.cover-');
          try {
            final temporary = File(p.join(work.path, 'cover'));
            temporary.writeAsBytesSync(art);
            temporary.renameSync(stored.path);
          } finally {
            work.deleteSync(recursive: true);
          }
        }
        artPath = stored.path;
        art = null;
      } on FileSystemException {
        // Keep the embedded cover in memory when the cache is unwritable.
      }
    }
    out[e.path] = (
      stamp,
      _RawTrack(
        e.path,
        title,
        artist,
        album,
        art,
        artPath,
        durationMs,
        year,
        trackNumber,
        discNumber,
        stat.modified.millisecondsSinceEpoch,
        genres,
      ),
    );
  }
  final previousCount = stamps.isEmpty ? cached.length : stamps.length;
  if (indexFile != null && (out.length != previousCount || readNewMetadata)) {
    final previous = stamps.isEmpty ? cached : _readScanCache(indexFile);
    final next = <String, dynamic>{};
    for (final MapEntry(key: path, value: (stamp, track)) in out.entries) {
      if (track == null) {
        if (previous.containsKey(path)) next[path] = previous[path];
      } else if (track.art == null) {
        next[path] = {
          'stamp': [stamp.$1, stamp.$2, stamp.$3],
          'track': track.toCache(),
        };
      }
    }
    // Songs on a drive that isn't there now are not read anew when it is back.
    final away = [for (final folder in folders) if (!Directory(folder).existsSync()) folder];
    for (final MapEntry(key: path, :value) in previous.entries) {
      if (!next.containsKey(path) && away.any((folder) => p.isWithin(folder, path))) next[path] = value;
    }
    try {
      final temporary = File('${indexFile.path}.part');
      temporary.writeAsStringSync(jsonEncode(next));
      temporary.renameSync(indexFile.path);
    } on FileSystemException {
      // The current scan is still usable if the index cannot be persisted.
    }
  }
  return out;
}

List<String> _genresIn(File file) => TrackMetadata.genresIn(file);

/// Every file in [directories] and below, also where one of the folders can't
/// be read.
Iterable<File> filesUnder(List<String> directories) sync* {
  final pending = [for (final directory in directories) Directory(directory)];
  while (pending.isNotEmpty) {
    final dir = pending.removeLast();
    if (p.basename(dir.path) == DownloadService.stagingFolder) continue;
    try {
      for (final entry in dir.listSync(followLinks: false)) {
        if (entry is File) yield entry;
        if (entry is Directory) pending.add(entry);
      }
    } on FileSystemException {
      // An unavailable folder does not hide the rest of the library.
    }
  }
}

Map<String, dynamic> _readScanCache(File? file) {
  if (file == null) return const {};
  try {
    return jsonDecode(savedText(file.readAsStringSync())) as Map<String, dynamic>;
  } catch (_) {
    return const {};
  }
}
