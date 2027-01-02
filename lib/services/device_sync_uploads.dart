part of 'device_sync.dart';

/// A file of yours that is only on another device, but that you uploaded, is
/// that very file at its link: it is fetched from there and takes the place of
/// the song that stood in for it. Not so what a search or a page link led to,
/// which may be another copy or cut of the song.
class UploadFetch {
  UploadFetch._(this._s);
  final DeviceSyncService _s;

  /// For tests.
  @visibleForTesting
  http.Client? client;

  final _tried = <String, DateTime>{};
  Future<void>? _running;
  RequestCancellation? _cancellation;
  static const retryAfter = Duration(hours: 1);

  Future<void> run() => _running ??= _run().catchError((Object e) {
    debugPrint('Could not fetch an upload: ${e.runtimeType}');
  }).whenComplete(() => _running = null);

  void stop() => _cancellation?.cancel();

  bool get _offline => _s.settings?.offlineMode ?? false;

  Directory get _staging => Directory(p.join(_s.directory.path, 'upload-fetch'));

  Future<void> _run() async {
    if (_s._disposed || _offline) return;
    final uploads = [
      for (final (:file, :links, :track) in _s.user.standInFiles)
        if (links['up'] case [final String link, final int expires, final int size]
            when file.startsWith('file:') &&
                size > 0 &&
                (LocalUpload.isLink(link) || ArchiveUpload.isLink(link)) &&
                audioExtensions.contains(_extension(link)) &&
                (expires == 0 || expires > _s._now().millisecondsSinceEpoch))
          (id: file.substring(5), link: link, size: size, track: track, song: (links['filetags'] ?? links['song'] ?? links['copy']) as Map?),
    ];
    // What was cut short and has no link any more goes.
    if (uploads.isEmpty) {
      if (await _staging.exists()) await _staging.delete(recursive: true);
      return;
    }
    await _s._list();
    for (final (:id, :link, :size, :track, :song) in uploads) {
      if (_s._disposed || _offline) return;
      // Once had, and deleted since: it stays deleted.
      if (_s._ids!.containsValue(id) || _s._bases.values.any((b) => b.seen.contains(id))) continue;
      // The stand-in's own download already is what is at the link.
      if (_s.user.downloadedPath(track) != null) continue;
      if (_tried[link] case final at? when _s._now().difference(at) < retryAfter) continue;
      if (!(await _s.downloads?.mayFetchNow() ?? true)) return;
      _tried[link] = _s._now();
      try {
        await _fetch(id, link, size, song);
      } catch (e) {
        debugPrint('Could not fetch an upload: ${e.runtimeType}');
      }
    }
  }

  static String _extension(String link) => p.extension(Uri.parse(link).path).toLowerCase();

  Future<void> _fetch(String id, String link, int size, Map? song) async {
    final extension = _extension(link);
    final staging = Directory(p.join(_staging.path, _sha(utf8.encode(link))));
    await staging.create(recursive: true);
    final cancellation = _cancellation = RequestCancellation();
    final watch = _s.downloads?.stopOnMetered(cancellation);
    var done = false;
    try {
      final got = await downloadDirect(ResolvedStream(link), staging, extension.substring(1), cancellation, (_) {}, client: client, maxBytes: size);
      // The size it had when it was uploaded: anything else is another file.
      if (await got.length() != size) {
        done = true;
        return;
      }
      // Into the queue of the copies from other devices: one may just have
      // brought the same file.
      final placing = _s._pulling.then((_) => _place(got, id, _name(song, link, extension)));
      _s._pulling = placing.catchError((Object _) {});
      await placing;
      done = true;
    } finally {
      unawaited(watch?.cancel());
      _cancellation = null;
      // A transfer cut short goes on where it stopped.
      if (done) await staging.delete(recursive: true);
    }
  }

  static String _name(Map? song, String link, String extension) {
    var name = [song?['artist'], song?['title']].whereType<String>().where((s) => s.trim().isNotEmpty && s != 'Unknown artist').join(' - ');
    name = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_').replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
    while (utf8.encode(name).length > 180) {
      name = name.substring(0, name.length - 1);
    }
    if (name.isEmpty) name = p.basenameWithoutExtension(Uri.parse(link).path);
    return '$name$extension';
  }

  Future<void> _place(File got, String id, String name) async {
    await _s._list();
    if (_s._disposed || _s._paths.containsKey(id)) return;
    final folder = _s.incoming();
    await Directory(folder).create(recursive: true);
    // Under a hidden name until it is whole: the folder may be another disk.
    final part = File(p.join(folder, '.arion-${p.basename(got.parent.path)}.part'));
    String? put;
    try {
      await got.copy(part.path);
      put = FileSyncClient.claim(p.join(folder, name));
      await part.rename(put);
    } catch (_) {
      // Neither half a file nor the empty one that held its name.
      if (put != null) File(put).deleteSync();
      if (part.existsSync()) part.deleteSync();
      rethrow;
    }
    // Known to your other devices by the same name, so it isn't copied again.
    _s._ids![put] = id;
    await _s._saveIds();
    for (final MapEntry(key: device, value: base) in _s._bases.entries) {
      if (base.seen.add(id)) await _s._saveBase(device);
    }
    _s._listedRevision = -1;
    await _s.library.scan(_s._roots);
    await _s._list();
    _s._settleStandIns();
    _s.server.soon();
  }
}
