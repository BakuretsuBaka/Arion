import 'song_match.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/credits.dart';
import '../core/external_track.dart';
import '../core/featured.dart';
import 'archive_upload.dart';
import 'local_upload.dart';
import '../core/names.dart';
import '../core/play_context.dart';
import '../core/remix.dart';
import '../core/track.dart';
import 'album_folders.dart';
import 'lrc_files.dart';
import 'export_track_identity.dart';
import 'snapshot_writer.dart';
import 'sync_merge.dart';

part 'user_library_sync.dart';

/// A named group of playlists in Your Library, like Spotify's folders.
class PlaylistFolder {
  PlaylistFolder({required this.id, required this.name});

  final String id;
  String name;

  Map<String, dynamic> toJson() => {'id': id, 'name': name};

  factory PlaylistFolder.fromJson(Map<String, dynamic> j) =>
      PlaylistFolder(id: j['id'] as String, name: j['name'] as String);
}

class Playlist {
  Playlist({
    required this.id,
    required this.name,
    required this.created,
    List<String>? trackIds,
    this.cover,
    this.description,
    this.savedFrom,
    this.pinned = false,
    this.folder,
    Map<String, int>? added,
  }) : trackIds = trackIds ?? [],
       added = added ?? {};

  /// When each song was added (milliseconds); songs added before Arion kept
  /// this have none.
  final Map<String, int> added;

  DateTime? addedAt(String trackId) {
    final ms = added[trackId];
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  final String id;
  String name;
  bool pinned;

  /// The id of the folder it is in, if any.
  String? folder;

  /// Custom cover picked by the user (a file in the app's data folder).
  String? cover;

  /// Optional text shown under the name, like Spotify's playlist description.
  String? description;

  /// For a saved online playlist: the playlist it was saved from (its link).
  final String? savedFrom;
  final DateTime created;
  final List<String> trackIds;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'created': created.millisecondsSinceEpoch,
    'tracks': trackIds,
    'cover': ?cover,
    'description': ?description,
    'savedFrom': ?savedFrom,
    if (pinned) 'pinned': true,
    'folder': ?folder,
    if (added.isNotEmpty)
      'added': {
        for (final id in trackIds)
          id: ?added[id],
      },
  };

  factory Playlist.fromJson(Map<String, dynamic> j) => Playlist(
    id: j['id'] as String,
    name: j['name'] as String,
    created: DateTime.fromMillisecondsSinceEpoch(j['created'] as int),
    trackIds: List<String>.from(j['tracks'] as List),
    cover: j['cover'] as String?,
    description: j['description'] as String?,
    savedFrom: j['savedFrom'] as String?,
    pinned: j['pinned'] == true,
    folder: j['folder'] as String?,
    added: {
      if (j['added'] case final Map<dynamic, dynamic> m)
        for (final e in m.entries)
          if (e.key is String && e.value is int && (e.value as int) > 0 && (e.value as int) < 8640000000000000) e.key as String: e.value as int,
    },
  );
}

/// Where [UserLibrary.coverPath] keeps the picture you gave an artist.
String artistCoverKey(String name) => 'artist:${normalizeName(name)}';

/// The same for a genre's picture.
String genreCoverKey(String name) => 'genre:${name.toLowerCase()}';

/// Liked songs, playlists and downloads — persisted as JSON.
///
/// Liking a song (online or local) adds it to the library: liked online songs
/// show up in Songs, Albums and Artists next to local files, grouped into the
/// same album when the album/artist match.
class UserLibrary extends ChangeNotifier {
  UserLibrary._(this._file);

  final File _file;
  final Map<String, Track> _tracks = {};
  final Map<String, DateTime> _liked = {};
  final List<Playlist> playlists = [];

  /// The songs made in Audio Lab; each is in [_tracks] like any other.
  final Set<String> _remixIds = {};

  /// Your scanned file with this fingerprint (see [Remix.fingerprint]), for a
  /// remix restored from a backup or another device.
  Track? Function(String fingerprint)? findByFingerprint;

  /// Also those that came in with a shared playlist.
  List<Track> get remixes => [
    for (final id in {..._remixIds, ..._liked.keys, for (final pl in _collections) ...pl.trackIds})
      if (_tracks[id] case final t? when t.remix != null) t,
  ];

  bool hasRemix(String id) => _tracks[id]?.remix != null;

  void saveRemix(Track t) {
    assert(t.remix != null);
    // What Audio Lab holds is newer than an earlier "Edit metadata".
    _appEdits.remove(t.id);
    _editedTags.remove(t.id);
    _tracks[t.id] = t;
    _remixIds.add(t.id);
    _changed();
  }

  /// The remix is gone; the song it was made from stays as it is.
  void deleteRemix(String id) {
    if (!hasRemix(id)) return;
    _remixIds.remove(id);
    _liked.remove(id);
    for (final pl in [..._collections]) {
      pl.trackIds.remove(id);
      pl.added.remove(id);
    }
    removeCover(id);
    forgetPlayed(id);
    _tracks.remove(id);
    _prune();
    _changed();
  }

  /// The song a remix plays: your file where it is now, the download where
  /// there is one, else the song as saved.
  Track sourceOf(Track remix) {
    final saved = (_tracks[remix.id]?.remix ?? remix.remix!).source;
    if (saved.id.startsWith('local#')) return findByFingerprint?.call(saved.id) ?? saved;
    // A file of another device: what stands in for it here.
    if (saved.id.startsWith('file:')) return switch (_tracks[standInOf(saved.id)]) { final t? => resolve(t), _ => saved };
    // A file's id names its place.
    if (saved.isLocal && saved.path == null && saved.id.startsWith('local:')) return saved.copyWith(path: saved.id.substring(6), uri: saved.id.substring(6));
    final now = _tracks[saved.id] ?? saved;
    return resolve(now.remix == null ? now : saved);
  }

  /// [t], or for a remix the song to download so it plays offline.
  Track toDownload(Track t) => t.remix == null ? t : sourceOf(t);

  /// The originals of the remixes among your liked songs, and of those in
  /// offline playlists: needed offline as much as the remixes themselves,
  /// however a remix got there.
  Set<String>? _likedSourcesCache, _offlineSourcesCache;
  Set<String> get _likedSources => _likedSourcesCache ??= _sourcesOf(_liked.keys);
  Set<String> get _offlineSources => _offlineSourcesCache ??= _sourcesOf(_offlineTrackIds);
  Set<String> _sourcesOf(Iterable<String> ids) => {for (final id in ids) ?_tracks[id]?.remix?.source.id};

  /// Forgets what is needed offline, after likes or offline playlists change.
  void _forgetDemand() {
    _offlineTrackIdsCache = null;
    _likedSourcesCache = null;
    _offlineSourcesCache = null;
  }

  /// [t] is wanted offline for remixes made from it, not for itself.
  bool onlyForRemixes(Track t) =>
      !_liked.containsKey(t.id) && !_offlineTrackIds.contains(t.id) && (_likedSources.contains(t.id) || _offlineSources.contains(t.id));

  /// Whether a remix you liked or keep offline is made from [t].
  bool isRemixOriginal(Track t) => _likedSources.contains(t.id) || _offlineSources.contains(t.id);

  /// A remix no longer liked doesn't hold on to its original's download.
  void _releaseSource(Track t) {
    if (t.remix?.source case final source? when !_wanted(source.id)) {
      _deleteDownload(source.id);
      onUnliked?.call(_tracks[source.id] ?? source);
    }
  }

  /// Playlist folders, oldest first.
  final List<PlaylistFolder> folders = [];

  /// Artists you follow, by [followKey], with their name as you saw it.
  final Map<String, String> _followed = {};

  /// Artists you chose not to hear, kept the same way.
  final Map<String, String> _blocked = {};

  /// Albums saved with their heart, like Spotify: in your library, but only
  /// downloaded when you turn on their download.
  final List<Playlist> savedAlbums = [];

  /// Podcast episodes saved to Your Episodes: a list of its own, so it can be
  /// kept offline like a playlist without showing among your playlists.
  final Playlist savedEpisodes = Playlist(
    id: episodesId,
    name: 'Your Episodes',
    created: DateTime.fromMillisecondsSinceEpoch(0),
  );
  static const episodesId = 'your-episodes';

  /// Newest episodes downloaded by themselves (see NewEpisodes). Always kept
  /// offline, and removed once heard.
  final Playlist newEpisodes = Playlist(
    id: 'new-episodes',
    name: 'New episodes',
    created: DateTime.fromMillisecondsSinceEpoch(0),
  );

  /// Playlists, saved albums and episodes (all can be kept offline).
  Iterable<Playlist> get _collections => [...playlists, ...savedAlbums, ..._mixes, savedEpisodes, newEpisodes];

  /// Arion's own lists (On Repeat, …) while they are kept downloaded. Not
  /// shown among your playlists.
  final List<Playlist> _mixes = [];

  Playlist? mix(String key) => _mixes.where((m) => m.id == 'mix:$key').firstOrNull;

  Playlist createMix(String key, String name, List<Track> tracks) {
    for (final t in tracks) {
      _remember(t);
    }
    final m = Playlist(id: 'mix:$key', name: name, created: DateTime.now(), trackIds: [for (final t in tracks) t.id]);
    _mixes.add(m);
    _changed();
    return m;
  }

  void removeMix(Playlist m) {
    _mixes.remove(m);
    _offline.remove(m.id);
    _prune();
    _changed();
  }

  /// The list changed: download what is new and drop what left it, like songs
  /// added to or removed from an offline playlist. An empty list is ignored,
  /// so clearing the history doesn't delete files.
  void updateMix(String key, List<Track> tracks) {
    final m = mix(key);
    if (m == null || tracks.isEmpty) return;
    final ids = [for (final t in tracks) t.id];
    if (ids.join('\n') == m.trackIds.join('\n')) return;
    final old = m.trackIds.toSet();
    for (final t in tracks) {
      _remember(t);
    }
    m.trackIds
      ..clear()
      ..addAll(ids);
    _prune();
    _changed();
    final added = [for (final t in tracks) if (!old.contains(t.id)) t];
    if (isOffline(m) && added.isNotEmpty) onWantOffline?.call(added);
  }

  void keepNewEpisode(Track t) {
    if (_offline.add(newEpisodes.id)) _forgetDemand();
    addToPlaylist(newEpisodes, t);
  }

  void dropNewEpisode(String id) {
    newEpisodes.added.remove(id);
    removeFromPlaylist(newEpisodes, id);
  }

  /// What Your Episodes shows: downloaded new ones first, then the saved ones,
  /// latest first.
  List<Track> get yourEpisodes => [
    for (final id in {...newEpisodes.trackIds.reversed, ...savedEpisodes.trackIds.reversed}) ?stored(id),
  ];

  /// Episodes that play without internet, the latest downloaded first.
  List<Track> get downloadedEpisodes => [
    for (final id in _downloads.keys.toList().reversed)
      if (_tracks[id] case final t? when t.isPodcast && downloadedPathForDisplay(t) != null) resolveForDisplay(t),
  ];

  bool isEpisodeSaved(Track t) => savedEpisodes.trackIds.contains(t.id);

  void toggleSavedEpisode(Track t) {
    if (isEpisodeSaved(t)) {
      savedEpisodes.added.remove(t.id);
      removeFromPlaylist(savedEpisodes, t.id);
    } else {
      addToPlaylist(savedEpisodes, t);
    }
  }
  final Map<String, String> _downloads = {};
  final _unreadableDownloads = <String>{};
  final _editedTags = <String>{};

  /// Tags changed inside Arion only, for files that can't be written to: song
  /// id → title, artist, album and genres, and under 'was' the same as they were
  /// before, where that is known.
  final _appEdits = <String, Map<String, Object>>{};

  /// Tags you wrote into your own files, for your other devices' copies: song
  /// id → title, artist and album, and the genres where you changed those.
  final _fileEdits = <String, Map<String, Object>>{};

  /// [track] is a song whose file was just given these tags.
  void noteFileEdit(Track track, {List<String>? genres}) {
    if (track.id.startsWith('local:')) {
      _fileEdits[track.id] = {
        'title': track.rawTitle, 'artist': track.rawArtist, 'album': track.album,
        'genres': ?genres ?? _fileEdits[track.id]?['genres'],
      };
    }
    // One that is in no list isn't stored, but its edit is still to be sent.
    if (_tracks.containsKey(track.id)) return updateTrack(track);
    _changed();
  }

  void forgetFileEdit(String id) {
    if (_fileEdits.remove(id) != null) _scheduleSave();
  }

  /// Edits of your files that a backup brought back, by [_fingerprint], until
  /// the file they belong to turns up.
  final _savedEdits = <String, Map<String, Object>>{};

  static final _fingerprints = <String, String>{};
  static String _fingerprint(String id) => _fingerprints[id] ??= sha256.convert(utf8.encode(id)).toString();

  static Map<String, Object>? _readEdit(Object? raw, {bool original = false}) => raw is Map &&
          raw['title'] is String && raw['artist'] is String && raw['album'] is String && raw['genres'] is List
      ? {
          'title': raw['title'] as String,
          'artist': raw['artist'] as String,
          'album': raw['album'] as String,
          'genres': (raw['genres'] as List).whereType<String>().toList(),
          if (!original) 'was': ?_readEdit(raw['was'], original: true),
        }
      : null;

  static Map<String, Object> _tagsOf(Track t) =>
      {'title': t.rawTitle, 'artist': t.rawArtist, 'album': t.album, 'genres': [...t.genres]};

  /// An edit as your other devices get it: each knows the original itself.
  static Map<String, Object> _withoutWas(Map<String, Object> edit) => {...edit}..remove('was');

  Map<String, Object>? _appEdit(String id) {
    if (_appEdits[id] case final edit?) return edit;
    if (_savedEdits.isEmpty || !id.startsWith('local:')) return null;
    final saved = _savedEdits.remove(_fingerprint(id));
    return saved == null ? null : _appEdits[id] = saved;
  }

  bool hasAppEdit(String id) => _appEdit(id) != null;

  /// Keeps these tags for the song [id] instead of writing them into its file.
  /// [was] is the song as it was shown before.
  void editInApp(String id, {required String title, required String artist, required String album, required List<String> genres, Track? was}) {
    final edited = _appEdit(id), before = _tracks[id] ?? was;
    final original = edited != null ? edited['was'] : before == null ? null : _tagsOf(before);
    _appEdits[id] = {'title': title, 'artist': artist, 'album': album, 'genres': genres, 'was': ?original};
    _changed();
  }

