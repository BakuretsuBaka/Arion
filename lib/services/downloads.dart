import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import '../core/request_cancellation.dart';
import '../core/task_slots.dart';
import '../core/track.dart';
import '../sources/resolver.dart';
import 'artwork_cache.dart';
import 'direct_download.dart';
import 'track_metadata.dart';

export '../core/task_slots.dart' show TaskSlots;

class DownloadJob {
  DownloadJob(this.track);
  final Track track;
  double progress = 0;

  /// Waiting for the network or a change to Offline Mode.
  bool waiting = false;
  String? path;
  String? error;
  bool get done => path != null;
  bool _retryOnConnection = false;
}

class DownloadService extends ChangeNotifier {
  DownloadService(
    this.resolver, {
    this.artwork,
    this.downloadedPath,
    this.journal,
  });
  final StreamResolver resolver;
  final ArtworkCache? artwork;
  final String? Function(Track)? downloadedPath;
  final Directory? journal;
  final _pending = <String, (Track, String)>{};
  final _recoveryQueue = <String, (Track, String)>{};
  int _recoveryWorkers = 0;
  bool Function(Track)? shouldRecoverMissing;
  final _active = <String, RequestCancellation>{};
  StreamSubscription<List<ConnectivityResult>>? _connectivity;
  bool _disposed = false;
  bool _connected = true;
  static const stagingFolder = '.arion-downloads';

  final Map<String, DownloadJob> jobs = {};

  /// Android: only download over Wi-Fi (or a cable); wait otherwise.
  bool wifiOnly = false;
  bool _offline = false;
  bool get offline => _offline;
  set offline(bool value) {
    if (_offline == value) return;
    _offline = value;
    if (value) {
      for (final cancellation in _active.values) {
        cancellation.cancel();
      }
    } else {
      _resumeWaiting();
      _pumpMissingDownloads();
    }
  }

  bool _unmetered(List<ConnectivityResult> results) =>
      results.contains(ConnectivityResult.wifi) ||
      results.contains(ConnectivityResult.ethernet);

