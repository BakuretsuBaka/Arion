part of 'user_library.dart';

/// Reading and writing the library for sync between devices. [out] gives a
/// song's id as the other device knows it (null: can't be sent), [local] turns
/// it back into this device's (null: not here).
extension UserLibrarySync on UserLibrary {
  SyncState syncState(String? Function(String id) out, Map<String, String> coverShas, {SyncState last = const {}}) {
    final state = SyncState();
    // A remix has its own record, the only one that says what it is made from.
    void song(String id) {
      final track = _tracks[id] ?? _historyTracks[id];
      if (track != null && !track.isLocal && track.remix == null) state['track:$id'] = track.toPortableJson();
    }

    // One made from your file names the file as the other device knows it,
    // where it has it.
    Map<String, dynamic> portable(Track t) {
      final data = t.toPortableJson();
      final source = t.remix?.source;
      if (source != null && source.isLocal) {
        final sent = source.id.startsWith('local#') ? null : out(source.id);
        if (sent != null) (data['remix']['source'] as Map)['id'] = sent;
      }
      return data;
    }

    // Remixes go whether liked or not.
    for (final t in remixes) {
      state['remix:${t.id}'] = portable(t);
    }

    for (final MapEntry(key: id, value: at) in _liked.entries) {
      if (out(id) case final sent?) {
        state['like:$sent'] = at.millisecondsSinceEpoch;
        song(id);
      }
    }
    void list(String prefix, Playlist pl) {
      final order = <String>[];
      for (final id in pl.trackIds) {
        if (out(id) case final sent?) {
          state['$prefix:${pl.id}|$sent'] = pl.added[id] ?? 0;
          order.add(sent);
          song(id);
        }
      }
      state['${prefix}order:${pl.id}'] = order;
    }

    for (final pl in playlists) {
      state['pl:${pl.id}'] = {
        'name': pl.name,
        'created': pl.created.millisecondsSinceEpoch,
        'description': pl.description,
        'pinned': pl.pinned,
        'folder': pl.folder,
        'savedFrom': pl.savedFrom,
        // A picture that can't be read wasn't removed: it stays as last
        // agreed, or the other device would drop its own.
        'cover': pl.cover == null ? null : coverShas[pl.cover] ?? (last['pl:${pl.id}'] as Map?)?['cover'],
      };
      list('plsong', pl);
    }
    for (final a in savedAlbums) {
      final key = a.savedFrom;
      if (key == null) continue;
      state['al:$key'] = {'name': a.name, 'created': a.created.millisecondsSinceEpoch, 'id': a.id};
      state['alorder:$key'] = [
        for (final id in a.trackIds)
          ?out(id),
      ];
      a.trackIds.forEach(song);
    }
    for (final id in savedEpisodes.trackIds) {
      state['episode:$id'] = savedEpisodes.added[id] ?? 0;
      song(id);
    }
    for (final MapEntry(:key, :value) in _followed.entries) {
      state['follow:$key'] = value;
    }
    for (final MapEntry(:key, :value) in _blocked.entries) {
      state['block:$key'] = value;
    }
    for (final f in folders) {
      state['folder:${f.id}'] = f.name;
    }
    for (final s in stations) {
      state['station:${s.id}'] = s.toJson();
    }
    for (final id in _editedTags) {
      final track = _tracks[id];
      if (track != null && !track.isLocal) {
        state['edit:$id'] = {'title': track.rawTitle, 'artist': track.rawArtist, 'album': track.album};
      }
    }
    for (final MapEntry(key: id, value: name) in _covers.entries) {
      final sent = _isNamedCover(id) ? id : out(id);
      final sha = coverShas[p.join(_coverFolder.path, name)] ?? last['cover:$sent'];
      if (sent != null && sha != null) state['cover:$sent'] = sha;
    }
    for (final MapEntry(key: id, value: name) in _albumCovers.entries) {
      final sent = out(id);
      final sha = coverShas[p.join(_coverFolder.path, name)] ?? last['albumcover:$sent'];
      if (sent != null && sha != null) state['albumcover:$sent'] = sha;
    }
    for (final MapEntry(key: id, value: edit) in _appEdits.entries) {
      if (out(id) case final sent?) state['appedit:$sent'] = UserLibrary._withoutWas(edit);
    }
    for (final MapEntry(key: id, value: edit) in _fileEdits.entries) {
      if (out(id) case final sent? when sent.startsWith('file:')) state['filetags:$sent'] = edit;
    }
    // The links known for your files, so your other devices have them too.
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final id in {..._ownLinks.keys, ..._ownCopies.keys, ..._uploads.keys}) {
      final sent = out(id);
      if (sent == null || !sent.startsWith('file:')) continue;
      var upload = _uploads[id];
      if (upload != null && _replaced(id, upload.$3)) upload = null;
      final data = {
        'own': ?ownLink(id),
        'copy': ?_ownCopy(id)?.toPortableJson(),
        if (upload != null && (upload.$2 == 0 || upload.$2 > now)) 'up': [upload.$1, upload.$2, upload.$3],
        if (upload != null && upload.$2 > now) 'hours': ?_uploadHours[upload.$1],
        if (upload != null && (upload.$2 == 0 || upload.$2 > now)) 'at': ?_uploadTimes[upload.$1],
      };
      if (data.isNotEmpty) state['links:$sent'] = data;
    }
    for (final item in _recent) {
      final context = item.context;
      Object? sent;
      if (item.track case final t?) {
        sent = t.isLocal ? out(t.id) : portable(t);
      } else if (context != null) {
        final ids = [
          for (final id in context.trackIds)
            ?out(id),
        ];
        // 'tracks' is what a PlayContext reads; 'trackIds' tells it from a song.
        sent = context.toJson()
          ..['tracks'] = ids
          ..['trackIds'] = ids;
        context.trackIds.forEach(song);
      }
      final key = item.track != null && item.track!.isLocal ? 'song:${out(item.track!.id)}' : item.key;
      if (sent != null) state['recent:$key'] = {'at': item.at, 'item': sent};
    }
    return state;
  }

  /// The picture files [syncState] refers to by their digest.
  List<String> get syncPictures => [
    for (final pl in playlists) ?pl.cover,
    for (final name in _covers.values) p.join(_coverFolder.path, name),
    for (final name in _albumCovers.values.toSet()) p.join(_coverFolder.path, name),
  ];

  /// Brings the library from [before] (its [syncState] now) to [after]. Songs
  /// [out] can't send stay where they are: the other device never saw them.
  Future<void> applySync(
    SyncState before,
    SyncState after, {
    required String? Function(String id) local,
    required String? Function(String id) out,
    required Track? Function(String id) find,
    required Future<Uint8List?> Function(String sha) picture,
  }) async {
    final changed = <String>{
      for (final key in {...before.keys, ...after.keys})
        if (jsonEncode(before[key]) != jsonEncode(after[key])) key,
    };
    if (changed.isEmpty) return;
    Iterable<(String, Object?)> entries(String prefix) => [
      for (final key in changed)
        if (key.startsWith('$prefix:')) (key.substring(prefix.length + 1), after[key]),
    ];

    // Before the lists, which may name them.
    for (final (id, data) in entries('remix')) {
      if (data is! Map) {
        deleteRemix(id);
        continue;
      }
      var track = Track.fromJson(data.cast());
      var remix = track.remix;
      if (remix == null) continue;
      if (remix.source.isLocal && !remix.source.id.startsWith('local#')) {
        // Your file here, or the name it is waited for by
        // ([resolveRemixFiles]).
        final here = local(remix.source.id);
        final file = here != null && here.startsWith('local:') ? here : null;
        final waited = remix.source.id.startsWith('file:') ? remix.source.id : Remix.fingerprint(remix.source.id);
        track = track.copyWith(remix: Remix(remix.source.copyWith(id: file ?? waited), remix.fx));
      }
      _tracks[id] = track;
      _remixIds.add(id);
    }

    /// This device's song for a sent id, remembered so lists can show it.
    String? take(String sent) {
      final id = local(sent);
      if (id == null) return null;
      if (_tracks[id] == null) {
        final data = after['track:$id'];
        final track = data is Map ? Track.fromJson(data.cast()) : find(id);
        if (track == null || (data is Map && track.isLocal)) return null;
        _remember(track);
      }
      return id;
    }

    final newlyLiked = <Track>[], unliked = <Track>[];
    final wantOffline = <Track>[];

    for (final (key, name) in entries('follow')) {
      _followed.remove(key);
      _followed.addAll(UserLibrary._followedIn({key: name}));
    }

    for (final (key, name) in entries('block')) {
      _blocked.remove(key);
      _blocked.addAll(UserLibrary._followedIn({key: name}));
    }

    for (final (id, name) in entries('folder')) {
      final existing = folders.where((f) => f.id == id).firstOrNull;
      if (name is! String) {
        folders.remove(existing);
      } else if (existing == null) {
        folders.add(PlaylistFolder(id: id, name: name));
      } else {
        existing.name = name;
      }
    }

    // Pictures are written last: the lists are changed in one go, with nothing
    // of yours able to come in between.
    final later = <Future<void> Function()>[];

    for (final (id, data) in entries('pl')) {
      var pl = playlists.where((x) => x.id == id).firstOrNull;
      if (data is! Map) {
        if (pl != null) {
          _deleteCover(pl);
          playlists.remove(pl);
          _offline.remove(id);
        }
        continue;
      }
      if (pl == null) {
        pl = Playlist(
          id: id,
          name: data['name'] as String,
          created: DateTime.fromMillisecondsSinceEpoch(data['created'] as int),
          savedFrom: data['savedFrom'] as String?,
        );
        playlists.add(pl);
      }
      pl
        ..name = data['name'] as String
        ..description = data['description'] as String?
        ..pinned = data['pinned'] == true
        ..folder = data['folder'] as String?;
      final sha = data['cover'] as String?;
      final had = (before['pl:$id'] as Map?)?['cover'];
      if (sha != had) {
        final list = pl;
        later.add(() async {
          final bytes = sha == null ? null : await picture(sha);
          if (sha == null || bytes != null) await setPlaylistCover(list, bytes);
        });
      }
    }

    // Songs of playlists: who is in them, then in which order.
    final touched = <String>{
      for (final (key, _) in entries('plsong')) key.split('|').first,
      for (final (id, _) in entries('plsongorder')) id,
      for (final (id, data) in entries('pl'))
        if (data != null) id,
    };
    for (final listId in touched) {
      final pl = playlists.where((x) => x.id == listId).firstOrNull;
      if (pl == null) continue;
      final prefix = 'plsong:$listId|';
      final wanted = <String, int>{
        for (final MapEntry(:key, :value) in after.entries)
          if (key.startsWith(prefix)) key.substring(prefix.length): value as int,
      };
      final order = [for (final id in (after['plsongorder:$listId'] as List? ?? const [])) id as String];
      final placed = order.toSet();
      final sent = [
        for (final id in order)
          if (wanted.containsKey(id)) id,
        for (final id in wanted.keys)
          if (!placed.contains(id)) id,
      ];
      final old = pl.trackIds.toSet();
      final ids = <String>[];
      for (final one in sent) {
        if (take(one) case final id?) {
          ids.add(id);
          if (wanted[one]! > 0) pl.added[id] = wanted[one]!;
          if (!old.contains(id) && _offline.contains(listId)) wantOffline.add(_tracks[id]!);
        }
      }
      _keepUnsent(pl.trackIds, ids, out);
    }

    final albums = <String>{
      for (final (key, _) in entries('al')) key,
      for (final (key, _) in entries('alorder')) key,
    };
    for (final key in albums) {
      final data = after['al:$key'];
      final existing = savedAlbum(key);
      if (data is! Map) {
        if (existing != null) {
          savedAlbums.remove(existing);
          _offline.remove(existing.id);
        }
        continue;
      }
      final ids = [
        for (final one in (after['alorder:$key'] as List? ?? const []))
          ?take(one as String),
      ];
      if (existing != null) {
        _keepUnsent(existing.trackIds, ids, out);
      } else if (ids.isNotEmpty) {
        savedAlbums.add(Playlist(
          id: data['id'] as String,
          name: data['name'] as String,
          created: DateTime.fromMillisecondsSinceEpoch(data['created'] as int),
          savedFrom: key,
          trackIds: ids,
        ));
      }
    }

    for (final (sent, at) in entries('like')) {
      if (at is int) {
        final id = take(sent);
        if (id == null) continue;
        if (!_liked.containsKey(id)) newlyLiked.add(_tracks[id]!);
        _liked[id] = DateTime.fromMillisecondsSinceEpoch(at);
      } else {
        // Two copies of one file are one song to the other device.
        final gone = sent.startsWith('file:') ? [for (final id in _liked.keys) if (out(id) == sent) id] : [?local(sent)];
        for (final id in gone) {
          if (_liked.remove(id) == null) continue;
          if (_tracks[id] case final track?) unliked.add(track);
        }
      }
    }

    for (final (id, at) in entries('episode')) {
      if (at is int) {
        if (take(id) == null || savedEpisodes.trackIds.contains(id)) continue;
        savedEpisodes.trackIds.add(id);
        savedEpisodes.added[id] = at;
      } else {
        savedEpisodes.trackIds.remove(id);
        savedEpisodes.added.remove(id);
      }
    }

    for (final (id, data) in entries('station')) {
      stations.removeWhere((s) => s.id == id);
      if (data is Map) stations.insert(0, Track.fromJson(data.cast()));
    }

    // Details that got better on the other device (album, cover, year) for
    // songs already here; new songs arrive with the list that holds them.
    for (final (id, data) in entries('track')) {
      if (data is! Map || !before.containsKey('track:$id') || !_tracks.containsKey(id)) continue;
      final track = Track.fromJson(data.cast());
      // Not a remix's, which an older Arion still sends: see above.
      if (track.remix != null || _tracks[id]!.remix != null) continue;
      if (!track.isLocal && !_tracks[id]!.isLocal) _remember(track);
    }

    for (final (id, data) in entries('edit')) {
      final track = _tracks[id];
      if (data is Map && track != null) {
        _editedTags.add(id);
        _tracks[id] = track.copyWith(
          title: data['title'] as String,
          artist: data['artist'] as String,
          album: data['album'] as String,
        );
      }
    }

    // Only ever added: a device that doesn't have the file, or an older Arion,
    // leaves them out, which mustn't delete them here.
    for (final (sent, data) in entries('links')) {
      final id = local(sent);
      if (id == null || data is! Map) continue;
      if (data['own'] case final String link) noteOwnLink(id, link);
      if (!hasOwnCopy(id)) {
        if (trackFromExternalJson(data['copy']) case final copy?) noteOwnCopy(id, copy);
      }
      if (data['up'] case [final String link, final int expires, final int size] when LocalUpload.isLink(link) || ArchiveUpload.isLink(link)) {
        final mine = _uploads[id];
        final now = DateTime.now().millisecondsSinceEpoch;
        final hours = data['hours'], at = data['at'];
        final made = at is int ? at : 0;
        // A newer upload is the one to hand out, but one that runs out doesn't
        // take the place of one that stays.
        final newer = mine != null && link != mine.$1 && made > (_uploadTimes[mine.$1] ?? 0) && (expires == 0 || mine.$2 != 0);
        if (mine == null || (mine.$2 != 0 && mine.$2 < now) || newer || _replaced(id, mine.$3)) {
          noteUpload(id, link, expires: expires == 0 ? null : DateTime.fromMillisecondsSinceEpoch(expires), size: size, hours: hours is int ? hours : null, at: DateTime.fromMillisecondsSinceEpoch(made));
          if (made == 0) _uploadTimes.remove(link);
        }
      }
    }

    for (final (sent, data) in entries('appedit')) {
      final id = local(sent);
      if (id == null) continue;
      if (data == null) {
        _appEdits.remove(id);
        _savedEdits.remove(UserLibrary._fingerprint(id));
      } else if (UserLibrary._readEdit(data) case final edit?) {
        _appEdits[id] = {...edit, 'was': ?(_appEdits[id]?['was'])};
      }
    }

    final albumPictures = <String, List<String>>{};
    for (final (sent, sha) in entries('albumcover')) {
      if (local(sent) case final id?) {
        if (sha is String) {
          (albumPictures[sha] ??= []).add(id);
        } else {
          removeAlbumCover([id]);
        }
      }
    }
    for (final MapEntry(key: sha, value: ids) in albumPictures.entries) {
      later.add(() async {
        if (await picture(sha) case final bytes?) await setAlbumCover(ids, bytes);
      });
    }

    for (final (sent, sha) in entries('cover')) {
      final id = _isNamedCover(sent) ? sent : local(sent);
      if (id == null) continue;
      if (sha is! String) {
        _deleteSongCover(id);
        _covers.remove(id);
      } else {
        later.add(() async {
          if (await picture(sha) case final bytes?) await setCover(id, bytes);
        });
      }
    }

    if (changed.any((key) => key.startsWith('recent:'))) {
      final plays = [
        for (final MapEntry(:key, :value) in after.entries)
          if (key.startsWith('recent:')) value as Map,
      ]..sort((a, b) => (b['at'] as int).compareTo(a['at'] as int));
      final items = <RecentItem>[];
      for (final play in plays) {
        final data = play['item'];
        RecentItem? item;
        if (data is String) {
          final id = local(data);
          final track = id == null ? null : find(id);
          if (track != null) item = RecentItem.song(track);
        } else if (data is Map && data['trackIds'] is List) {
          final ids = [
            for (final one in data['trackIds'] as List)
              ?local(one as String),
          ];
          for (final id in ids) {
            final json = after['track:$id'];
            if (!_tracks.containsKey(id) && json is Map) _historyTracks[id] = Track.fromJson(json.cast());
          }
          item = RecentItem.from(PlayContext.fromJson({...data.cast<String, dynamic>(), 'tracks': ids}));
        } else if (data is Map) {
          item = RecentItem.song(Track.fromJson(data.cast()));
        }
        if (item != null) items.add(item..at = play['at'] as int);
      }
      for (final item in _recent) {
        if (item.track case final t? when t.isLocal && out(t.id) == null) items.add(item);
      }
      items.sort((a, b) => b.at.compareTo(a.at));
      if (items.length > 30) items.removeRange(30, items.length);
      _recent
        ..clear()
        ..addAll(items);
      _saveHistory();
    }

    for (final write in later) {
      await write();
    }

    _prune();
    _changed();
    if (newlyLiked.isNotEmpty) onLiked?.call(newlyLiked);
    for (final t in unliked) {
      onUnliked?.call(t);
    }
    if (wantOffline.isNotEmpty) onWantOffline?.call(wantOffline);
  }

  /// Points remixes that waited for their original at it, once it is here.
  /// [files] are the names sync knows this device's files by.
  void resolveRemixFiles(String? Function(String sent) local, Iterable<String> files) {
    var changed = false;
    // Arion 1.22.0 kept a fingerprint of that name instead: found again too.
    Map<String, String>? prints;
    for (final id in _remixIds) {
      final track = _tracks[id];
      final remix = track?.remix;
      if (remix == null) continue;
      var sent = remix.source.id;
      if (sent.startsWith('local#')) {
        prints ??= {for (final file in files) Remix.fingerprint('file:$file'): 'file:$file'};
        sent = prints[sent] ?? sent;
      }
      if (!sent.startsWith('file:')) continue;
      final next = local(sent) ?? sent;
      if (next == remix.source.id) continue;
      _tracks[id] = track!.copyWith(remix: Remix(remix.source.copyWith(id: next), remix.fx));
      changed = true;
    }
    if (changed) _changed();
  }

  /// Replaces [list] with [ids], leaving the songs that were never sent.
  static void _keepUnsent(List<String> list, List<String> ids, String? Function(String id) out) {
    final next = [...ids];
    for (final (i, id) in list.indexed) {
      if (out(id) == null && !next.contains(id)) next.insert(min(i, next.length), id);
    }
    list
      ..clear()
      ..addAll(next);
  }
}

/// An artist's or genre's picture goes by name, not by a song's id.
bool _isNamedCover(String id) => id.startsWith('artist:') || id.startsWith('genre:');