  /// Back to what the file says.
  void undoAppEdit(String id) {
    // Also what a backup brought back for it, or that would take its place.
    final saved = id.startsWith('local:') && _savedEdits.remove(_fingerprint(id)) != null;
    if (_appEdits.remove(id) != null || saved) _changed();
  }

  /// The web links of your own files: local song id → the link of the same
  /// song met online.
  final _ownLinks = <String, String>{};
  String? ownLink(String id) => _sameFile(id) ? _ownLinks[id] : null;

  /// The online song a file of your own stood in for. A shared playlist or a
  /// backup has that one in its place, as the file exists only here.
  final _ownCopies = <String, Track>{};

  bool hasOwnCopy(String id) => _ownCopy(id) != null;

  Track? _ownCopy(String id) => _sameFile(id) ? _ownCopies[id] : null;

  /// The size and time of a file when a link was remembered for it.
  final _linkStamps = <String, (int, int)>{};

  /// False when another file, or one changed outside Arion, is now where the
  /// link's file was. A file that has gone keeps its link: it is still that song.
  bool _sameFile(String id) {
    final then = _linkStamps[id];
    if (then == null) return true;
    final stat = FileStat.statSync(id.substring(6));
    return stat.type != FileSystemEntityType.file || (stat.size, stat.modified.millisecondsSinceEpoch) == then;
  }

  /// [id] is getting a link: whatever was remembered about an earlier file at
  /// that place goes, and this one is noted.
  void _stampLink(String id) {
    if (!id.startsWith('local:')) return;
    if (!_sameFile(id)) {
      _ownLinks.remove(id);
      _ownCopies.remove(id);
    }
    final stat = FileStat.statSync(id.substring(6));
    if (stat.type == FileSystemEntityType.file) _linkStamps[id] = (stat.size, stat.modified.millisecondsSinceEpoch);
  }

  /// Online songs that stand in for files of your other devices: the song's id
  /// → the file as sync names it, and the links known for it. The file takes
  /// its place once it is here.
  final _standIns = <String, (String, Map<String, dynamic>)>{};
  Set<String> get standIns => {..._standIns.keys};

  /// Each stand-in's file, as sync names it, with the links known for it.
  List<({String file, Map<String, dynamic> links, Track track})> get standInFiles => [
    for (final MapEntry(:key, value: (file, links)) in _standIns.entries)
      if (_tracks[key] case final track?) (file: file, links: links, track: track),
  ];

  /// The file [id] stands in for, or null.
  String? standsInFor(String id) => _standIns[id]?.$1;

  /// The song that stands in for the file [sent], or null.
  String? standInOf(String sent) => _standInIds[sent];
  final _standInIds = <String, String>{};

  void _standIn(String id, String file, Map<String, dynamic> links) {
    _standIns[id] = (file, links);
    _standInIds[file] = id;
  }

  /// What was found behind the page link of a file that isn't here, where
  /// only the link came.
  final linkedSongs = <String, ({String link, Track song})>{};

  /// The file [id] stood in for is here, as [file].
  void settleStandIn(String id, Track file) {
    final was = _standIns.remove(id);
    if (was == null) return;
    _standInIds.remove(was.$1);
    for (final map in [_covers, _albumCovers]) {
      if (map.remove(id) case final value?) map.putIfAbsent(file.id, () => value);
    }
    if (_appEdits.remove(id) case final edit?) _appEdits.putIfAbsent(file.id, () => _withoutWas(edit));
    replaceTrack(id, file);
    _prune();
  }

  void noteOwnCopy(String id, Track online) {
    // A link with a query may hold a key, so that one isn't kept.
    if (online.isLocal || (online.origin == TrackOrigin.link && (Uri.tryParse(online.uri ?? '')?.hasQuery ?? true))) return;
    _stampLink(id);
    _ownCopies[id] = online;
    _changed(tracksChanged: false);
  }

  /// [t] as it can leave this device; null for a file that has no online copy.
  Track? onlineCopy(Track t) => t.isLocal ? _ownCopy(t.id) : t;

  /// Remembers [link] for your file [id]; the first one met stays.
  void noteOwnLink(String id, String link) {
    _stampLink(id);
    if (_ownLinks.containsKey(id)) return;
    _ownLinks[id] = link;
    _changed(tracksChanged: false);
  }

  /// Files of yours you uploaded for a link: id → the link, when it expires
  /// (0 never) and the size the file had. Never shown to anyone by itself.
  final _uploads = <String, (String, int, int)>{};

  /// For how many hours each expiring link in [_uploads] was made.
  final _uploadHours = <String, int>{};

  /// When each link in [_uploads] was made, for your devices to keep the newest.
  /// Not known for those from before this was kept.
  final _uploadTimes = <String, int>{};

  /// The link from an earlier upload of [id] that still works, or null. With a
  /// [lifetime] (in hours, below 0 for good), only one made to last that long.
  String? uploadLink(String id, {int? size, int? lifetime, DateTime? now}) {
    final found = _uploads[id];
    if (found == null || (size != null && found.$3 != size) || _replaced(id, found.$3)) return null;
    final (link, expires, _) = found;
    if (lifetime != null && (expires == 0 ? lifetime >= 0 : _uploadHours[link] != lifetime)) return null;
    if (expires == 0) return link;
    final left = expires - (now ?? DateTime.now()).millisecondsSinceEpoch;
    return left < const Duration(minutes: 2).inMilliseconds ? null : link;
  }

  /// When each uploaded file was last written, as of its upload.
  final _uploadStamps = <String, int>{};

  /// Whether another file, or a changed one, is where the uploaded one was.
  /// Not for a file that has gone: its link is still that song.
  bool _replaced(String id, int size) {
    if (!id.startsWith('local:')) return false;
    final stat = FileStat.statSync(id.substring(6));
    if (stat.type != FileSystemEntityType.file) return false;
    final stamp = _uploadStamps[id];
    return stat.size != size || (stamp != null && stamp != stat.modified.millisecondsSinceEpoch);
  }

  void _stamp(String id, int size) {
    _uploadStamps.remove(id);
    if (!id.startsWith('local:')) return;
    final stat = FileStat.statSync(id.substring(6));
    if (stat.type == FileSystemEntityType.file && stat.size == size) _uploadStamps[id] = stat.modified.millisecondsSinceEpoch;
  }

  /// Arion is about to write tags, a cover or lyrics into [path]. It stays
  /// the same song, so call what this returns once written and its upload
  /// link stays with it.
  void Function() aboutToEdit(String path) {
    final id = 'local:$path';
    var upload = _uploads[id];
    if (upload != null && _replaced(id, upload.$3)) upload = null;
    final linked = _linkStamps.containsKey(id) && _sameFile(id);
    final jamCopies = [
      for (final entry in _hostCopies.entries)
        if (entry.value.id == id && hostCopy(entry.key) != null) entry.key,
    ];
    if (upload == null && !linked && jamCopies.isEmpty) return () {};
    return () {
      final stat = FileStat.statSync(path);
      if (stat.type != FileSystemEntityType.file) return;
      if (upload != null) {
        _uploads[id] = (upload.$1, upload.$2, stat.size);
        _stamp(id, stat.size);
      }
      if (linked) _linkStamps[id] = (stat.size, stat.modified.millisecondsSinceEpoch);
      for (final key in jamCopies) {
        if (_hostCopies[key]?.id == id) _hostCopyStamps[key] = (stat.size, stat.modified.millisecondsSinceEpoch);
      }
      _changed(tracksChanged: false);
    };
  }

  void noteUpload(String id, String link, {required DateTime? expires, required int size, int? hours, DateTime? at}) {
    _uploads[id] = (link, expires?.millisecondsSinceEpoch ?? 0, size);
    if (expires != null && hours != null) _uploadHours[link] = hours;
    _uploadTimes[link] = (at ?? DateTime.now()).millisecondsSinceEpoch;
    _stamp(id, size);
    _changed(tracksChanged: false);
  }

  /// Covers given to songs that had none: song id → file in [_coverFolder].
  final _covers = <String, String>{};
  Directory get _coverFolder => Directory(p.join(_file.parent.path, 'song_covers'));

  String? coverPath(String id) {
    final name = _covers[id];
    return name == null ? null : p.join(_coverFolder.path, name);
  }

  /// Covers chosen for an album, by song: they go before the song's own, which
  /// comes back when the choice is removed.
  final _albumCovers = <String, String>{};

  String? albumCoverPath(String id) {
    final name = _albumCovers[id];
    return name == null ? null : p.join(_coverFolder.path, name);
  }

  Track withAlbumCover(Track t) {
    final path = albumCoverPath(t.id);
    return path == null ? t : t.copyWith(artPath: path);
  }

  Future<void> setAlbumCover(List<String> ids, Uint8List jpg) async {
    if (ids.isEmpty) return;
    await _coverFolder.create(recursive: true);
    final name = 'album-${sha256.convert(utf8.encode(ids.first))}-${DateTime.now().microsecondsSinceEpoch}.jpg';
    await File(p.join(_coverFolder.path, name)).writeAsBytes(jpg, flush: true);
    _dropAlbumCovers(ids);
    for (final id in ids) {
      _albumCovers[id] = name;
    }
    _changed();
  }

  void removeAlbumCover(List<String> ids) {
    if (!ids.any(_albumCovers.containsKey)) return;
    _dropAlbumCovers(ids);
    _changed();
  }

  /// Forgets the chosen cover of [ids], and its file once no song has it.
  void _dropAlbumCovers(List<String> ids) {
    final old = {for (final id in ids) ?_albumCovers.remove(id)};
    for (final name in old.difference(_albumCovers.values.toSet())) {
      try {
        File(p.join(_coverFolder.path, name)).deleteSync();
      } on FileSystemException {
        // Already gone.
      }
    }
  }

  Future<void> setCover(String id, Uint8List jpg) async {
    await _coverFolder.create(recursive: true);
    // A new name each time, so a replaced picture isn't shown from the image
    // cache.
    final name = '${sha256.convert(utf8.encode(id))}-${DateTime.now().microsecondsSinceEpoch}.jpg';
    await File(p.join(_coverFolder.path, name)).writeAsBytes(jpg, flush: true);
    _deleteSongCover(id);
    _covers[id] = name;
    _changed();
  }

  void removeCover(String id) {
    if (!_covers.containsKey(id)) return;
    _deleteSongCover(id);
    _covers.remove(id);
    _changed();
  }

  void _deleteSongCover(String id) {
    final path = coverPath(id);
    if (path == null) return;
    try {
      File(path).deleteSync();
    } on FileSystemException {
      // Already gone.
    }
  }

  /// Keeps the length of a song that came without one, as the player learned it.
  void learnDuration(Track t, Duration d) {
    if (d < const Duration(seconds: 1) || t.isRadio || t.isPodcast) return;
    final stored = _tracks[t.id];
    if (stored == null || stored.duration != null) return;
    _tracks[t.id] = stored.copyWith(duration: d);
    _changed();
  }

  Track _withCover(Track song) {
    final large = _largeCovers[song.id];
    final t = large == null || song.artUrl == large ? song : song.copyWith(artUrl: large);
    final path = albumCoverPath(t.id) ?? coverPath(t.id);
    return path == null ? t : t.copyWith(artPath: path);
  }

  /// Called when songs are liked (used to download them).
  void Function(List<Track> tracks)? onLiked;

  /// Called when a song is unliked, after its downloaded copy was deleted.
  void Function(Track track)? onUnliked;

  /// Songs may have stopped being wanted offline.
  void Function()? onPruned;

  /// Called with songs that should be downloaded (offline playlists).
  void Function(List<Track> tracks)? onWantOffline;

  /// Playlists kept available offline.
  final Set<String> _offline = {};

  /// Recently played, newest first: songs played on their own, and the
  /// albums and playlists you played from (like Spotify).
  final _historyTracks = <String, Track>{};
  File get _historyFile =>
      File(p.join(_file.parent.path, 'library-history.json'));
  Future<void>? _pendingHistorySave;

  void _saveHistory() {
    notifyListeners();
    _pendingHistorySave ??= Future.delayed(
      const Duration(milliseconds: 300),
      () {
        _pendingHistorySave = null;
        final referenced = {
          for (final item in _recent) ...?item.context?.trackIds,
        };
        _historyTracks.removeWhere((id, _) => !referenced.contains(id));
        _writer.saveLatestJson(_historyFile, {
          'tracks': Map.of(_historyTracks),
          'recent': [for (final item in _recent) item.toJson()],
          'recentStations': [
            for (final station in recentStations) station.toJson(),
          ],
        }, background: _historyTracks.length > 200);
      },
    );
  }

  final List<RecentItem> _recent = [];
  List<RecentItem> get recent => List.unmodifiable(_recent);

  void _addRecentItem(RecentItem item) {
    item.at = DateTime.now().millisecondsSinceEpoch;
    _recent.removeWhere((x) => x.key == item.key);
    _recent.insert(0, item);
    if (_recent.length > 30) _recent.removeRange(30, _recent.length);
    _saveHistory();
  }

  void addRecent(Track t) => _addRecentItem(RecentItem.song(t));

  /// [tracks] are kept so an album or online playlist can be reopened.
  void addRecentContext(PlayContext c, List<Track> tracks) {
    if (_recent.firstOrNull?.key == c.key) return; // still playing from it
    final ids = c.trackIds.toSet();
    for (final t in tracks) {
      if (ids.contains(t.id) && !_tracks.containsKey(t.id)) {
        _historyTracks.putIfAbsent(t.id, () => t);
      }
    }
    _addRecentItem(RecentItem.from(c));
  }

  // ---- radio ----
  /// Radio stations saved with ♡ ("Your stations"), newest first.
  final List<Track> stations = [];

  /// Stations you listened to, newest first.
  final List<Track> recentStations = [];

  bool isStationSaved(Track t) => stations.any((s) => s.id == t.id);

  void toggleStation(Track t) {
    if (!stations.any((s) => s.id == t.id)) {
      stations.insert(0, t);
    } else {
      stations.removeWhere((s) => s.id == t.id);
    }
    _changed(tracksChanged: false);
  }