  Future<void> _waitForWifi(
    DownloadJob job,
    RequestCancellation cancellation,
  ) async {
    if (!wifiOnly || !Platform.isAndroid) return;
    final connectivity = Connectivity();
    if (_unmetered(await connectivity.checkConnectivity()) ||
        cancellation.isCancelled) {
      return;
    }
    job.waiting = true;
    _notify();
    final ready = Completer<void>();
    final changes = connectivity.onConnectivityChanged.listen(
      (results) {
        if (_unmetered(results) && !ready.isCompleted) ready.complete();
      },
      onError: (Object error, StackTrace stack) {
        if (!ready.isCompleted) ready.completeError(error, stack);
      },
    );
    try {
      await Future.any([ready.future, cancellation.signal]);
    } finally {
      await changes.cancel();
      job.waiting = false;
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Called with the folder after each finished download (to refresh the library).
  VoidCallback? onCompleted;

  /// Called with the track and the saved file path.
  void Function(Track track, String path)? onDownloaded;

  DownloadJob? jobFor(Track t) => jobs[t.id];

  void forget(Track t) {
    final job = jobs[t.id];
    // Keep an active job registered so liking the song again reuses it.
    if (job != null && (job.done || job.error != null)) {
      jobs.remove(t.id);
      notifyListeners();
    }
  }

  /// yt-dlp downloads are separate processes; run a few at a time.
  /// A short pause after each one before the next starts, so a big batch
  /// (importing a library with downloads on) trickles instead of hammering
  /// the sources.
  final _ytdlpSlots = TaskSlots(3, gap: const Duration(seconds: 1));

  /// Direct downloads, a few at a time too (an offline album or playlist
  /// queues every song at once).
  final _httpSlots = TaskSlots(4, gap: const Duration(milliseconds: 400));

  /// Keep one filename index per active download folder. Only final files
  /// need friendly names; partials use a stable, private track directory.
  final _nameSlots = TaskSlots(1);
  final _takenNames = <String, Set<String>>{};

  Future<File> _place(File staged, String folder, Track track, File? record) =>
      _nameSlots.run(() async {
        var taken = _takenNames[folder];
        if (taken == null) {
          taken = {
            await for (final entity in Directory(folder).list())
              if (entity is File)
                _nameKey(p.basenameWithoutExtension(entity.path)),
          };
          _takenNames[folder] = taken;
        }
        final title = _safe('${track.artist} - ${track.title}');
        final extension = p.extension(staged.path);
        var name = title;
        for (var n = 2; ; n++) {
          final destination = File(p.join(folder, '$name$extension'));
          if (!taken.contains(_nameKey(name)) && !await destination.exists()) {
            await _writeRecord(
              record,
              track,
              folder,
              completedPath: destination.path,
            );
            await staged.rename(destination.path);
            taken.add(_nameKey(name));
            return destination;
          }
          name = '$title ($n)';
        }
      });

  static String _nameKey(String name) =>
      Platform.isWindows || Platform.isMacOS ? name.toLowerCase() : name;

  static String _safe(String value) =>
      value.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();

  static String _key(String id) => sha256.convert(utf8.encode(id)).toString();

  File? _record(Track track) => journal == null
      ? null
      : File(p.join(journal!.path, '${_key(track.id)}.json'));

  Future<void> _writeRecord(
    File? file,
    Track track,
    String folder, {
    String? completedPath,
  }) async {
    if (file == null) return;
    await file.parent.create(recursive: true);
    final part = File('${file.path}.tmp');
    await part.writeAsString(
      jsonEncode({
        'track': track.toJson(),
        'folder': folder,
        'completedPath': ?completedPath,
      }),
      flush: true,
    );
    await part.rename(file.path);
  }

  /// Reopen unfinished jobs once callbacks and the user's library are ready.
  Future<void> restore() async {
    if (_disposed) return;
    _connectivity ??= Connectivity().onConnectivityChanged.listen((results) {
      final connected = results.any(
        (value) => value != ConnectivityResult.none,
      );
      if (connected && !_connected) _resumeWaiting(networkRecovered: true);
      _connected = connected;
    }, onError: (Object _) {});
    final directory = journal;
    if (directory == null || !await directory.exists()) return;
    await for (final entry in directory.list()) {
      if (_disposed) return;
      if (entry is! File || p.extension(entry.path) != '.json') continue;
      try {
        final data = jsonDecode(await entry.readAsString()) as Map;
        final track = Track.fromJson((data['track'] as Map).cast());
        final folder = data['folder'] as String;
        if (!track.isDownloadable || jobs.containsKey(track.id)) continue;
        if (shouldRestore?.call(track) == false &&
            data['completedPath'] == null) {
          await entry.delete();
          continue;
        }
        if (downloadedPath?.call(track) != null) {
          await entry.delete();
          continue;
        }
        final path = data['completedPath'] as String?;
        if (path != null &&
            p.equals(p.dirname(path), folder) &&
            await File(path).exists()) {
          await indexArtwork?.call(path);
          final job = jobs[track.id] = DownloadJob(track);
          await _finish(job, path, entry);
          continue;
        }
        final job = jobs[track.id] = DownloadJob(track)..waiting = offline;
        _pending[track.id] = (track, folder);
        if (!offline) unawaited(_run(job, folder));
      } on Exception catch (error) {
        debugPrint('Could not restore a download: ${error.runtimeType}');
      } on TypeError {
        // Ignore an invalid journal record.
      }
    }
    _notify();
  }

  /// Rebuild jobs missing from the journal, including batches created by
  /// versions that only saved completed downloads.
  void recoverMissing(Iterable<Track> tracks, String folder) {
    if (_disposed) return;
    for (final track in tracks) {
      if (!jobs.containsKey(track.id)) {
        _recoveryQueue[track.id] = (track, folder);
      }
    }
    _pumpMissingDownloads();
  }

  void _pumpMissingDownloads() {
    while (!offline &&
        !_disposed &&
        _recoveryWorkers < 4 &&
        _recoveryQueue.isNotEmpty) {
      final id = _recoveryQueue.keys.first;
      final (track, folder) = _recoveryQueue.remove(id)!;
      if (jobs.containsKey(id) || shouldRecoverMissing?.call(track) == false) {
        continue;
      }
      _recoveryWorkers++;
      unawaited(
        download(track, folder).whenComplete(() {
          _recoveryWorkers--;
          _pumpMissingDownloads();
        }),
      );
    }
  }

  void _resumeWaiting({bool networkRecovered = false}) {
    if (offline || _disposed) return;
    for (final (track, folder) in _pending.values.toList()) {
      final job = jobs[track.id]!;
      if (job.waiting || (networkRecovered && job._retryOnConnection)) {
        unawaited(_run(job, folder));
      }
    }
  }

  Future<void> download(Track track, String folder) async {
    if (_disposed ||
        offline ||
        !track.isDownloadable ||
        downloadedPath?.call(track) != null ||
        _active.containsKey(track.id)) {
      return;
    }
    final existing = jobs[track.id];
    if (existing?.done == true && await File(existing!.path!).exists()) return;
    if (_active.containsKey(track.id)) return;
    final job = jobs[track.id] = DownloadJob(track);
    final previous = _pending[track.id];
    await _run(job, previous?.$2 ?? p.normalize(p.absolute(folder)));
  }

  Future<void> _run(DownloadJob job, String folder) async {
    final track = job.track;
    if (offline || _disposed || _active.containsKey(track.id)) return;
    final cancellation = _active[track.id] = RequestCancellation();
    _pending[track.id] = (track, folder);
    job
      ..error = null
      ..waiting = false
      .._retryOnConnection = false;
    _notify();
    final record = _record(track);
    var paused = false;
    try {
      await _writeRecord(record, track, folder);
      if (Platform.isAndroid && await Permission.storage.isDenied) {
        await Permission.storage.request();
      }
      final staging = Directory(p.join(folder, stagingFolder, _key(track.id)));
      await staging.create(recursive: true);
      await _waitForWifi(job, cancellation);
      final isYtDlp = StreamResolver.usesYtDlp(track);
      final slots = isYtDlp ? _ytdlpSlots : _httpSlots;
      final staged = await slots.run(() async {
        for (var attempt = 0; ; attempt++) {
          if (cancellation.isCancelled) {
            throw const SocketException('Download paused');
          }
          try {
            return await cancellation.run(
              () => isYtDlp
                  ? _fetchYtDlp(track, staging)
                  : _fetch(track, staging, job, cancellation),
            );
          } catch (error) {
            if (cancellation.isCancelled ||
                attempt >= 2 ||
                !_retryable(error)) {
              rethrow;
            }
            await Future.any([
              Future<void>.delayed(
                Duration(milliseconds: 500 * (1 << attempt)),
              ),
              cancellation.signal,
            ]);
          }
        }
      });
      if (cancellation.isCancelled) {
        throw const SocketException('Download paused');
      }
      final file = await _place(staged, folder, track, record);
      await _saveCover(track, file.path);
      try {
        await indexArtwork?.call(file.path);
      } catch (_) {
        // A cover is optional once the audio file is complete.
      }
      await _finish(job, file.path, record);
      try {
        await staging.delete(recursive: true);
      } on FileSystemException {
        // The completed song has already been moved out of staging.
      }
    } catch (error) {
      paused = cancellation.isCancelled;
      if (!paused) {
        job.error = '$error';
        job._retryOnConnection = _retryable(error);
      }
    } finally {
      _active.remove(track.id);
      job.waiting = paused;
      _notify();
      if (paused && !offline && !_disposed) unawaited(_run(job, folder));
    }
  }

  Future<void> _finish(DownloadJob job, String path, File? record) async {
    job
      ..progress = 1
      ..path = path;
    _pending.remove(job.track.id);
    onDownloaded?.call(job.track, path);
    onCompleted?.call();
    // The app can flush the library's write before dropping its recovery record.
    await onRecorded?.call();
    if (record != null && await record.exists()) await record.delete();
  }

  Future<void> Function()? onRecorded;
  Future<void> Function(String path)? indexArtwork;
  bool Function(Track track)? shouldRestore;

  static bool _retryable(Object error) => switch (error) {
    DownloadHttpException error => error.retryable,
    SocketException() ||
    TimeoutException() ||
    http.ClientException() ||
    HttpException() => true,
    _ => false,
  };

  Future<File> _fetchYtDlp(Track track, Directory staging) async => File(
    await resolver.ytdlp.download(
      track.uri!.substring(StreamResolver.ytdlpScheme.length),
      staging.path,
      'audio',
    ),
  );

  Future<void> _saveCover(Track track, String path) async {
    try {
      final cache = artwork;
      if (track.origin == TrackOrigin.archive) {
        await cache?.cacheArchiveCover(track, localPath: path);
        if (cache?.archivePathFor(track) != null) return;
      }
      await cache?.cache(track.artUrl);
      if (!TrackMetadata.supports(path)) return;
      final cached = cache?.pathFor(track.artUrl);
      final bytes =
          track.artBytes ??
          (cached == null ? null : await File(cached).readAsBytes());
      if (bytes != null) await TrackMetadata.embedCover(path, bytes);
    } catch (_) {
      // A cover that can't be embedded stays in the cache. The audio is ready.
    }
  }

  Future<File> _fetch(
    Track track,
    Directory staging,
    DownloadJob job,
    RequestCancellation cancellation,
  ) async {
    final resolved = await resolver.resolve(track);
    final candidate =
        track.downloadExtension ??
        p.extension(Uri.parse(resolved.url).path).replaceFirst('.', '');
    final extension = RegExp(r'^[a-zA-Z0-9]{1,8}$').hasMatch(candidate)
        ? candidate
        : 'm4a';
    return downloadDirect(resolved, staging, extension, cancellation, (value) {
      job.progress = value;
      _notify();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _connectivity?.cancel();
    for (final cancellation in _active.values) {
      cancellation.cancel();
    }
    super.dispose();
  }
}