  void addRecentStation(Track t) {
    if (recentStations.firstOrNull?.id == t.id) return;
    recentStations
      ..removeWhere((s) => s.id == t.id)
      ..insert(0, t);
    if (recentStations.length > 20) {
      recentStations.removeRange(20, recentStations.length);
    }
    _saveHistory();
  }

  /// Whether you liked this song or put it in a list.
  bool uses(String id) => _liked.containsKey(id) || playlists.any((pl) => pl.trackIds.contains(id));

  /// The song [id] is now [next] (a file that moved): likes and lists follow.
  void replaceTrack(String id, Track next) {
    _remember(next);
    for (final remix in remixes) {
      if (remix.remix!.source.id == id) _tracks[remix.id] = remix.copyWith(remix: Remix(next, remix.remix!.fx));
    }
    _hostCopies.updateAll((key, copy) {
      if (copy.id != id) return copy;
      final stamp = _hostStamp(next);
      if (stamp != null) _hostCopyStamps[key] = stamp;
      return next;
    });
    if (_liked.remove(id) case final at?) _liked[next.id] = at;
    for (final pl in [...playlists, ...savedAlbums]) {
      final i = pl.trackIds.indexOf(id);
      if (i < 0) continue;
      final at = pl.added.remove(id);
      if (pl.trackIds.contains(next.id)) {
        // In the list already: once is enough.
        pl.trackIds.removeAt(i);
        _placing[pl]?.remove(id);
        continue;
      }
      pl.trackIds[i] = next.id;
      if (_placing[pl] case final order?) {
        final slot = order.indexOf(id);
        if (slot >= 0) order[slot] = next.id;
      }
      if (at != null) pl.added[next.id] = at;
    }
    _renameRecent(id, next);
    _changed();
  }

  /// Files of yours that were copied into Arion's folder: the original's id →
  /// the copy's and what the original held, so opening the original again is
  /// still the song you liked. 1.20.57 didn't keep the latter.
  final _keptCopies = <String, (String, String?)>{};
  (String, String?)? keptCopy(String id) => _keptCopies[id];

  /// The file [id] is now [next]: liked, in the same playlists, and with what
  /// Arion knows about it.
  void moveFile(String id, Track next, {String? digest}) {
    void move<T>(Map<String, T> map) {
      if (map.remove(id) case final value?) map[next.id] = value;
    }

    move(_covers);
    move(_albumCovers);
    move(_appEdits);
    move(_fileEdits);
    move(_ownLinks);
    move(_ownCopies);
    if (_linkStamps.remove(id) != null) {
      // The same song, wherever and however it was written.
      final stat = FileStat.statSync(next.id.substring(6));
      if (stat.type == FileSystemEntityType.file) _linkStamps[next.id] = (stat.size, stat.modified.millisecondsSinceEpoch);
    }
    if (_uploads[id] case (_, _, final size) when _replaced(id, size)) _uploads.remove(id);
    _uploadStamps.remove(id);
    move(_uploads);
    if (_uploads[next.id] case (_, _, final size)) _stamp(next.id, size);
    if (_editedTags.remove(id)) {
      _editedTags.add(next.id);
      if (_tracks[id] case final old?) next = next.copyWith(title: old.rawTitle, artist: old.rawArtist, album: old.album);
    }
    _keptCopies[id] = (next.id, digest);
    replaceTrack(id, next);
  }

  void _renameRecent(String id, Track next) {
    var changed = false;
    for (final (i, item) in _recent.indexed.toList()) {
      final context = item.context;
      if (item.track?.id == id) {
        _recent[i] = RecentItem.song(next)..at = item.at;
      } else if (context != null && context.trackIds.contains(id)) {
        _recent[i] = RecentItem.from(PlayContext(
          kind: context.kind,
          title: context.title,
          subtitle: context.subtitle,
          artUrl: context.artUrl,
          playlistId: context.playlistId,
          trackIds: [for (final x in context.trackIds) x == id ? next.id : x],
          pageUrl: context.pageUrl,
          playlistKey: context.playlistKey,
        ))..at = item.at;
      } else {
        continue;
      }
      changed = true;
    }
    if (changed) _saveHistory();
  }

  /// Takes a song that is no more out of Recently played.
  void forgetPlayed(String id) {
    final before = _recent.length;
    _recent.removeWhere((item) => item.track?.id == id);
    if (_recent.length != before) _saveHistory();
  }

  void clearRecent() {
    _recent.clear();
    _saveHistory();
  }

  /// The library.json format this version of Arion writes.
  static const _libraryVersion = 1;

  /// Copies library.json to library-<time>.damaged.json next to it.
  Future<void> _keepCopyOfOriginal() async {
    final to = p.join(_file.parent.path, 'library-${DateTime.now().millisecondsSinceEpoch}.damaged.json');
    try {
      await _file.copy(to);
      _copyOwed = false;
      if (damaged) damagedCopy = to;
      debugPrint('Kept a copy of library.json before saving over it');
    } catch (e) {
      _copyOwed = true;
      debugPrint('Could not keep a copy of library.json: ${e.runtimeType}');
    }
  }

  /// The original couldn't be copied yet: nothing is saved over it until then.
  bool _copyOwed = false;

  /// Something in library.json couldn't be read at the start, and where the
  /// original was kept.
  bool damaged = false;
  String? damagedCopy;

  /// Where a path's drive is mounted, when it is on one that can be unplugged.
  static final _mount = RegExp(r'^(?:[A-Za-z]:[\\/]|\\\\[^\\]+\\[^\\]+|/Volumes/[^/]+|/(?:run/)?media/[^/]+/[^/]+|/mnt/[^/]+|/storage/[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4})');
  static bool _onMissingDrive(String path, Map<String, bool> known) {
    final drive = _mount.stringMatch(path);
    return drive != null && (known[drive] ??= !Directory(drive).existsSync());
  }

  static Future<UserLibrary> load({Directory? directory, String? downloadFolder}) async {
    final dir = directory ?? await getApplicationSupportDirectory();
    final lib = UserLibrary._(File(p.join(dir.path, 'library.json')));
    // Each song, playlist and setting is read on its own: one damaged entry
    // is skipped instead of losing everything after it. If anything was
    // skipped, or the file is from a newer Arion, the file is copied aside
    // before the first save replaces it, so nothing is lost for good.
    var problems = 0, newer = false;
    void each(Object? items, void Function(Object? item) add) {
      final list = switch (items) {
        final Map m => m.values,
        final List l => l,
        null => const [],
        _ => null,
      };
      if (list == null) {
        problems++;
        return;
      }
      for (final item in list) {
        try {
          add(item);
        } catch (e) {
          problems++;
          debugPrint('Skipped a damaged library entry: $e');
        }
      }
    }

    void part(void Function() read) {
      try {
        read();
      } catch (e) {
        problems++;
        debugPrint('Skipped part of the library: $e');
      }
    }

    if (await lib._file.exists()) {
      Map<String, dynamic>? j;
      try {
        j = await readJsonMap(lib._file);
      } catch (e) {
        problems++;
        debugPrint('Could not read library: $e');
      }
      if (j != null) {
        final version = j['version'];
        newer = version is int && version > _libraryVersion;
        each(j['tracks'], (t) {
          final track = Track.fromJson((t as Map).cast());
          lib._tracks[track.id] = track;
        });
        part(() => lib._remixIds.addAll([
          for (final id in (j!['remixes'] as List?) ?? const [])
            if (id is String && lib._tracks[id]?.remix != null) id,
        ]));
        part(
          () => ((j!['liked'] as Map?) ?? {}).forEach((k, v) {
            try {
              lib._liked[k as String] = DateTime.fromMillisecondsSinceEpoch(
                v as int,
              );
            } catch (_) {
              problems++;
            }
          }),
        );
        each(
          j['playlists'],
          (pl) => lib.playlists.add(Playlist.fromJson((pl as Map).cast())),
        );
        each(
          j['folders'],
          (f) => lib.folders.add(PlaylistFolder.fromJson((f as Map).cast())),
        );
        for (final (key, list) in [('episodes', lib.savedEpisodes), ('newEpisodes', lib.newEpisodes)]) {
          part(() {
            if (j![key] case final Map<dynamic, dynamic> m) {
              final saved = Playlist.fromJson(m.cast());
              list.trackIds.addAll(saved.trackIds);
              list.added.addAll(saved.added);
            }
          });
        }
        each(
          j['albums'],
          (a) => lib.savedAlbums.add(Playlist.fromJson((a as Map).cast())),
        );
        part(() => lib._followed.addAll(_followedIn(j!['followedArtists'])));
        part(() => lib._blocked.addAll(_followedIn(j!['blockedArtists'])));
        // archive.org albums were once kept under the artist's name; keep
        // their heart filled.
        for (var i = 0; i < lib.savedAlbums.length; i++) {
          final a = lib.savedAlbums[i];
          final first = a.trackIds.isEmpty ? null : lib._tracks[a.trackIds.first];
          if (first == null || first.origin != TrackOrigin.archive || a.savedFrom == albumSaveKey(first)) continue;
          lib.savedAlbums[i] = Playlist(id: a.id, name: a.name, created: a.created, trackIds: a.trackIds, savedFrom: albumSaveKey(first));
        }
        each(
          j['mixes'],
          (m) => lib._mixes.add(Playlist.fromJson((m as Map).cast())),
        );
        each(
          j['recent'],
          (t) => lib._recent.add(RecentItem.fromJson((t as Map).cast())),
        );
        each(
          j['stations'],
          (t) => lib.stations.add(Track.fromJson((t as Map).cast())),
        );
        each(
          j['recentStations'],
          (t) => lib.recentStations.add(Track.fromJson((t as Map).cast())),
        );
        each(j['editedTags'], (t) => lib._editedTags.add(t as String));
        part(
          () => ((j!['appEdits'] as Map?) ?? {}).forEach((k, v) {
            if (k is! String || v is! Map) return;
            final genres = v['genres'];
            if (v['title'] is String && v['artist'] is String && v['album'] is String && genres is List) {
              lib._appEdits[k] = _readEdit(v)!;
            }
          }),
        );
        part(
          () => ((j!['fileEdits'] as Map?) ?? {}).forEach((k, v) {
            if (k is! String || v is! Map) return;
            if (v case {'title': final String title, 'artist': final String artist, 'album': final String album}) {
              lib._fileEdits[k] = {
                'title': title, 'artist': artist, 'album': album,
                if (v['genres'] case final List genres) 'genres': genres.whereType<String>().toList(),
              };
            }
          }),
        );
        part(
          () => ((j!['albumCovers'] as Map?) ?? {}).forEach((k, v) {
            if (k is String && v is String && p.basename(v) == v) lib._albumCovers[k] = v;
          }),
        );
        part(
          () => ((j!['ownCopies'] as Map?) ?? {}).forEach((k, v) {
            if (k is String && v is Map) lib._ownCopies[k] = Track.fromJson(v.cast());
          }),
        );
        part(
          () => ((j!['ownLinks'] as Map?) ?? {}).forEach((k, v) {
            if (k is String && v is String) lib._ownLinks[k] = v;
          }),
        );
        part(
          () => ((j!['standIns'] as Map?) ?? {}).forEach((k, v) {
            if (k is! String) return;
            if (v case [final String file, final Map links]) lib._standIn(k, file, links.cast());
          }),
        );
        part(() {
          for (final MapEntry(:key, :value) in ((j!['linkStamps'] as Map?) ?? const {}).entries) {
            if (key case final String id) {
              if (value case [final int size, final int at]) lib._linkStamps[id] = (size, at);
            }
          }
        });
        part(
          () => ((j!['uploadStamps'] as Map?) ?? {}).forEach((k, v) {
            if (k is String && v is int) lib._uploadStamps[k] = v;
          }),
        );
        part(
          () => ((j!['keptCopies'] as Map?) ?? {}).forEach((k, v) {
            if (k is! String) return;
            if (v is String) lib._keptCopies[k] = (v, null);
            if (v case [final String copy, ...final rest]) lib._keptCopies[k] = (copy, rest.whereType<String>().firstOrNull);
          }),
        );
        part(
          () => ((j!['uploads'] as Map?) ?? {}).forEach((k, v) {
            if (k is! String) return;
            if (v case [final String link, final int expires, final int size]) lib._uploads[k] = (link, expires, size);
          }),
        );
        part(
          () => ((j!['uploadHours'] as Map?) ?? {}).forEach((k, v) {
            if (k is String && v is int) lib._uploadHours[k] = v;
          }),
        );
        part(
          () => ((j!['uploadTimes'] as Map?) ?? {}).forEach((k, v) {
            if (k is String && v is int) lib._uploadTimes[k] = v;
          }),
        );
        for (final MapEntry(:key, value: (_, _, size)) in lib._uploads.entries) {
          if (!lib._uploadStamps.containsKey(key)) lib._stamp(key, size);
        }
        part(
          () => ((j!['songCovers'] as Map?) ?? {}).forEach((k, v) {
            if (k is String && v is String && p.basename(v) == v) {
              lib._covers[k] = v;
            } else {
              problems++;
            }
          }),
        );
        each(j['offline'], (t) => lib._offline.add(t as String));
        part(() {
          for (final MapEntry(:key, :value) in ((j!['savedEdits'] as Map?) ?? const {}).entries) {
            if (key is! String) continue;
            if (_readEdit(value) case final edit?) lib._savedEdits[key] = edit;
          }
        });
        final downloads = <String, String>{};
        part(
          () => ((j!['downloads'] as Map?) ?? {}).forEach((k, v) {
            if (k is String && v is String) {
              downloads[k] = v;
            } else {
              problems++;
            }
          }),
        );
        // Moved, but stopped before the new place was saved.
        part(() {
          for (final MapEntry(key: from, value: to) in ((j!['moves'] as Map?) ?? const {}).entries) {
            if (from is! String || to is! String || File(from).existsSync() || !File(to).existsSync()) continue;
            for (final id in downloads.keys.toList()) {
              if (downloads[id] == from) downloads[id] = to;
            }
          }
        });
        try {
          final existing = await _existingDisplayFiles(
            downloads.values.toSet().toList(),
          );
          final now = DateTime.now();
          // A drive that isn't connected: its downloads are still there when
          // it is back.
          final away = downloadFolder != null && !Directory(downloadFolder).existsSync();
          // Likewise one that isn't the download folder any more.
          final drives = <String, bool>{};
          for (final entry in downloads.entries) {
            final there = existing.contains(entry.value);
            if (!there && !(away && p.isWithin(downloadFolder, entry.value)) && !_onMissingDrive(entry.value, drives)) continue;
            lib._downloads[entry.key] = entry.value;
            lib._displayFiles[entry.value] = (there, now);
          }
          final managed = lib._downloads.values.toSet();
          each(j['unreadableDownloads'], (path) {
            if (path is String && managed.contains(path)) {
              lib._unreadableDownloads.add(path);
            }
          });
        } catch (e) {
          problems++;
          debugPrint('Could not check downloads: $e');
        }
      }
      lib.damaged = problems > 0;
      if (problems > 0 || newer) await lib._keepCopyOfOriginal();
      // Once what could be read is saved, the next start finds nothing wrong.
      if (lib.damaged && !newer) lib._scheduleSave();
    }
    try {
      if (!await lib._historyFile.exists()) {
        // Older versions kept the history in library.json, which no longer
        // carries it: move it to its own file now.
        if (lib._recent.isNotEmpty || lib.recentStations.isNotEmpty) lib._saveHistory();
      } else {
        final history = await readJsonMap(lib._historyFile);
        final recent = [
          for (final item in history['recent'] as List)
            RecentItem.fromJson((item as Map).cast()),
        ];
        final stations = [
          for (final item in history['recentStations'] as List)
            Track.fromJson((item as Map).cast()),
        ];
        final tracks = (history['tracks'] as Map).cast<String, dynamic>();
        final recentTracks = tracks.map(
          (id, raw) => MapEntry(id, Track.fromJson((raw as Map).cast())),
        );
        lib._recent
          ..clear()
          ..addAll(recent);
        lib.recentStations
          ..clear()
          ..addAll(stations);
        lib._historyTracks.addAll(recentTracks);
      }
    } catch (e) {
      debugPrint('Could not read recent history: ${e.runtimeType}');
      await setAsideDamaged(lib._historyFile);
    }
    return lib;
  }

  Future<void>? _pendingSave;
  Future<void>? _lastSave;
  final _writer = SnapshotWriter();

  int _downloadsRevision = 0;
  int get downloadsRevision => _downloadsRevision;
  Timer? _downloadNotification;

  bool wantsDownload(Track track) => _wanted(track.id);

  /// Waits for every pending save (library and history) to reach disk.
  Future<void> flush() async {
    await _pendingSave;
    await _pendingHistorySave;
    await _lastSave;
    await _writer.idle;
  }

  /// Like [flush], and whether everything reached the disk.
  Future<bool> flushed() async {
    await flush();
    return _writer.healthy;
  }

  int _tracksRevision = 0;
  int get tracksRevision => _tracksRevision;
  int _availabilityRevision = 0;
  int get availabilityRevision => _availabilityRevision;
  Map<String, Track>? _trackSnapshot;

  void _changed({bool tracksChanged = true}) {
    _forgetDemand();
    _likedIndex = null;
    if (tracksChanged) {
      _tracksRevision++;
      _trackSnapshot = null;
    }
    notifyListeners();
    _scheduleSave();
  }

  void _scheduleSave() {
    _pendingSave ??= Future.delayed(
      const Duration(milliseconds: 300),
      () async {
        if (_copyOwed) await _keepCopyOfOriginal();
        if (_copyOwed) {
          _pendingSave = null;
          return;
        }
        final j = {
          'version': _libraryVersion,
          'tracks': _trackSnapshot ??= Map.of(_tracks),
          'liked': {
            for (final e in _liked.entries)
              e.key: e.value.millisecondsSinceEpoch,
          },
          'playlists': [for (final pl in playlists) _playlistSnapshot(pl)],
          'albums': [for (final a in savedAlbums) _playlistSnapshot(a)],
          if (_followed.isNotEmpty) 'followedArtists': {..._followed},
          if (_blocked.isNotEmpty) 'blockedArtists': {..._blocked},
          if (_remixIds.isNotEmpty) 'remixes': _remixIds.toList(),
          if (_mixes.isNotEmpty) 'mixes': [for (final m in _mixes) _playlistSnapshot(m)],
          if (savedEpisodes.trackIds.isNotEmpty) 'episodes': _playlistSnapshot(savedEpisodes),
          if (newEpisodes.trackIds.isNotEmpty) 'newEpisodes': _playlistSnapshot(newEpisodes),
          if (folders.isNotEmpty) 'folders': [for (final f in folders) f.toJson()],
          'downloads': Map.of(_downloads),
          if (_moves.isNotEmpty) 'moves': {..._moves},
          if (_unreadableDownloads.isNotEmpty)
            'unreadableDownloads': _unreadableDownloads.toList(),
          if (_editedTags.isNotEmpty) 'editedTags': _editedTags.toList(),
          if (_appEdits.isNotEmpty) 'appEdits': {..._appEdits},
          if (_fileEdits.isNotEmpty) 'fileEdits': {..._fileEdits},
          if (_savedEdits.isNotEmpty) 'savedEdits': {..._savedEdits},
          if (_covers.isNotEmpty) 'songCovers': {..._covers},
          if (_ownLinks.isNotEmpty) 'ownLinks': {..._ownLinks},
          if (_standIns.isNotEmpty) 'standIns': {for (final MapEntry(:key, value: (file, links)) in _standIns.entries) key: [file, links]},
          if (_linkStamps.isNotEmpty) 'linkStamps': {for (final MapEntry(:key, :value) in _linkStamps.entries) key: [value.$1, value.$2]},
          if (_keptCopies.isNotEmpty) 'keptCopies': {for (final MapEntry(:key, value: (copy, digest)) in _keptCopies.entries) key: [copy, ?digest]},
          if (_uploadStamps.isNotEmpty) 'uploadStamps': {..._uploadStamps},
          if (_uploads.isNotEmpty) 'uploads': {for (final MapEntry(:key, value: (link, expires, size)) in _uploads.entries) key: [link, expires, size]},
          if (_uploadHours.isNotEmpty) 'uploadHours': {for (final (link, _, _) in _uploads.values) link: ?_uploadHours[link]},
          if (_uploadTimes.isNotEmpty) 'uploadTimes': {for (final (link, _, _) in _uploads.values) link: ?_uploadTimes[link]},
          if (_ownCopies.isNotEmpty) 'ownCopies': {for (final e in _ownCopies.entries) e.key: e.value.toJson()},
          if (_albumCovers.isNotEmpty) 'albumCovers': {..._albumCovers},
          'offline': _offline.toList(),
          // Recently played lives in library-history.json only (it changes
          // with every song; the library doesn't need rewriting for that).
          'stations': [for (final t in stations) t.toJson()],
        };
        final write = _lastSave = _writer.saveLatestJson(
          _file,
          j,
          background: _tracks.length > 200,
        );
        _pendingSave = null;
        await write;
      },
    );
  }

  static Map<String, dynamic> _playlistSnapshot(Playlist playlist) => {
    ...playlist.toJson(),
    'tracks': List.of(playlist.trackIds),
  };

  /// [track] as it is shown. What is stored never has the changes kept in Arion
  /// in it, or "Undo changes" couldn't take them back.
  Track _withEditedTags(Track track) => _withAppEdit(_withFileTags(track));

  /// One of your files as you see it: with the changes and the cover that are
  /// kept in Arion because they can't be written into the file.
  Track withOwnEdits(Track file) => _withCover(_withAppEdit(file));

  Track _withFileTags(Track track) {
    final stored = _editedTags.contains(track.id) ? _tracks[track.id] : null;
    return stored == null
        ? track
        : track.copyWith(
            title: stored.rawTitle,
            artist: stored.rawArtist,
            album: stored.album,
          );
  }

  Track _withAppEdit(Track track) {
    final app = _appEdit(track.id);
    if (app != null && app['was'] == null && !_tracks.containsKey(track.id) &&
        (track.rawTitle != app['title'] || track.rawArtist != app['artist'] ||
         track.album != app['album'] || !listEquals(track.genres, (app['genres'] as List)))) {
      app['was'] = _tagsOf(track);
      _scheduleSave();
    }
    return app == null ? track : _withTags(track, app);
  }

  static Track _withTags(Track track, Map tags) => track.copyWith(
    title: tags['title'] as String,
    artist: tags['artist'] as String,
    album: tags['album'] as String,
    genres: (tags['genres'] as List).cast<String>().toList(),
  );

  void _remember(Track t) {
    if (t.openedFile != null) t = stored(t.id) ?? t;
    // A playable snapshot may point at a download. Retain the source URI so
    // removing that download still leaves the track available to stream.
    final previous = _tracks[t.id];
    if (!t.isLocal &&
        t.path != null &&
        previous != null &&
        previous.path == null) {
      return;
    }
    if (previous != null && !t.isLocal) t = _keepingWhatWasKnown(t, previous);
    if (_appEdit(t.id) case final edit?) {
      // [t] may be the edited copy that is shown. What it was before is what
      // is saved, for "Undo changes".
      if (previous != null ? _tagsOf(previous) : edit['was'] case final Map was) t = _withTags(t, was);
    }
    _tracks[t.id] = _withFileTags(t);
  }

  /// [t], filled in from [old] where its source says less: the same song found
  /// by a search often lacks the album, year or explicit mark saved earlier.
  static Track _keepingWhatWasKnown(Track t, Track old) {
    // Without its album's id, the name is often just the song's own.
    final albumKnown = old.albumId != null &&
        (t.albumId == null || (t.origin == TrackOrigin.saavn && RegExp(r'^\d+$').hasMatch(t.albumId!) && !RegExp(r'^\d+$').hasMatch(old.albumId!)));
    return t.copyWith(
      artist: t.rawArtist == 'Unknown artist' ? old.rawArtist : null,
      album: albumKnown || t.album == 'Unknown album' ? old.album : null,
      albumId: albumKnown ? old.albumId : t.albumId ?? old.albumId,
      albumUrl: t.albumUrl ?? old.albumUrl,
      artUrl: t.artUrl ?? old.artUrl,
      duration: t.duration ?? old.duration,
      pageUrl: t.pageUrl ?? old.pageUrl,
      year: t.year ?? old.year,
      genres: t.genres.isEmpty ? old.genres : null,
      trackNumber: t.trackNumber ?? old.trackNumber,
      discNumber: t.discNumber ?? old.discNumber,
      gameRipPlatform: t.gameRipPlatform ?? old.gameRipPlatform,
      consoles: t.consoles ?? old.consoles,
      explicit: t.explicit || old.explicit,
    );
  }

  /// A playlist's songs and the dates they were added, without local files:
  /// their paths must not leave this device, not even as a date's key.
  Map<String, dynamic> _portable(Playlist list) {
    final ids = <String>{};
    final dates = <String, int>{};
    for (final id in list.trackIds) {
      final out = _portableId(id);
      if (out == null || !ids.add(out)) continue;
      if (list.added[id] case final at?) dates[out] = at;
    }
    return {
      ...list.toJson(),
      'tracks': ids.toList(),
      'added': ?(dates.isEmpty ? null : dates),
    }..removeWhere((key, _) => key == 'added' && dates.isEmpty);
  }

  // ---- backup ----
  /// The id [id] goes by elsewhere, or null when it can't leave this device.
  String? _portableId(String id) => _ownCopy(id)?.id ?? (_tracks[id]?.isLocal == false ? id : null);

  /// Liked songs and playlists for moving to another device. Local files
  /// are left out (they only exist here); playlist photos are included.
  Future<Map<String, dynamic>> exportData() async {
    // Everything is taken at once: the library may change while the pictures
    // are read, and a list must not name a song the backup doesn't carry.
    final ids = {..._liked.keys, ..._remixIds, for (final pl in _collections) ...pl.trackIds};
    final remixIds = _remixIds.toList();
    final lists = [for (final pl in playlists) (_portable(pl), pl.cover)];
    final songNames = Map.of(_covers), albumNames = Map.of(_albumCovers);
    final portable = {
      for (final id in {...songNames.keys, ...albumNames.keys, ..._appEdits.keys}) id: _portableId(id),
    };
    final edits = <String, Object>{}, localEdits = <String, Object>{..._savedEdits};
    for (final MapEntry(key: id, value: edit) in _appEdits.entries) {
      if (portable[id] case final out?) edits[out] = Map.of(edit);
      // Your files go by a fingerprint of their place, never the place itself.
      if (id.startsWith('local:')) localEdits[_fingerprint(id)] = Map.of(edit);
    }
    final out = <String, dynamic>{
      if (remixIds.isNotEmpty) 'remixes': remixIds,
      'tracks': {
        for (final id in ids)
          ?_portableId(id): ?(_ownCopy(id) ?? _tracks[id])?.toPortableJson(),
      },
      'liked': {
        for (final e in _liked.entries)
          ?_portableId(e.key): e.value.millisecondsSinceEpoch,
      },
      'albums': [
        for (final a in savedAlbums) _portable(a),
      ],
      if (_followed.isNotEmpty) 'followedArtists': {..._followed},
      if (_blocked.isNotEmpty) 'blockedArtists': {..._blocked},
      'stations': [for (final t in stations) t.toJson()],
      if (folders.isNotEmpty) 'folders': [for (final f in folders) f.toJson()],
      if (savedEpisodes.trackIds.isNotEmpty) 'episodes': _playlistSnapshot(savedEpisodes),
      if (edits.isNotEmpty) 'appEdits': edits,
      if (localEdits.isNotEmpty) 'localEdits': localEdits,
      'offline': [
        for (final list in [...playlists, ...savedAlbums])
          if (_offline.contains(list.id)) list.id,
      ],
    };

    Future<Uint8List?> read(String path) async {
      try {
        return await File(path).readAsBytes();
      } on FileSystemException {
        return null; // Removed meanwhile; the backup goes without it.
      }
    }

    out['playlists'] = [
      for (final (list, cover) in lists)
        {
          ...list,
          'cover': null,
          if (cover == null ? null : await read(cover) case final bytes?) ...{
            'coverData': base64Encode(bytes),
            'coverExt': p.extension(cover!).replaceFirst('.', ''),
          },
        },
    ];
    // Pictures you chose, also for songs you haven't saved. A file of yours
    // only goes as the online song it left here as.
    final pictures = <String, String>{};
    Future<Map<String, String>> chosen(Map<String, String> from) async {
      final chosen = <String, String>{};
      for (final MapEntry(:key, value: name) in from.entries) {
        final id = key.startsWith('artist:') || key.startsWith('genre:')
            ? key
            : (portable[key] ?? (key.startsWith('local:') ? null : key));
        if (id == null) continue;
        if (!pictures.containsKey(name)) {
          final bytes = await read(p.join(_coverFolder.path, name));
          if (bytes == null) continue;
          pictures[name] = base64Encode(bytes);
        }
        chosen[id] = name;
      }
      return chosen;
    }

    final songCovers = await chosen(songNames);
    final albumCovers = await chosen(albumNames);
    return {
      if (pictures.isNotEmpty) 'pictures': pictures,
      if (songCovers.isNotEmpty) 'songCovers': songCovers,
      if (albumCovers.isNotEmpty) 'albumCovers': albumCovers,
      ...out,
    };
  }

  /// Adds a backup to this library (nothing here is removed). Playlists
  /// already here (same id) get the missing songs added.
  /// Returns (new liked songs, new playlists).
  Future<(int, int)> importData(Map<String, dynamic> j) async {
    // A backup file can come from anywhere: songs that fail the checks in
    // external_track.dart, or whose key doesn't match their id, are skipped.
    final importedTracks = {
      for (final MapEntry(:key, :value)
          in ((j['tracks'] as Map?) ?? const {}).entries)
        if (trackFromExternalJson(value) case final t? when t.id == key)
          t.id: t,
    };
    // A song that left here in place of your file is that file again.
    final files = {for (final e in _ownCopies.entries) if (_tracks[e.key] != null) e.value.id: e.key};
    String here(String id) => files[id] ?? id;
    Playlist mine(Playlist pl) {
      final added = {for (final e in pl.added.entries) here(e.key): e.value};
      final ids = [for (final id in pl.trackIds) here(id)];
      pl.trackIds
        ..clear()
        ..addAll(ids);
      pl.added
        ..clear()
        ..addAll(added);
      return pl;
    }

    final importedLikes = ((j['liked'] as Map?) ?? const {}).map(
      (id, value) => MapEntry(
        here(id as String),
        DateTime.fromMillisecondsSinceEpoch(value as int),
      ),
    );
    final importedPlaylists = [
      for (final raw in (j['playlists'] as List?) ?? const [])
        (
          mine(Playlist.fromJson({
            ...(raw as Map).cast<String, dynamic>(),
            'cover': null,
          })),
          raw['coverData'],
          '${raw['coverExt'] ?? 'jpg'}',
        ),
    ];
    final importedStations = [
      for (final raw in (j['stations'] as List?) ?? const [])
        if (trackFromExternalJson(raw) case final t? when t.isRadio) t,
    ];
    final importedAlbums = [
      for (final raw in (j['albums'] as List?) ?? const [])
        mine(Playlist.fromJson((raw as Map).cast())),
    ];

    final importedFolders = [
      for (final raw in (j['folders'] as List?) ?? const [])
        PlaylistFolder.fromJson((raw as Map).cast()),
    ];

    final importedFollowed = _followedIn(j['followedArtists']);
    final episodes = j['episodes'] is Map ? Playlist.fromJson((j['episodes'] as Map).cast()) : null;
    final offline = {for (final id in j['offline'] is List ? j['offline'] as List : const []) if (id is String) id};
    importedTracks.forEach((id, track) => _tracks.putIfAbsent(id, () => track));
    for (final id in j['remixes'] is List ? j['remixes'] as List : const []) {
      if (id is String && _tracks[id]?.remix != null) _remixIds.add(id);
    }
    if (episodes case final incoming?) {
      for (final id in incoming.trackIds) {
        if (_tracks[id]?.isPodcast != true || savedEpisodes.trackIds.contains(id)) continue;
        savedEpisodes.trackIds.add(id);
        if (incoming.added[id] case final ms?) savedEpisodes.added[id] = ms;
      }
    }
    for (final f in importedFolders) {
      if (!folders.any((x) => x.id == f.id)) folders.add(f);
    }
    final newlyLiked = <Track>[];
    importedLikes.forEach((k, v) {
      if (_liked.containsKey(k) || _tracks[k] == null) return;
      _liked[k] = v;
      newlyLiked.add(_tracks[k]!);
    });
    var added = 0;
    final wantOffline = <Track>[];
    for (final (incoming, cover, ext) in importedPlaylists) {
      final ids = incoming.trackIds.where(_tracks.containsKey).toList();
      final existing = playlists.where((x) => x.id == incoming.id).firstOrNull;
      if (existing != null) {
        for (final id in ids) {
          if (!existing.trackIds.contains(id)) {
            existing.trackIds.add(id);
            if (incoming.added[id] case final ms?) existing.added[id] = ms;
            if (isOffline(existing)) wantOffline.add(_tracks[id]!);
          }
        }
        continue;
      }
      final pl = Playlist(
        id: incoming.id,
        name: incoming.name,
        created: incoming.created,
        trackIds: ids,
        description: incoming.description,
        savedFrom: incoming.savedFrom,
        pinned: incoming.pinned,
        folder: incoming.folder,
        added: incoming.added,
      );
      playlists.add(pl);
      added++;
      if (offline.contains(pl.id)) setOffline(pl, true);
      if (cover case final String data) {
        try {
          await setPlaylistCover(pl, base64Decode(data), ext: ext);
        } catch (e) {
          debugPrint('Could not import a playlist photo: $e');
        }
      }
    }
    for (final t in importedStations) {
      if (!isStationSaved(t)) stations.add(t);
    }
    for (final e in _followedIn(j['blockedArtists']).entries) {
      _blocked.putIfAbsent(e.key, () => e.value);
    }
    for (final e in importedFollowed.entries) {
      _followed.putIfAbsent(e.key, () => e.value);
    }
    for (final a in importedAlbums) {
      if (a.savedFrom == null || savedAlbum(a.savedFrom!) != null) continue;
      final album = Playlist(
        id: a.id,
        name: a.name,
        created: a.created,
        savedFrom: a.savedFrom,
        trackIds: a.trackIds.where(_tracks.containsKey).toList(),
      );
      savedAlbums.add(album);
      if (offline.contains(album.id)) setOffline(album, true);
    }
    if (j['appEdits'] case final Map m) {
      for (final MapEntry(:key, :value) in m.entries) {
        final id = key is String ? here(key) : null;
        if (id == null || !_tracks.containsKey(id)) continue;
        if (_readEdit(value) case final edit?) _appEdits.putIfAbsent(id, () => edit);
      }
    }
    if (j['localEdits'] case final Map m) {
      // Edits this device has already are not kept a second time.
      final here = {for (final id in _appEdits.keys) if (id.startsWith('local:')) _fingerprint(id)};
      for (final MapEntry(:key, :value) in m.entries) {
        if (key is! String || here.contains(key)) continue;
        if (_readEdit(value) case final edit?) _savedEdits.putIfAbsent(key, () => edit);
      }
    }
    try {
      await _importPictures(j, here);
    } catch (error) {
      debugPrint('Could not import pictures: ${error.runtimeType}');
    }
    _changed();
    if (newlyLiked.isNotEmpty) onLiked?.call(newlyLiked);
    if (wantOffline.isNotEmpty) onWantOffline?.call(wantOffline);
    return (newlyLiked.length, added);
  }

  /// The chosen pictures of a backup, where none is chosen here yet.
  Future<void> _importPictures(Map<String, dynamic> j, String Function(String) here) async {
    final pictures = j['pictures'];
    if (pictures is! Map) return;
    Uint8List? picture(Object? name) {
      try {
        return switch (pictures[name]) { final String data => base64Decode(data), _ => null };
      } on FormatException {
        return null;
      }
    }

    Iterable<(String, Object?)> entries(Object? map) sync* {
      if (map is! Map) return;
      for (final MapEntry(:key, :value) in map.entries) {
        if (key is! String) continue;
        final named = key.startsWith('artist:') || key.startsWith('genre:');
        final id = named ? key : here(key);
        // The song may only turn up later, with its picture waiting.
        if (named || _tracks.containsKey(id) || !id.startsWith('local:')) yield (id, value);
      }
    }

    for (final (id, name) in entries(j['songCovers'])) {
      if (_covers.containsKey(id)) continue;
      if (picture(name) case final bytes?) await setCover(id, bytes);
    }
    final albums = <Object?, List<String>>{};
    for (final (id, name) in entries(j['albumCovers'])) {
      if (!_albumCovers.containsKey(id)) (albums[name] ??= []).add(id);
    }
    for (final MapEntry(key: name, value: ids) in albums.entries) {
      if (picture(name) case final bytes?) await setAlbumCover(ids, bytes);
    }
  }

  /// Adds a playlist someone shared (see sharing.dart).
  Playlist addSharedPlaylist(
    String name,
    List<Track> tracks, {
    String? description,
  }) {
    final pl = createPlaylist(name, tracks: tracks);
    if (description != null && description.trim().isNotEmpty) {
      pl.description = description.trim();
    }
    _changed();
    return pl;
  }

  // ---- liked songs ----
  /// A liked song, found by its title and album: the same song on its album
  /// page has another id than the one that was liked.
  Map<String, List<(String, Duration?)>>? _likedIndex;

  static String _songKey(Track t) => '${bareTitle(t.rawTitle).trim().toLowerCase()}|${t.albumKey}';

  Map<String, List<(String, Duration?)>> get _likedByName {
    final index = _likedIndex;
    if (index != null) return index;
    final built = <String, List<(String, Duration?)>>{};
    for (final id in _liked.keys) {
      final t = _tracks[id];
      if (t == null || t.isLocal || t.isPodcast || t.remix != null || t.album == 'Unknown album') continue;
      (built[_songKey(t)] ??= []).add((id, t.duration));
    }
    return _likedIndex = built;
  }

  /// Ids of the liked songs that are [t] (itself, or another copy of it).
  List<String> _likedCopies(Track t) {
    final ids = [if (_liked.containsKey(t.id)) t.id];
    if (t.isLocal || t.isPodcast || t.remix != null || t.album == 'Unknown album') return ids;
    for (final (id, _) in _likedByName[_songKey(t)] ?? const <(String, Duration?)>[]) {
      if (id != t.id && sameSong(t, _tracks[id]!)) ids.add(id);
    }
    return ids;
  }

  /// Gets a copy of one of a Jam host's own files, as its address is soon gone.
  /// Everything that saves such a song waits for that copy and saves it instead.
  Future<Track?> Function(Track song)? keepCopy;

  /// The copy couldn't be had, so nothing was saved.
  void Function(Track song)? onCopyFailed;

  /// The copies made since Arion started, by the id the song has in the Jam.
  final _hostCopies = <String, Track>{};
  final _hostCopyStamps = <String, (int, int)>{};

  static (int, int)? _hostStamp(Track copy) {
    final path = copy.path;
    if (path == null) return null;
    final stat = FileStat.statSync(path);
    return stat.type == FileSystemEntityType.file ? (stat.size, stat.modified.millisecondsSinceEpoch) : null;
  }

  void noteHostCopy(String id, Track copy) {
    final stamp = _hostStamp(copy);
    if (stamp == null) return;
    _hostCopies[id] = copy;
    _hostCopyStamps[id] = stamp;
  }

  /// The copy of the Jam's song [id], while its file is there.
  Track? hostCopy(String id) {
    final copy = _hostCopies[id];
    return copy != null && _hostCopyStamps[id] != null && _hostStamp(copy) == _hostCopyStamps[id] ? copy : null;
  }

  /// Whether the copy of the Jam's song [id] is in Liked Songs.
  bool likesHostCopy(String id) => _liked.containsKey(hostCopy(id)?.id);

  /// A copy was put in this playlist.
  void Function(Playlist playlist)? onCopyAdded;

  /// Playlists waiting for copies, with their songs in the order you added
  /// them: a copy has its Jam id there until it arrives.
  final _placing = Map<Playlist, List<String>>.identity();

  /// Pending copies occupy invisible slots amongst the visible songs. A
  /// reorder changes which visible songs occupy those slots, not the slots
  /// of the copies that are still on their way. Reconcile other edits too
  /// (such as a removal, undo, or a track replaced by a kept local file).
  void _alignPlacing(Playlist pl) {
    final order = _placing[pl];
    if (order == null) return;
    bool pending(String id) => id.startsWith(Track.jamHostPrefix);
    final visible = pl.trackIds.toSet();
    final known = <String>{};
    order.removeWhere((id) => !pending(id) && (!visible.contains(id) || !known.add(id)));
    final reordered = pl.trackIds.where(known.contains).iterator;
    for (var i = 0; i < order.length; i++) {
      if (pending(order[i])) continue;
      reordered.moveNext();
      order[i] = reordered.current;
    }
    // A newly restored/replaced visible entry may not have a reservation.
    // Insert it next to its preceding visible entry, without displacing an
    // already reserved trailing copy to before it.
    for (final (i, id) in pl.trackIds.indexed) {
      if (known.contains(id)) continue;
      final before = i == 0 ? -1 : order.indexOf(pl.trackIds[i - 1]);
      order.insert(before + 1, id);
      known.add(id);
    }
  }

  Future<bool> _placeCopy(Playlist pl, Track song, {required bool notify}) async {
    Track? copy;
    try {
      copy = hostCopy(song.id) ?? await keepCopy?.call(song);
    } catch (_) {
      // One failed transfer must not prevent the remaining songs from saving.
    }
    if (_disposed) return false;
    _alignPlacing(pl);
    final order = _placing[pl];
    if (order == null || !playlists.contains(pl)) return false;
    final at = order.indexOf(song.id);
    if (at < 0) return false;
    if (copy == null || copy.fromJamHost) {
      order.removeAt(at);
      if (!order.any((id) => id.startsWith(Track.jamHostPrefix))) _placing.remove(pl);
      onCopyFailed?.call(song);
      return false;
    }
    if (pl.trackIds.contains(copy.id)) {
      order.removeAt(at);
      if (!order.any((id) => id.startsWith(Track.jamHostPrefix))) _placing.remove(pl);
      return false;
    }
    order[at] = copy.id;
    if (!order.any((id) => id.startsWith(Track.jamHostPrefix))) _placing.remove(pl);
    _remember(copy);
    // Keep the reservation between its neighbours, whichever arrived first.
    final before = order.take(at).toList().reversed.map(pl.trackIds.indexOf).where((i) => i >= 0).firstOrNull;
    final after = order.skip(at + 1).map(pl.trackIds.indexOf).where((i) => i >= 0).firstOrNull;
    pl.trackIds.insert(before != null ? before + 1 : after ?? pl.trackIds.length, copy.id);
    pl.added[copy.id] = DateTime.now().millisecondsSinceEpoch;
    _changed();
    if (notify) onCopyAdded?.call(pl);
    return true;
  }

  Future<void> _whenCopied(Track song, void Function(Track copy) save) async {
    Track? copy;
    try {
      copy = hostCopy(song.id) ?? await keepCopy?.call(song);
    } catch (_) {
      // A failed copy is reported the same way as an unavailable one.
    }
    if (_disposed) return;
    copy == null ? onCopyFailed?.call(song) : save(copy);
  }

  bool isLiked(Track t) {
    if (t.fromJamHost) {
      final copy = hostCopy(t.id);
      return copy != null && _liked.containsKey(copy.id);
    }
    return _liked.containsKey(t.id) || _likedCopies(t).isNotEmpty;
  }
  DateTime? likedAt(Track t) => _liked[t.id];

  void like(Track t) {
    t = hostCopy(t.id) ?? t;
    if (t.fromJamHost) {
      unawaited(_whenCopied(t, like));
      return;
    }
    _remember(t);
    _liked[t.id] = DateTime.now();
    _changed();
    onLiked?.call([t]);
  }

  /// Unliking removes the song from your library and deletes the copy Arion
  /// downloaded for it (your own music files are never touched).
  void unlike(Track t) {
    t = _hostCopies[t.id] ?? t;
    final copies = _likedCopies(t);
    for (final id in copies.isEmpty ? [t.id] : copies) {
      final song = _tracks[id] ?? t;
      _liked.remove(id);
      _forgetDemand();
      if (!_wanted(id)) _deleteDownload(id);
      onUnliked?.call(song);
      _releaseSource(song);
    }
    _changed();
  }

  /// A download is kept while the song is liked or in an offline playlist, or
  /// a remix that is, was made from it.
  bool _wanted(String id) =>
      _liked.containsKey(id) || _offlineTrackIds.contains(id) || _likedSources.contains(id) || _offlineSources.contains(id);

  /// Every song in an offline playlist or album. Built once and reused
  /// until the library changes, so checking a song costs one lookup
  /// instead of a scan of every playlist.
  Set<String>? _offlineTrackIdsCache;
  Set<String> get _offlineTrackIds => _offlineTrackIdsCache ??= {
    for (final pl in _collections)
      if (_offline.contains(pl.id)) ...pl.trackIds,
  };

  void _prune() {
    _forgetDemand();
    for (final id in _downloads.keys.toList()) {
      if (!_wanted(id)) {
        _deleteDownload(id);
        if (_tracks[id] case final t?) onUnliked?.call(t);
      }
    }
    // Songs without a file yet: their failed or queued downloads.
    onPruned?.call();
  }

  // ---- downloaded Liked Songs ----
  bool _inOfflineCollection(String id) => _offlineTrackIds.contains(id) || _offlineSources.contains(id);

  /// Liked songs downloaded only because they're liked (not also kept by an
  /// offline playlist or album).
  List<String> get likedOnlyDownloads {
    // A file an offline playlist or album shares stays too.
    final kept = {for (final id in {..._offlineTrackIds, ..._offlineSources}) ?_downloads[id]};
    return [
      for (final id in {..._liked.keys, ..._likedSources})
        if (_pathForDisplay(_downloads[id]) != null && !_inOfflineCollection(id) && !kept.contains(_downloads[id])) id,
    ];
  }

  /// Deletes [likedOnlyDownloads]; the songs stay liked and stream again.
  int deleteLikedDownloads() {
    final ids = likedOnlyDownloads;
    for (final id in ids) {
      _deleteDownload(id);
      if (_tracks[id] case final t?) onUnliked?.call(t);
    }
    _changed();
    return ids.length;
  }

  /// Liked songs that can be downloaded but aren't yet.
  List<Track> get likedNotDownloaded => [
    for (final id in _liked.keys)
      if (_tracks[id] case final saved?)
        if (toDownload(saved) case final t when t.isDownloadable && downloadedPath(t) == null) t,
  ];

  /// Build a startup queue from the library's saved download preferences.
  /// The loader has already verified the recorded files on disk.
  List<Track> missingOfflineDownloads({required bool includeLiked}) {
    final ids = {
      if (includeLiked) ..._liked.keys,
      for (final playlist in _collections)
        if (_offline.contains(playlist.id)) ...playlist.trackIds,
    };
    return [
      for (final id in ids)
        if (_tracks[id] case final saved?)
          if (toDownload(saved) case final track
              when (!_downloads.containsKey(track.id) || _unreadableDownloads.contains(_downloads[track.id])) &&
                  (saved.remix == null ? track.isDownloadable : track.uri != null && !track.isLocal && track.path == null))
            track,
    ];
  }

  bool requestsOfflineDownload(Track track, {required bool includeLiked}) =>
      (includeLiked && (isLiked(track) || _likedSources.contains(track.id))) || _inOfflineCollection(track.id);

  // ---- offline playlists ----
  bool isOffline(Playlist pl) => _offline.contains(pl.id);

  void setOffline(Playlist pl, bool offline) {
    _forgetDemand();
    if (offline) {
      _offline.add(pl.id);
      _changed();
      onWantOffline?.call([
        for (final id in pl.trackIds)
          if (_tracks[id] case final t?) toDownload(t),
      ]);
    } else {
      _offline.remove(pl.id);
      _prune();
      _changed();
    }
  }

  /// How many of the playlist's downloadable songs are on disk.
  (int done, int total) offlineProgress(
    Playlist pl, {
    bool forDisplay = false,
  }) {
    final ts = [
      for (final id in pl.trackIds)
        if (_tracks[id] case final t?) toDownload(t),
    ].where((t) => t.isDownloadable || (t.path != null && !t.isLocal)).toList();
    final downloaded = forDisplay ? downloadedPathForDisplay : downloadedPath;
    return (ts.where((t) => downloaded(t) != null).length, ts.length);
  }

  /// The download folder, so album folders emptied here can go too.
  String Function()? downloadRoot;

  /// Downloads deleted since the app started: a scan of your folders made
  /// before that still lists them.
  final Set<String> deletedDownloads = {};

  void _deleteDownload(String id) {
    final path = _downloads.remove(id);
    // The file stays while another copy of the song uses it.
    if (path == null || _downloads.containsValue(path)) return;
    _unreadableDownloads.remove(path);
    deletedDownloads.add(path);
    final root = downloadRoot?.call();
    final folder = p.dirname(path);
    _deleteQuietly(path, thenEmpty: root != null && p.isWithin(root, folder) ? folder : null);
  }

  void toggleLike(Track t) => isLiked(t) ? unlike(t) : like(t);

  /// Likes songs. [at] gives the date a song was saved elsewhere, so an
  /// imported library keeps its order. Returns how many were new.
  int likeAll(Iterable<Track> tracks, {Map<String, DateTime>? at}) {
    final added = <Track>[];
    final now = DateTime.now();
    var i = 0;
    for (final given in tracks) {
      final t = hostCopy(given.id) ?? given;
      // Without a date: keep the given order, first = most recent.
      final date = at?[given.id] ?? now.subtract(Duration(microseconds: i++));
      if (t.fromJamHost) {
        unawaited(_whenCopied(t, (copy) {
          likeAll([copy], at: {copy.id: date});
        }));
        continue;
      }
      _remember(t);
      if (!_liked.containsKey(t.id)) {
        _liked[t.id] = date;
        added.add(t);
      }
    }
    _changed();
    if (added.isNotEmpty) onLiked?.call(added);
    return added.length;
  }

  /// [likeAll] for songs found for an imported list: one you already like as
  /// another copy (another album page, another source) isn't liked twice.
  int likeImported(Iterable<Track> tracks, {Map<String, DateTime>? at}) {
    final liked = librarySongLookup([
      for (final id in _liked.keys)
        if (_tracks[id] case final t?) _withEditedTags(t),
    ], hasFile: (_) => false, isLiked: (_) => true);
    return likeAll([
      for (final t in tracks)
        if (!isLiked(t) && liked.ofTrack(t) == null) t,
    ], at: at);
  }

  void unlikeAll(Iterable<Track> tracks) {
    // As with unlike: the other copies of each song go too. All are found
    // first, while the likes they are found by are still there.
    final songs = <String, Track>{};
    for (final original in tracks) {
      final t = _hostCopies[original.id] ?? original;
      for (final id in {t.id, ..._likedCopies(t)}) {
        songs[id] ??= _tracks[id] ?? t;
      }
    }
    // All at once: what is still wanted is found out anew after each change.
    songs.keys.forEach(_liked.remove);
    _forgetDemand();
    for (final MapEntry(key: id, value: song) in songs.entries) {
      if (!_wanted(id)) _deleteDownload(id);
      onUnliked?.call(song);
      _releaseSource(song);
    }
    _changed();
  }

  /// Saved online songs before resolving their on-device copies.
  List<Track> get savedOnlineTracks => [
    for (final id in {
      ..._liked.keys,
      for (final pl in _collections) ...pl.trackIds,
    })
      // Episodes aren't songs: they stay out of the song library.
      if (_tracks[id] case final t? when !t.isLocal && !t.isPodcast) t,
  ];

  List<String> get likedIds =>
      _liked.keys.toList()..sort((a, b) => _liked[b]!.compareTo(_liked[a]!));

  Track? stored(String id) => _tracks[id] ?? _historyTracks[id];

  /// Whether something here still plays the file of [id], a remix included.
  bool keepsFile(String id) => stored(id) != null || _tracks.values.any((t) => t.remix?.source.id == id);

  /// Songs you have liked, put in a playlist or downloaded whose id starts
  /// with [prefix].
  List<Track> storedUnder(String prefix) => [for (final t in _tracks.values) if (t.id.startsWith(prefix)) t];

  /// Finds the library identity of a file already managed by Arion.
  Track? trackForDownload(String path) {
    final opened = p.canonicalize(path);
    Track? match;
    for (final MapEntry(key: id, value: file) in _downloads.entries) {
      if (p.canonicalize(file) != opened) continue;
      final track = _tracks[id];
      if (track == null) continue;
      if (_liked.containsKey(id)) return track;
      match ??= track;
    }
    return match;
  }

  /// Export tags identify existing tracks without carrying their source URLs.
  Track? trackForExport(String key) {
    for (final tracks in [_tracks.values, _historyTracks.values]) {
      for (final track in tracks) {
        if (!track.isLocal && ExportTrackIdentity.keyFor(track.id) == key) {
          return track;
        }
      }
    }
    return null;
  }

  /// [t] as a shared playlist carries it: the online song it is, or with
  /// [uploads], your file's upload while that link works. Null when it stays
  /// here. Nothing is uploaded for this.
  Track? sharedCopy(Track t, {required bool uploads}) {
    final online = onlineCopy(t);
    if (online != null) return forSharing(online);
    final link = uploads ? uploadLink(t.id) : null;
    return link == null
        ? null
        : Track(
            id: 'link:$link',
            title: t.rawTitle,
            artist: t.rawArtist,
            album: t.album,
            origin: TrackOrigin.link,
            uri: link,
            pageUrl: link,
            duration: t.duration,
            year: t.year,
            trackNumber: t.trackNumber,
          );
  }

  /// [t] with its web address again, for sharing: a downloaded copy plays
  /// from disk, and only the saved song still knows where it came from.
  Track forSharing(Track t) {
    final saved = stored(t.id);
    return t.path == null || saved == null || saved.path != null || saved.uri == null ? t : t.copyWith(uri: saved.uri);
  }

  /// Plays downloaded copies from disk instead of streaming.
  Track resolve(Track t) {
    final track = _withCover(_withEditedTags(t));
    final path = downloadedPath(track);
    return path == null ? track : track.copyWith(uri: path, path: path);
  }

  /// A file can be removed or moved outside Arion while the app is running.
  String? downloadedPath(Track t) => _existingDownload(t.id);

  String? _existingDownload(String id) {
    final path = _downloads[id];
    return path != null && !_unreadableDownloads.contains(path) &&
        File(path).existsSync() ? path : null;
  }

  /// Keep the old copy on disk until a replacement has been recorded.
  bool markDownloadUnreadable(Track track, String path) {
    if (_downloads[track.id] != path || !_unreadableDownloads.add(path)) return false;
    _downloadsRevision++;
    _changed(tracksChanged: false);
    return true;
  }

  /// Uses a download set aside as unreadable after all, when there is nothing
  /// else to play it from. False when it isn't one, or its file is gone.
  bool trustDownload(Track track) {
    final path = _downloads[track.id];
    if (path == null || !File(path).existsSync() || !_unreadableDownloads.remove(path)) return false;
    _downloadsRevision++;
    _changed(tracksChanged: false);
    return true;
  }

  String? playableFile(Track t) {
    if (t.remix != null) return playableFile(sourceOf(t));
    final opened = t.openedFile;
    if (opened != null) return File(opened).existsSync() ? opened : null;
    final download = downloadedPath(t);
    if (download != null) return download;
    final path = t.isLocal ? t.path ?? t.uri : null;
    return path != null && File(path).existsSync() ? path : null;
  }

  // Widget builds and selectors can ask about many files at once. Verify
  // those paths in batches and update the view only when the answer changes.
  final _displayFiles = <String, (bool, DateTime)>{};
  final _displayChecks = <String>{};
  bool _checkingDisplayFiles = false;
  bool _disposed = false;

  String? downloadedPathForDisplay(Track track) =>
      _unreadableDownloads.contains(_downloads[track.id])
          ? null
          : _pathForDisplay(_downloads[track.id]);

  String? playableFileForDisplay(Track track) {
    if (track.remix != null) return playableFileForDisplay(sourceOf(track));
    final opened = track.openedFile;
    if (opened != null) return _pathForDisplay(opened);
    return downloadedPathForDisplay(track) ??
        (track.isLocal ? _pathForDisplay(track.path ?? track.uri) : null);
  }

  Track resolveForDisplay(Track t) {
    final track = _withCover(_withEditedTags(t));
    final path = downloadedPathForDisplay(track);
    if (path == null || (track.uri == path && track.path == path)) return track;
    return track.copyWith(uri: path, path: path);
  }

  String? _pathForDisplay(String? path) {
    if (path == null) return null;
    final cached = _displayFiles[path];
    if (!_disposed &&
        (cached == null ||
            DateTime.now().difference(cached.$2) >=
                const Duration(seconds: 15))) {
      _displayChecks.add(path);
      if (!_checkingDisplayFiles) {
        _checkingDisplayFiles = true;
        scheduleMicrotask(_checkDisplayFiles);
      }
    }
    return cached?.$1 == false ? null : path;
  }

  Future<void> _checkDisplayFiles() async {
    while (!_disposed && _displayChecks.isNotEmpty) {
      final paths = _displayChecks.toList(growable: false);
      final started = DateTime.now();
      final existing = await _existingDisplayFiles(paths);
      _displayChecks.removeAll(paths);
      if (_disposed) return;
      final now = DateTime.now();
      var changed = false;
      for (final path in paths) {
        final previous = _displayFiles[path];
        if (previous != null && previous.$2.isAfter(started)) continue;
        final exists = existing.contains(path);
        if ((_displayFiles[path]?.$1 ?? true) != exists) changed = true;
        _displayFiles[path] = (exists, now);
      }
      if (changed) {
        _availabilityRevision++;
        notifyListeners();
      }
    }
    _checkingDisplayFiles = false;
  }

  @override
  void dispose() {
    _disposed = true;
    _downloadNotification?.cancel();
    _displayChecks.clear();
    super.dispose();
  }

  Iterable<Track> get downloadedTracksForDisplay sync* {
    for (final id in _downloads.keys) {
      if (_tracks[id] case final track?
          when downloadedPathForDisplay(track) != null) {
        yield track;
      }
    }
  }

  void updateTrack(Track track) {
    if (!_tracks.containsKey(track.id)) return;
    _editedTags.add(track.id);
    _tracks[track.id] = track;
    _changed();
  }

  Set<String> get downloadedPaths => _downloads.values.toSet();

  /// Song id and file of every download, as a copy safe to loop over.
  List<MapEntry<String, String>> get downloadEntries => _downloads.entries.toList();

  /// A downloaded file was moved (into or out of an album folder).
  /// Whoever still uses it goes along; with nobody left, all of them removed
  /// while it moved, the file goes too. Returns whether it is still there.
  bool moveDownload(String old, String path) {
    if (!_downloads.containsValue(old)) {
      final root = downloadRoot?.call();
      final folder = p.dirname(path);
      _deleteQuietly(path, thenEmpty: root != null && p.isWithin(root, folder) ? folder : null);
      return false;
    }
    if (_unreadableDownloads.remove(old)) _unreadableDownloads.add(path);
    _displayFiles.remove(old);
    for (final other in _downloads.keys.toList()) {
      if (_downloads[other] == old) _downloads[other] = path;
    }
    _displayFiles[path] = (true, DateTime.now());
    _downloadsRevision++;
    _changed(tracksChanged: false);
    return true;
  }

  /// What a song's file says, read after the song was already saved.
  void applyFileTags(Track read) {
    final stored = _tracks[read.id];
    if (stored == null) return;
    _tracks[read.id] = _withFileTags(stored.copyWith(
        title: read.rawTitle, artist: read.rawArtist, album: read.album, duration: read.duration, year: read.year, trackNumber: read.trackNumber));
    _changed();
  }

  final _largeCovers = <String, String>{};

  /// These aren't saved with the library, only shown.
  void _coversFound() {
    _tracksRevision++;
    _trackSnapshot = null;
    notifyListeners();
  }

  /// The "Musify covers" setting changed: what was found may no longer fit.
  void forgetLargeCovers() {
    if (_largeCovers.isEmpty) return;
    _largeCovers.clear();
    _coversFound();
  }

  /// A better picture was found for a song: on every saved copy of it.
  void setArtUrl(String id, String url) {
    final saved = _tracks[id];
    final changed = saved != null && saved.artUrl != url;
    if (changed) _tracks[id] = saved.copyWith(artUrl: url);
    // Songs you haven't saved, in search results and on pages, show it too.
    final found = _largeCovers[id] != url;
    _largeCovers[id] = url;
    changed ? _changed() : found ? _coversFound() : null;
    var recent = false;
    if (_historyTracks[id] case final old? when old.artUrl != url) {
      _historyTracks[id] = old.copyWith(artUrl: url);
      recent = true;
    }
    for (final (i, item) in _recent.indexed.toList()) {
      if (item.track case final song? when song.id == id && song.artUrl != url) {
        _recent[i] = RecentItem.song(song.copyWith(artUrl: url))..at = item.at;
        recent = true;
      }
    }
    if (recent) _saveHistory();
  }

  /// [complete] gives a saved song that lacks something its details, once its
  /// album could be read.
  void fillIn(Iterable<Track> songs, Track Function(Track stored, Track full) complete) {
    var changed = false;
    for (final full in songs) {
      final stored = _tracks[full.id];
      if (stored == null) continue;
      _tracks[full.id] = _withFileTags(complete(stored, full));
      changed = true;
    }
    if (changed) _changed();
  }

  /// A download found the song's real album and cover.
  void applyDetails(Track full) {
    final stored = _tracks[full.id];
    if (stored == null) return;
    if (stored.album == full.album &&
        stored.albumId == full.albumId &&
        stored.artUrl == full.artUrl &&
        (full.year == null || stored.year == full.year) &&
        (full.trackNumber == null || stored.trackNumber == full.trackNumber)) {
      return;
    }
    // Where nothing was found, [full] still has the album you gave it.
    final album = full.album == _appEdit(full.id)?['album'] ? stored.album : full.album;
    _tracks[full.id] = _withFileTags(stored.copyWith(album: album, albumId: full.albumId, artUrl: full.artUrl, year: full.year, trackNumber: full.trackNumber));
    _changed();
  }

  /// Whether two entries are the same recording: a song liked from one place
  /// and saved with its album from another has two ids.
  bool sameSong(Track a, Track b) {
    if (a.id == b.id) return true;
    if (a.isLocal || b.isLocal || a.isPodcast || b.isPodcast || a.remix != null || b.remix != null) return false;
    final x = a.duration, y = b.duration;
    return x != null &&
        y != null &&
        (x - y).abs() <= const Duration(seconds: 2) &&
        (a.rawTitle.trim().toLowerCase() == b.rawTitle.trim().toLowerCase() ||
            // An album can have a song both with and without its guest, so
            // both sides have to name one.
            bareTitle(a.rawTitle).trim().toLowerCase() == bareTitle(b.rawTitle).trim().toLowerCase() &&
                sameGuests(a.rawTitle, a.rawArtist, b.rawTitle, b.rawArtist) == true) &&
        a.album != 'Unknown album' &&
        a.albumKey == b.albumKey;
  }

  /// Whether [a] can go without a file of its own and use [b]'s. Titles and
  /// lengths don't tell a clean version from its explicit one.
  bool sameDownload(Track a, Track b) => sameSong(a, b) && a.explicit == b.explicit;

  static Future<bool> _sameBytes(String a, String b) async {
    if (await File(a).length() != await File(b).length()) return false;
    return await sha256.bind(File(a).openRead()).first == await sha256.bind(File(b).openRead()).first;
  }

  /// Moves about to be made, from a file to where it goes: saved first, so a
  /// crash in between is put right at the next start.
  final _moves = <String, String>{};

  /// False when that couldn't be saved, and nothing should be moved.
  Future<bool> planMoves(Map<String, String> moves) {
    _moves.addAll(moves);
    _changed(tracksChanged: false);
    return flushed();
  }

  Future<void> endMoves() async {
    if (_moves.isEmpty) return;
    _moves.clear();
    _changed(tracksChanged: false);
    await flush();
  }

  /// Gives [t] the file another copy of the song was downloaded to, so it
  /// isn't downloaded twice. False when there is none.
  bool shareDownload(Track t) {
    for (final MapEntry(key: id, value: path) in _downloads.entries) {
      final other = _tracks[id];
      if (other == null || !sameDownload(other, t) || _existingDownload(id) == null) continue;
      markDownloaded(t, path);
      return true;
    }
    return false;
  }

  /// Removes the extra files of songs that were downloaded twice; every copy
  /// then uses the one file. [waiting] when one is [busy] or locked: try again.
  Future<({bool removed, bool waiting})> mergeDownloads({bool Function(String id)? busy}) async {
    var removed = false, waiting = false;
    // The file to keep: one you edited, then one an offline album or playlist has.
    int rank(String id) => _editedTags.contains(id) ? 0 : (_inOfflineCollection(id) ? 1 : 2);
    final ids = _downloads.keys.toList()..sort((a, b) => rank(a).compareTo(rank(b)));
    final kept = <String, List<Track>>{};
    final plan = <({String path, String keep, List<String> users, bool same})>[];
    for (final id in ids) {
      final song = _tracks[id], path = _downloads[id];
      if (song == null || path == null || _unreadableDownloads.contains(path)) continue;
      final same = kept.putIfAbsent(bareTitle(song.rawTitle).trim().toLowerCase(), () => []);
      final others = [for (final t in same) if (sameSong(t, song)) t];
      if (others.any((t) => _downloads[t.id] == path)) continue;
      // Only a file that is the very same, byte for byte, may be deleted. A
      // matching title says nothing about the version or the quality.
      (String, String, bool)? twin;
      for (final other in others) {
        final keep = _downloads[other.id];
        if (keep == null) continue;
        try {
          final kind = File(keep).statSync();
          if (kind.type != FileSystemEntityType.file || kind.size == 0 || !File(path).existsSync()) continue;
          // Two spellings of one place are one file.
          final onePlace = await FileSystemEntity.identical(keep, path);
          if (onePlace || await _sameBytes(keep, path)) {
            twin = (other.id, keep, onePlace);
            break;
          }
        } on FileSystemException {
          waiting = true;
        }
      }
      if (twin == null) {
        if (File(path).existsSync()) same.add(song);
        continue;
      }
      final (other, keep, onePlace) = twin;
      // The library may have changed while the files were read.
      if (_downloads[id] != path || _downloads[other] != keep) {
        waiting = true;
        continue;
      }
      final users = [for (final e in _downloads.entries) if (e.value == path) e.key];
      if (busy != null && users.any(busy)) {
        waiting = true;
        continue;
      }
      for (final user in users) {
        _downloads[user] = keep;
      }
      _displayFiles.remove(path);
      plan.add((path: path, keep: keep, users: users, same: onePlace));
    }
    if (plan.isEmpty) return (removed: false, waiting: waiting);
    // The library names the surviving file, and that is saved, before any
    // other copy is deleted: a crash in between must not leave it pointing at
    // a file that is gone.
    void undo(Iterable<({String path, String keep, List<String> users, bool same})> items) {
      for (final item in items) {
        for (final user in item.users) {
          // Only what is still as this left it.
          if (_downloads[user] == item.keep) _downloads[user] = item.path;
        }
      }
    }

    _downloadsRevision++;
    _changed(tracksChanged: false);
    if (!await flushed()) {
      // Not saved: nothing is deleted, and it is tried again later.
      undo(plan);
      _downloadsRevision++;
      _changed(tracksChanged: false);
      return (removed: false, waiting: true);
    }
    var locked = false;
    for (final item in plan) {
      if (!item.same && !_downloads.containsValue(item.path)) {
        try {
          await File(item.path).delete();
        } on FileSystemException {
          // In use: it stays, with its place in the library, for later.
          undo([item]);
          waiting = locked = true;
          continue;
        }
      }
      removed = true;
      final root = downloadRoot?.call();
      final folder = p.dirname(item.path);
      if (root != null && p.isWithin(root, folder)) await AlbumFolders.removeIfEmpty(folder);
    }
    if (locked) {
      _downloadsRevision++;
      _changed(tracksChanged: false);
    }
    return (removed: removed, waiting: waiting);
  }

  /// Records a finished download. If the song was unliked while it was
  /// downloading, the file is removed again.
  void markDownloaded(Track t, String path) {
    final song = _tracks[t.id] ?? t;
    final old = _downloads[t.id];
    final repaired = old != null && old != path && _unreadableDownloads.contains(old);
    // The other copies that were waiting for this file, also the originals of
    // remixes, which may not be songs of yours themselves.
    final sources = {
      for (final id in {..._liked.keys, ..._offlineTrackIds})
        ?_tracks[id]?.remix?.source.id: ?_tracks[id]?.remix?.source,
    };
    final others = [
      for (final id in {..._liked.keys, ..._offlineTrackIds, ...sources.keys})
        if (_tracks[id] ?? sources[id] case final other? when id != t.id &&
            ((repaired && _downloads[id] == old) ||
             (!_downloads.containsKey(id) && sameDownload(song, other)))) other,
    ];
    final wanted = _wanted(t.id);
    if (!wanted && others.isEmpty) {
      // Unliked while it downloaded; a file another copy uses stays.
      if (!_downloads.containsValue(path)) _deleteQuietly(path);
      return;
    }
    if (wanted) {
      // A liked track or a track from an offline playlist is already indexed.
      _tracks.putIfAbsent(t.id, () {
        _trackSnapshot = null;
        return t;
      });
      _downloads[t.id] = path;
    }
    for (final other in others) {
      _tracks.putIfAbsent(other.id, () {
        _trackSnapshot = null;
        return other;
      });
      _downloads[other.id] = path;
    }
    if (repaired && !_downloads.containsValue(old)) {
      _unreadableDownloads.remove(old);
      final root = downloadRoot?.call();
      if (root != null && p.isWithin(root, old)) {
        // A crash before the library save must leave the previous file alone.
        unawaited(Future<void>(() async {
          if (await flushed() && !_downloads.containsValue(old)) _deleteQuietly(old);
        }));
      }
    }
    _displayFiles[path] = (true, DateTime.now());
    _downloadsRevision++;
    _downloadNotification ??= Timer(const Duration(milliseconds: 100), () {
      _downloadNotification = null;
      if (!_disposed) notifyListeners();
    });
    _scheduleSave();
  }

  // ---- playlists ----
  /// Pinned playlists first, newest first within each group.
  Iterable<Playlist> get orderedPlaylists sync* {
    yield* playlists.reversed.where((p) => p.pinned);
    yield* playlists.reversed.where((p) => !p.pinned);
  }

  void setPlaylistPinned(Playlist playlist, bool pinned) {
    if (!playlists.contains(playlist) || playlist.pinned == pinned) return;
    playlist.pinned = pinned;
    _changed(tracksChanged: false);
  }

  // ---- folders ----
  /// The folder [pl] is shown in; null for none (or one that's gone).
  PlaylistFolder? folderOf(Playlist pl) => folders.where((f) => f.id == pl.folder).firstOrNull;

  PlaylistFolder createFolder(String name) {
    final folder = PlaylistFolder(id: 'fd_${DateTime.now().microsecondsSinceEpoch}', name: name.trim());
    folders.add(folder);
    _changed(tracksChanged: false);
    return folder;
  }

  void renameFolder(PlaylistFolder folder, String name) {
    if (name.trim().isEmpty) return;
    folder.name = name.trim();
    _changed(tracksChanged: false);
  }

  /// The folder goes; its playlists stay, outside any folder.
  void deleteFolder(PlaylistFolder folder) {
    if (!folders.remove(folder)) return;
    for (final pl in playlists) {
      if (pl.folder == folder.id) pl.folder = null;
    }
    _changed(tracksChanged: false);
  }

  void moveToFolder(Playlist pl, PlaylistFolder? folder) {
    if (pl.folder == folder?.id) return;
    pl.folder = folder?.id;
    _changed(tracksChanged: false);
  }

  /// Your saved copy of the online playlist [key], if any.
  Playlist? savedPlaylist(String key) =>
      playlists.where((p) => p.savedFrom == key).firstOrNull;

  Playlist createPlaylist(
    String name, {
    Iterable<Track> tracks = const [],
    String? savedFrom,
    String? id,
    /// When songs were added to the list this one is taken from.
    Map<String, DateTime> at = const {},
  }) {
    final pl = Playlist(
      id: id ?? 'pl_${DateTime.now().microsecondsSinceEpoch}',
      name: name.trim(),
      created: DateTime.now(),
      savedFrom: savedFrom,
    );
    playlists.add(pl);
    final songs = tracks.toList();
    if (songs.any((t) => t.fromJamHost)) {
      for (final t in songs) {
        addToPlaylist(pl, t);
      }
      _changed();
      return pl;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final t in songs) {
      _remember(t);
      pl.trackIds.add(t.id);
      _placing[pl]?.add(t.id);
      pl.added[t.id] = at[t.id]?.millisecondsSinceEpoch ?? now;
    }
    _changed();
    return pl;
  }

  void setPlaylistDetails(
    Playlist pl, {
    required String name,
    String? description,
  }) {
    if (name.trim().isNotEmpty) pl.name = name.trim();
    final d = description?.trim();
    pl.description = (d == null || d.isEmpty) ? null : d;
    _changed(tracksChanged: false);
  }

  /// Sets (or with null [bytes], removes) a playlist's own cover picture.
  Future<void> setPlaylistCover(
    Playlist pl,
    Uint8List? bytes, {
    String ext = 'jpg',
  }) async {
    // The new one is written first: a full disk leaves the old picture.
    if (bytes != null) {
      final dir = Directory(
        p.join(
          (await getApplicationSupportDirectory()).path,
          'playlist_covers',
        ),
      );
      await dir.create(recursive: true);
      // New name each time so the old picture isn't shown from the image cache.
      final file = File(
        p.join(
          dir.path,
          coverFileName(pl.id, DateTime.now(), ext),
        ),
      );
      await file.writeAsBytes(bytes);
      _deleteCover(pl);
      pl.cover = file.path;
    } else {
      _deleteCover(pl);
    }
    _changed(tracksChanged: false);
  }

  /// The id and [ext] can come from someone else's backup, so they never
  /// decide where the picture goes or what kind of file it is.
  @visibleForTesting
  static String coverFileName(String id, DateTime now, String ext) {
    final name = RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(id) ? id : sha256.convert(utf8.encode(id)).toString();
    final type = ext.toLowerCase();
    final known = const {'jpg', 'jpeg', 'png', 'webp', 'gif'}.contains(type);
    return '$name-${now.millisecondsSinceEpoch}.${known ? type : 'jpg'}';
  }

  void _deleteCover(Playlist pl) {
    final c = pl.cover;
    pl.cover = null;
    if (c != null) _deleteQuietly(c);
  }

  // ---- saved albums ----
  /// How an artist's name is compared when following: not by case or spaces.
  static String followKey(String name) => name.trim().toLowerCase();

  /// The names that [raw] (a stored or backed-up map) holds, as many as can
  /// be real.
  static Map<String, String> _followedIn(Object? raw) => {
    if (raw is Map)
      for (final e in raw.entries.take(5000))
        if (e.key is String && e.value is String && (e.value as String).trim().isNotEmpty && (e.value as String).length <= 200)
          followKey(e.value as String): (e.value as String).trim(),
  };

  /// The artists you follow, in the order of their names.
  List<String> get followedArtists => _followed.values.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

  /// The artists you chose not to hear, in the order of their names.
  List<String> get blockedArtists => _blocked.values.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

  bool isFollowing(String artist) => _followed.containsKey(followKey(artist));

  bool isBlocked(String artist) => _blocked.containsKey(followKey(artist));

  /// Whether an artist you chose not to hear is on [t]: in any place of the
  /// artist line, or named as a guest in the title.
  bool blocks(Track t) {
    if (_blocked.isEmpty || t.isRadio || t.isPodcast) return false;
    return blocksCredit(t.artist) || blocksCredit(t.rawArtist) || featuredIn(t.rawTitle, t.rawArtist).guests.any(blocksCredit);
  }

  /// Whether one of them is in an artist line.
  bool blocksCredit(String artists) =>
      _blocked.isNotEmpty && (isBlocked(artists) || creditParts(artists).any((part) => part.isName && isBlocked(part.text)));

  void setBlocked(String artist, bool blocked) {
    if (artist.trim().isEmpty || isBlocked(artist) == blocked) return;
    blocked ? _blocked[followKey(artist)] = artist.trim() : _blocked.remove(followKey(artist));
    _changed(tracksChanged: false);
  }

  void follow(String artist) {
    if (artist.trim().isEmpty || isFollowing(artist)) return;
    _followed[followKey(artist)] = artist.trim();
    _changed(tracksChanged: false);
  }

  void unfollow(String artist) {
    if (_followed.remove(followKey(artist)) != null) _changed(tracksChanged: false);
  }

  /// The saved album for [key] (see [albumSaveKey]), if any.
  Playlist? savedAlbum(String key) {
    final name = key.split('|').first;
    return savedAlbums.where((a) => a.savedFrom == key).firstOrNull ??
      // Saved before Arion learned that "A & B" is one artist, say: the key
      // has changed since, the album and its songs haven't.
      savedAlbums.where((a) {
        final from = a.savedFrom;
        if (from == null || !from.startsWith(name) || from.length > name.length && from[name.length] != '|' || a.trackIds.isEmpty) return false;
        final first = _tracks[a.trackIds.first];
        return first != null && albumSaveKey(first) == key;
      }).firstOrNull;
  }

  static String albumSaveKey(Track t) => 'album:${t.albumKey}';

  /// The saved album [id] after its songs were renamed: it goes by [first]'s
  /// album now, and keeps its songs and whether it is offline.
  void renameSavedAlbum(String id, Track first, String name) {
    final i = savedAlbums.indexWhere((a) => a.id == id);
    if (i < 0) return;
    final a = savedAlbums[i];
    savedAlbums[i] = Playlist(
      id: a.id,
      name: name,
      created: a.created,
      trackIds: a.trackIds,
      cover: a.cover,
      description: a.description,
      savedFrom: albumSaveKey(first),
      pinned: a.pinned,
      folder: a.folder,
      added: a.added,
    );
    _changed();
  }

  Playlist saveAlbum(String name, List<Track> tracks) {
    final a = Playlist(
      id: 'al_${DateTime.now().microsecondsSinceEpoch}',
      name: name.trim(),
      created: DateTime.now(),
      savedFrom: albumSaveKey(tracks.first),
      trackIds: [for (final t in tracks) t.id],
    );
    tracks.forEach(_remember);
    savedAlbums.add(a);
    _changed();
    return a;
  }

  /// Removes a saved album and the downloads only it kept.
  void removeSavedAlbum(Playlist a) {
    savedAlbums.remove(a);
    _offline.remove(a.id);
    _prune();
    _changed();
  }

  void deletePlaylist(Playlist pl) {
    _deleteCover(pl);
    playlists.remove(pl);
    _placing.remove(pl);
    _offline.remove(pl.id);
    _prune();
    _changed();
  }

  bool addToPlaylist(Playlist pl, Track t) {
    final pending = _addSong(pl, t, notify: true);
    if (pending == null) return false;
    unawaited(pending);
    return true;
  }

  /// [present] is the playlist's songs, when many are added at once: the
  /// caller tells listeners once, after the last.
  Future<bool>? _addSong(Playlist pl, Track t, {required bool notify, Set<String>? present}) {
    t = hostCopy(t.id) ?? t;
    if (t.fromJamHost) {
      _alignPlacing(pl);
      final order = _placing[pl] ??= [...pl.trackIds];
      if (order.contains(t.id)) return null;
      order.add(t.id);
      return _placeCopy(pl, t, notify: notify);
    }
    _remember(t);
    if (present == null ? pl.trackIds.contains(t.id) : !present.add(t.id)) return null;
    pl.trackIds.add(t.id);
    _placing[pl]?.add(t.id);
    pl.added[t.id] = DateTime.now().millisecondsSinceEpoch;
    if (present != null) return Future.value(true);
    _changed();
    if (isOffline(pl)) onWantOffline?.call([t]);
    return Future.value(true);
  }

  /// Reserve positions immediately, but count a host file only when saved.
  Future<int> addSongsToPlaylist(Playlist pl, Iterable<Track> tracks) async {
    final pending = <Future<bool>>[];
    final present = pl.trackIds.toSet();
    final before = pl.trackIds.length;
    for (final t in tracks) {
      if (_addSong(pl, t, notify: false, present: present) case final task?) pending.add(task);
    }
    if (pl.trackIds.length > before) {
      final added = [for (final id in pl.trackIds.skip(before)) ?_tracks[id]];
      _changed();
      if (isOffline(pl)) onWantOffline?.call(added);
    }
    return (await Future.wait(pending)).where((added) => added).length;
  }

  void removeFromPlaylist(Playlist pl, String trackId) {
    pl.trackIds.remove(trackId);
    _alignPlacing(pl);
    _prune();
    _changed();
  }

  VoidCallback? _undoRemoval;

  /// Removes songs from [pl] and remembers how to put them back where they
  /// were (see [undoRemoval]).
  void removeFromPlaylistUndoably(Playlist pl, Iterable<String> ids) {
    final before = [...pl.trackIds];
    final gone = ids.where(before.contains).toSet().toList()
      ..sort((a, b) => before.indexOf(a).compareTo(before.indexOf(b)));
    if (gone.isEmpty) return;
    final dates = {for (final id in gone) id: ?pl.added[id]};
    final songs = [for (final id in gone) ?_tracks[id]];
    gone.forEach(pl.trackIds.remove);
    _alignPlacing(pl);
    _prune();
    _changed();
    _undoRemoval = () {
      // The playlist itself may be gone by now.
      if (pl != savedEpisodes && pl != newEpisodes && !playlists.contains(pl)) return;
      songs.forEach(_remember);
      for (final id in gone) {
        if (!pl.trackIds.contains(id)) pl.trackIds.insert(min(before.indexOf(id), pl.trackIds.length), id);
      }
      pl.added.addAll(dates);
      _alignPlacing(pl);
      _changed();
      // An offline playlist gets the songs' files again.
      if (isOffline(pl)) onWantOffline?.call(songs);
    };
  }

  /// Unlikes songs, all copies of each, and remembers how to like them again
  /// with the date they had (see [undoRemoval]).
  void unlikeUndoably(Iterable<Track> tracks) {
    final before = {..._liked};
    final songs = {for (final id in before.keys) id: ?_tracks[id]};
    unlikeAll(tracks);
    final gone = [for (final id in before.keys) if (!_liked.containsKey(id)) id];
    if (gone.isEmpty) return;
    _undoRemoval = () {
      final again = [for (final id in gone) if (!_liked.containsKey(id)) ?songs[id]];
      if (again.isEmpty) return;
      for (final t in again) {
        _remember(t);
        _liked[t.id] = before[t.id]!;
      }
      _changed();
      // Its download is fetched again.
      onLiked?.call(again);
    };
  }

  /// Puts back what was removed last. False when there's nothing to.
  bool undoRemoval() {
    final undo = _undoRemoval;
    _undoRemoval = null;
    undo?.call();
    return undo != null;
  }

  void movePlaylistTrack(Playlist pl, int from, int to) {
    final id = pl.trackIds.removeAt(from);
    pl.trackIds.insert(to > from ? to - 1 : to, id);
    _alignPlacing(pl);
    _changed();
  }
}

/// Deletes a file in the background; a file that is already gone is fine.
void _deleteQuietly(String path, {String? thenEmpty}) {
  unawaited(File(path).delete().then<void>((_) async {
    await deleteLrc(path);
    if (thenEmpty != null) await AlbumFolders.removeIfEmpty(thenEmpty);
  }, onError: (Object e) {
    if (e is! PathNotFoundException) debugPrint('Could not delete $path: $e');
  }));
}

Future<Set<String>> _existingDisplayFiles(List<String> paths) async {
  if (paths.length > 64) {
    return Isolate.run(
      () => {
        for (final path in paths)
          if (File(path).existsSync()) path,
      },
    );
  }
  final exists = await Future.wait(
    paths.map(
      (path) =>
          File(path).exists().onError<FileSystemException>((_, _) => false),
    ),
  );
  return {
    for (final (i, path) in paths.indexed)
      if (exists[i]) path,
  };
}
