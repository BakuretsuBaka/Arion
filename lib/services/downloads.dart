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
import '../sources/listenfree.dart';
import '../sources/resolver.dart';
import 'explicit_first.dart';
import 'flac_first.dart';
import 'genre_lookup.dart';
import 'artwork_cache.dart';
import 'direct_download.dart';
import 'mp4_defragment.dart';
import 'non_music_skips.dart';
import 'song_details.dart';
import 'square_cover.dart';
import 'track_metadata.dart';
import 'ytdlp.dart' show YtDlpException;
import '../core/errors.dart';
import 'snapshot_writer.dart';

export '../core/task_slots.dart' show TaskSlots;


/// Whether files can be saved in [folder]: Android lets you pick ones Arion
/// may not write to.
Future<bool> canWriteTo(String folder) async {
  final file = File(p.join(folder, '.arion-${DateTime.now().microsecondsSinceEpoch}.tmp'));
  try {
    await file.writeAsString('a', flush: true);
    await file.delete();
    return true;
  } on FileSystemException {
    return false;
  }
}

class DownloadJob {
  DownloadJob(this.track);
  final Track track;

  /// 0…1; listened to by the one row showing this song, so progress ticks
  /// don't rebuild every visible row (see [DownloadService] notifications).
  final progressListenable = ValueNotifier<double>(0);
  double get progress => progressListenable.value;
  set progress(double value) => progressListenable.value = value;

  /// Waiting for the network or a change to Offline Mode.
  bool waiting = false;
  String? path;
  String? error;
  bool get done => path != null;
  int _deferredAttempts = 0;
  bool retryScheduled = false;

  /// Given up on beyond this many bytes; null without a limit.
  int? maxBytes;
}

class DownloadService extends ChangeNotifier {
  static bool _askedStorage = false;

  DownloadService(
    this.resolver, {
    this.artwork,
    this.downloadedPath,
    this.journal,
    this.retryDelay = const Duration(seconds: 30),
  });
  final StreamResolver resolver;
  final ArtworkCache? artwork;
  final String? Function(Track)? downloadedPath;
  final Directory? journal;
  final Duration retryDelay;
  final _retryAt = <String, DateTime>{};
  Timer? _retryTimer;
  DateTime? _retryWakeAt;
  final _pending = <String, (Track, String)>{};
  final _recoveryQueue = <String, (Track, String)>{};
  int _recoveryWorkers = 0;
  bool Function(Track)? shouldRecoverMissing;
  final _active = <String, RequestCancellation>{};
  StreamSubscription<List<ConnectivityResult>>? _connectivity;
  bool _disposed = false;
  bool _connected = true;
  static const _maxDeferredAttempts = 4;
  static const stagingFolder = '.arion-downloads';

  final Map<String, DownloadJob> jobs = {};

  /// Mobile networks, and "only over Wi-Fi", are a phone's.
  @visibleForTesting
  bool onPhone = Platform.isAndroid || Platform.isIOS;

  /// A phone: only download over Wi-Fi (or a cable); wait otherwise.
  bool _wifiOnly = false;
  bool get wifiOnly => _wifiOnly;
  set wifiOnly(bool value) {
    if (_wifiOnly == value) return;
    _wifiOnly = value;
    if (value) {
      unawaited(_stopIfMetered());
      return;
    }
    // Those waiting for Wi-Fi no longer have to.
    final waiting = _anyNetwork;
    _anyNetwork = Completer<void>();
    waiting.complete();
  }

  /// The same for the songs loaded ahead alone, see [fetchAhead].
  bool _aheadWifiOnly = false;
  bool get aheadWifiOnly => _aheadWifiOnly;
  set aheadWifiOnly(bool value) {
    if (_aheadWifiOnly == value) return;
    _aheadWifiOnly = value;
    if (value) unawaited(_stopIfMetered());
  }

  var _anyNetwork = Completer<void>();
  bool _offline = false;
  bool get offline => _offline;
  set offline(bool value) {
    if (_offline == value) return;
    _offline = value;
    if (value) {
      for (final cancellation in [..._active.values, ..._ahead]) {
        cancellation.cancel();
      }
    } else {
      _resumeWaiting();
      _pumpMissingDownloads();
    }
    _scheduleRetries();
  }

  bool _unmetered(List<ConnectivityResult> results) =>
      results.contains(ConnectivityResult.wifi) ||
      results.contains(ConnectivityResult.ethernet);

  /// False when "Download on Wi-Fi only" says not to use this network.
  Future<bool> mayFetchNow() async =>
      !wifiOnly || !onPhone || _unmetered(await Connectivity().checkConnectivity());

  /// The same for loading ahead, which has a switch of its own.
  Future<bool> mayFetchAhead() async =>
      !(wifiOnly || aheadWifiOnly) || !onPhone || _unmetered(await Connectivity().checkConnectivity());

  /// [track]'s audio as a file in [folder], fetched the way a download is but
  /// kept out of the library: for the player to have the next song ready.
  Future<File> fetchAhead(Track track, Directory folder, RequestCancellation cancellation) async {
    _ahead.add(cancellation);
    final network = _stopOnMetered(cancellation, ahead: true);
    try {
      // Asked again now that changes are heard: the network may have changed
      // between the first look and the listening.
      if (offline || !await mayFetchAhead()) {
        cancellation.cancel();
        throw const SocketException('Download paused');
      }
      final job = DownloadJob(track)..maxBytes = track.duration == null ? unknownLengthLimit : null;
      return await _fetchWithRetries(track, folder, job, cancellation);
    } finally {
      unawaited(network?.cancel());
      _ahead.remove(cancellation);
    }
  }

  final _ahead = <RequestCancellation>{};

  /// The most fetched ahead of a song of unknown length, which may be hours
  /// long: enough for twenty minutes of MP3.
  static const unknownLengthLimit = 50 * 1000 * 1000;

  /// [_stopOnMetered], for transfers that aren't downloads of a song.
  StreamSubscription<List<ConnectivityResult>>? stopOnMetered(RequestCancellation cancellation) => _stopOnMetered(cancellation);

  /// Wi-Fi can drop halfway: stops [cancellation] then, where only Wi-Fi may
  /// be used.
  StreamSubscription<List<ConnectivityResult>>? _stopOnMetered(RequestCancellation cancellation, {bool ahead = false}) => !onPhone
      ? null
      : Connectivity().onConnectivityChanged.listen(
          (results) {
            if ((wifiOnly || (ahead && aheadWifiOnly)) && !_unmetered(results)) cancellation.cancel();
          },
          onError: (Object _) {},
        );

  /// "Wi-Fi only" switched on away from Wi-Fi: what is under way stops.
  Future<void> _stopIfMetered() async {
    try {
      if (await mayFetchAhead()) return;
    } catch (_) {
      return;
    }
    for (final cancellation in [if (wifiOnly) ..._active.values, ..._ahead]) {
      cancellation.cancel();
    }
  }

  Future<void> _waitForWifi(
    DownloadJob job,
    RequestCancellation cancellation,
  ) async {
    if (!wifiOnly || !onPhone) return;
    final allowed = _anyNetwork.future;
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
      await Future.any([ready.future, allowed, cancellation.signal]);
    } finally {
      await changes.cancel();
      job.waiting = false;
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// A paired device's download of the song, fetched into [staging]; null when
  /// none that answers has it. With [flacOnly], only a lossless one. The song
  /// is saved as its own, the same as from its source.
  Future<File?> Function(Track track, Directory staging, bool Function() cancelled, bool flacOnly)? fromPaired;

  /// Called with the track and the saved file path.
  void Function(Track track, String path)? onDownloaded;

  /// Fills in a song's album and cover before it is saved. Never throws.
  Future<Track> Function(Track track)? completeDetails;

  DownloadJob? jobFor(Track t) => jobs[t.id];

  void forget(Track t) {
    final job = jobs[t.id];
    // Keep an active job registered so liking the song again reuses it.
    if (job != null && (job.done || job.error != null)) {
      if (!job.done && shouldRestore?.call(t) == true) return;
      jobs.remove(t.id);
      _pending.remove(t.id);
      _retryAt.remove(t.id);
      _scheduleRetries();
      _notify();
    }
  }

  /// Drops failed and queued downloads of songs no longer wanted offline,
  /// e.g. of a playlist that isn't marked for download any more.
  void forgetUnwanted() {
    final gone = [
      for (final job in jobs.values)
        if (!job.done && !_active.containsKey(job.track.id) && shouldRestore?.call(job.track) == false) job.track.id,
    ];
    if (gone.isEmpty) return;
    for (final id in gone) {
      jobs.remove(id);
      _pending.remove(id);
      _retryAt.remove(id);
    }
    _scheduleRetries();
    _notify();
  }

  /// However many songs are queued, only this many are worked on at once:
  /// each holds files and connections open, and iOS and macOS allow an app 256.
  final _jobSlots = TaskSlots(8);
  final _recordSlots = TaskSlots(8);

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
        final title = fitName(_safe('${track.rawArtist} - ${track.rawTitle}'));
        var taken = _takenNames[folder];
        // A name that looks taken may belong to a file since deleted: look again.
        if (taken == null || taken.contains(_nameKey(title))) {
          taken = {
            await for (final entity in Directory(folder).list())
              if (entity is File)
                _nameKey(p.basenameWithoutExtension(entity.path)),
          };
          _takenNames[folder] = taken;
        }
        // JioSaavn's audio-only .mp4 is what players know as .m4a.
        var extension = p.extension(staged.path);
        if (track.origin == TrackOrigin.saavn && extension == '.mp4') extension = '.m4a';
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

  /// A file name is at most 255 bytes: this leaves room for the extension and
  /// a " (2)", and cuts between letters, not in the middle of one. The full
  /// title stays in the file's tags.
  static String fitName(String name, {int bytes = 200}) {
    if (utf8.encode(name).length <= bytes) return name;
    var used = 0;
    final out = StringBuffer();
    for (final rune in name.runes) {
      final size = utf8.encode(String.fromCharCode(rune)).length;
      if (used + size > bytes) break;
      used += size;
      out.writeCharCode(rune);
    }
    return out.toString().trim();
  }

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

  /// What was fetched so far of a song that isn't wanted any more.
  static Future<void> _dropParts(String folder, Track track) async {
    try {
      final parts = Directory(p.join(folder, stagingFolder, _key(track.id)));
      if (await parts.exists()) await parts.delete(recursive: true);
    } on FileSystemException {
      // In use or gone already.
    }
  }

  /// Reopen unfinished jobs once callbacks and the user's library are ready.
  Future<void> restore() async {
    if (_disposed) return;
    _connectivity ??= Connectivity().onConnectivityChanged.listen((results) {
      final connected = results.any(
        (value) => value != ConnectivityResult.none,
      );
      final recovered = connected && !_connected;
      _connected = connected;
      if (recovered) {
        final now = DateTime.now();
        _retryAt.updateAll((_, _) => now);
      }
      _scheduleRetries();
    }, onError: (Object _) {});
    final directory = journal;
    if (directory == null || !await directory.exists()) return;
    await for (final entry in directory.list()) {
      if (_disposed) return;
      if (entry is! File || p.extension(entry.path) != '.json') continue;
      try {
        final data = jsonDecode(savedText(await entry.readAsString())) as Map;
        final track = Track.fromJson((data['track'] as Map).cast());
        final folder = data['folder'] as String;
        if (!track.isDownloadable || jobs.containsKey(track.id)) continue;
        if (shouldRestore?.call(track) == false &&
            data['completedPath'] == null) {
          await entry.delete();
          await _dropParts(folder, track);
          continue;
        }
        if (downloadedPath?.call(track) != null || shareCopy?.call(track) == true) {
          await entry.delete();
          if (data['completedPath'] == null) await _dropParts(folder, track);
          continue;
        }
        final path = data['completedPath'] as String?;
        if (path != null &&
            p.isWithin(folder, path) &&
            await File(path).exists()) {
          await indexArtwork?.call(path);
          final job = jobs[track.id] = DownloadJob(track);
          await _finish(job, job.track, path, entry);
          continue;
        }
        final job = jobs[track.id] = DownloadJob(track);
        _pending[track.id] = (track, folder);
        // A new launch is a new try, also for one that failed for good.
        if (offline) {
          job.waiting = true;
        } else {
          unawaited(_run(job, folder));
        }
      } on Exception catch (error) {
        debugPrint('Could not restore a download: ${error.runtimeType}');
      } on TypeError {
        // Ignore an invalid journal record.
      }
    }
    _scheduleRetries();
    _notify();
  }

  /// Rebuild jobs missing from the journal, including batches created by
  /// versions that only saved completed downloads.
  void recoverMissing(Iterable<Track> tracks, String folder) {
    if (_disposed) return;
    for (final track in tracks) {
      if (_needsRecoveryJob(track)) {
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
      if (!_needsRecoveryJob(track) || shouldRecoverMissing?.call(track) == false) {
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

  bool _needsRecoveryJob(Track track) {
    final job = jobs[track.id];
    return job == null || (job.done && downloadedPath != null &&
        downloadedPath!(track) == null);
  }

  void _resumeWaiting() {
    if (offline || _disposed) return;
    for (final (track, folder) in _pending.values.toList()) {
      final job = jobs[track.id];
      if (job != null && job.waiting) {
        unawaited(_run(job, folder));
      }
    }
  }

  void _scheduleRetries() {
    if (_disposed ||
        offline ||
        !_connected ||
        _retryAt.isEmpty ||
        _active.length >= 4) {
      _retryTimer?.cancel();
      _retryTimer = null;
      _retryWakeAt = null;
      return;
    }
    final earliest = _retryAt.values.reduce((a, b) => a.isBefore(b) ? a : b);
    if (_retryTimer != null && _retryWakeAt == earliest) return;
    _retryTimer?.cancel();
    _retryWakeAt = earliest;
    final delay = earliest.difference(DateTime.now());
    _retryTimer = Timer(delay.isNegative ? Duration.zero : delay, () {
      _retryTimer = null;
      _retryWakeAt = null;
      final now = DateTime.now();
      for (final entry in _retryAt.entries.toList()) {
        final id = entry.key;
        if (_active.length >= 4) break;
        if (entry.value.isAfter(now)) continue;
        final job = jobs[id];
        final pending = _pending[id];
        if (job == null ||
            pending == null ||
            shouldRestore?.call(job.track) == false) {
          _retryAt.remove(id);
          if (job != null) job.retryScheduled = false;
          continue;
        }
        unawaited(_run(job, pending.$2));
      }
      _scheduleRetries();
    });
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
    if (existing?.done == true && downloadedPath == null &&
        await File(existing!.path!).exists()) {
      return;
    }
    // Another copy of the song is on disk or on its way: one file does for both.
    if (shareCopy?.call(track) == true) return;
    if (_active.keys.any((id) => jobs[id] != null && sameSong?.call(jobs[id]!.track, track) == true)) return;
    if (_active.containsKey(track.id)) return;
    final job = jobs[track.id] = DownloadJob(track);
    final previous = _pending[track.id];
    await _run(job, previous?.$2 ?? p.normalize(p.absolute(folder)));
  }

  /// Songs whose download didn't work out.
  List<Track> get failed => [
    for (final job in jobs.values)
      // One another copy of the song has since served isn't missing.
      if (job.error != null && !job.done && !_active.containsKey(job.track.id) && downloadedPath?.call(job.track) == null) job.track,
  ];

  /// Completes a failed download with a file got some other way (from your
  /// other device). [fetch] writes it into the folder it's given, and stops
  /// once the cancellation says so. The file is finished and tagged like any
  /// download.
  Future<bool> accept(Track track, String folder,
      Future<File?> Function(Directory staging, RequestCancellation cancellation) fetch) async {
    final job = jobs[track.id];
    if (_disposed || offline || job == null || job.done || _active.containsKey(track.id)) return false;
    // A file that is already here does: nothing is fetched beside it.
    if (downloadedPath?.call(track) != null || shareCopy?.call(track) == true) {
      jobs.remove(track.id);
      _retryAt.remove(track.id);
      _pending.remove(track.id);
      _notify();
      final record = _record(track);
      if (record != null) {
        await _recordSlots.run(() async {
          if (await record.exists()) await record.delete();
        });
      }
      return false;
    }
    final cancellation = _active[track.id] = RequestCancellation();
    final target = _pending[track.id]?.$2 ?? p.normalize(p.absolute(folder));
    // While the other device's copy comes; back if it doesn't work out.
    final retry = _retryAt.remove(track.id);
    // "Wi-Fi only" holds for what comes from your other device too.
    final network = _stopOnMetered(cancellation);
    try {
      if (!await mayFetchNow()) return false;
      final staging = Directory(p.join(target, stagingFolder, _key(track.id)));
      await staging.create(recursive: true);
      var staged = await fetch(staging, cancellation);
      if (staged == null || cancellation.isCancelled) return false;
      final full = await (completeDetails?.call(track) ?? Future.value(track));
      staged = File(await finishAudioFile(staged.path));
      await tagFile(full, staged.path);
      if (cancellation.isCancelled) return false;
      final file = await _place(staged, target, full, _record(track));
      try {
        await indexArtwork?.call(file.path);
      } catch (_) {
        // A cover is optional.
      }
      job
        ..error = null
        ..waiting = false
        ..retryScheduled = false;
      await _finish(job, full, file.path, _record(track));
      try {
        await staging.delete(recursive: true);
      } on FileSystemException {
        // The song has already been moved out.
      }
      return true;
    } finally {
      unawaited(network?.cancel());
      _active.remove(track.id);
      if (!job.done && job.error != null && retry != null) {
        _retryAt[track.id] = retry;
        _scheduleRetries();
      }
      _notify();
    }
  }

  /// Whether a download of [Track] is only for remixes made from it: their
  /// cuts fit its own recording, not another version you otherwise prefer.
  bool Function(Track track)? exactOnly;

  /// Whether remixes are made from [Track]: a stand-in for it, when its own
  /// source fails for good, then has to be as long as it.
  bool Function(Track track)? hasRemix;

  /// Fetches [track] into [staging] for a one-off copy: nothing is added to
  /// the library or the download list. The caller moves the file and removes
  /// [staging]. With [exact], that recording, whatever version you prefer.
  /// [background]: nobody is waiting here, so it also keeps to "Wi-Fi only".
  Future<File> fetchCopy(Track track, Directory staging, {bool exact = false, bool background = false}) async {
    if (offline || !track.isDownloadable) {
      throw const SocketException('This song can’t be downloaded right now');
    }
    await staging.create(recursive: true);
    final cancellation = RequestCancellation();
    final job = DownloadJob(track);
    // So that Offline Mode stops it too.
    _ahead.add(cancellation);
    final network = background ? _stopOnMetered(cancellation) : null;
    try {
      if (background && !await mayFetchNow()) cancellation.cancel();
      return await _fetchWithRetries(track, staging, job, cancellation, exact: exact);
    } catch (error) {
      if (error is FileSystemException) rethrow;
      final replacement = await _fetchElsewhere(track, staging, job, cancellation, exact: exact);
      if (replacement == null) rethrow;
      return replacement;
    } finally {
      cancellation.cancel();
      _ahead.remove(cancellation);
      unawaited(network?.cancel());
    }
  }

  Future<void> _run(DownloadJob job, String folder) async {
    final track = job.track;
    if (offline || _disposed || _active.containsKey(track.id)) return;
    final cancellation = _active[track.id] = RequestCancellation();
    _pending[track.id] = (track, folder);
    _retryAt.remove(track.id);
    job
      ..error = null
      ..waiting = false
      ..retryScheduled = false;
    _notify();
    final record = _record(track);
    var paused = false;
    var unwanted = false;
    try {
      await _recordSlots.run(() => _writeRecord(record, track, folder));
      // Ask once per run: on Android 13+ this permission no longer exists and
      // always reads as denied, so asking before every download did nothing.
      if (Platform.isAndroid && !_askedStorage) {
        _askedStorage = true;
        if (await Permission.storage.isDenied) await Permission.storage.request();
      }
      await _waitForWifi(job, cancellation);
      unwanted = !await _jobSlots.run(() => _transfer(job, folder, record, cancellation));
    } catch (error) {
      paused = cancellation.isCancelled;
      if (!paused) {
        job.error = friendlyError(error);
        if (!job.done) {
          // The journal keeps the song, so the next launch tries it again.
          if (_triesLater(job, error)) {
            final delay = retryDelay * (1 << (2 * job._deferredAttempts++));
            _retryAt[track.id] = DateTime.now().add(delay);
            job.retryScheduled = true;
          }
        }
      }
    } finally {
      _active.remove(track.id);
      job.waiting = paused;
      // Unmarked while it was still being tried: no failure to show for it.
      if (job.error != null && shouldRestore?.call(track) == false) forget(track);
      if (unwanted) {
        jobs.remove(track.id);
        _pending.remove(track.id);
      }
      _notify();
      if (paused && !offline && !_disposed) unawaited(_run(job, folder));
      _scheduleRetries();
    }
  }

  /// Fetches and saves [job]'s song. False when it stopped being wanted while
  /// it waited for its turn.
  Future<bool> _transfer(DownloadJob job, String folder, File? record, RequestCancellation cancellation) async {
    final track = job.track;
    if (cancellation.isCancelled) throw const SocketException('Download paused');
    // Nor when another copy has served it since it was asked for.
    if (shouldRestore?.call(track) == false || downloadedPath?.call(track) != null || shareCopy?.call(track) == true) {
      if (record != null && await record.exists()) await record.delete();
      await _dropParts(folder, track);
      return false;
    }
    StreamSubscription<List<ConnectivityResult>>? network;
    try {
      final staging = Directory(p.join(folder, stagingFolder, _key(track.id)));
      await staging.create(recursive: true);
      // Stopped if Wi-Fi drops, and goes on when it is back.
      network = _stopOnMetered(cancellation);
      // The network may have changed before that was listening.
      if (!await mayFetchNow()) {
        cancellation.cancel();
        throw const SocketException('Download paused');
      }
      // Looked up while the audio downloads.
      final details = completeDetails?.call(track) ?? Future.value(track);
      final exact = exactOnly?.call(track) ?? false;
      // Your own network first: quicker, and nothing is asked of the source.
      // Not where this very recording is needed.
      // Nor where the version you prefer is elsewhere.
      final borrowed = exact || (hasRemix?.call(track) ?? false) || cancellation.isCancelled || await _hasPreferred(track, cancellation)
          ? null
          : await fromPaired?.call(track, staging, () => cancellation.isCancelled, flac?.wants(track) ?? false);
      File staged;
      try {
        staged = borrowed ?? await _fetchWithRetries(track, staging, job, cancellation, exact: exact);
      } catch (error) {
        // Not for a full disk, nor while it may still work out on its own.
        if (cancellation.isCancelled ||
            error is FileSystemException ||
            _triesLater(job, error)) {
          rethrow;
        }
        final replacement = await _fetchElsewhere(track, staging, job, cancellation, exact: exact || (hasRemix?.call(track) ?? false));
        if (replacement == null) rethrow;
        staged = replacement;
      }
      if (cancellation.isCancelled) {
        throw const SocketException('Download paused');
      }
      // Tagged while still in the staging folder, so a complete file appears.
      final full = await details;
      // Streamed audio arrives in pieces; save it as an ordinary file.
      // A video saved from a link keeps only its sound, as the .m4a it now is.
      staged = File(await finishAudioFile(staged.path));
      await tagFile(full, staged.path);
      final file = await _place(staged, folder, full, record);
      try {
        await indexArtwork?.call(file.path);
      } catch (_) {
        // A cover is optional once the audio file is complete.
      }
      await _finish(job, full, file.path, record);
      try {
        await staging.delete(recursive: true);
      } on FileSystemException {
        // The completed song has already been moved out of staging.
      }
      return true;
    } finally {
      unawaited(network?.cancel());
    }
  }

  Future<bool> _hasPreferred(Track track, RequestCancellation cancellation) async =>
      fromPaired != null && await explicit?.find(track, cancellation) != null;

  /// One source's audio, asking again twice after a passing error.
  Future<File> _fetchWithRetries(Track source, Directory staging, DownloadJob job, RequestCancellation cancellation, {bool exact = false}) async {
    final uncensored = exact ? null : await explicit?.find(source, cancellation);
    if (uncensored != null) {
      try {
        // Its own folder: a half file of one version isn't finished with the other.
        return await _fetchWithRetries(uncensored, await Directory(p.join(staging.path, 'explicit')).create(recursive: true), job, cancellation);
      } catch (_) {
        if (cancellation.isCancelled) rethrow;
        explicit?.failed(source.id);
        job.progress = 0;
      }
    }
    final isYtDlp = StreamResolver.usesYtDlp(source);
    final slots = isYtDlp ? _ytdlpSlots : _httpSlots;
    return slots.run(() async {
      for (var attempt = 0; ; attempt++) {
        if (cancellation.isCancelled) {
          throw const SocketException('Download paused');
        }
        try {
          return await cancellation.run(
            () async => audioOnly((exact ? null : await _fetchFlac(source, staging, job, cancellation)) ??
                (isYtDlp ? await _fetchYtDlp(source, staging) : await _fetch(source, staging, job, cancellation))),
          );
        } catch (error) {
          if (cancellation.isCancelled || attempt >= 2 || !_retryable(error)) rethrow;
          await Future.any([
            Future<void>.delayed(Duration(milliseconds: 500 * (1 << attempt))),
            cancellation.signal,
          ]);
        }
      }
    });
  }

  /// A server can answer "200 OK" with a web page or an error message. That is
  /// not the song: it is thrown away, never saved as one.
  @visibleForTesting
  static Future<File> audioOnly(File file) async {
    final head = <int>[];
    await for (final chunk in file.openRead(0, 64)) {
      head.addAll(chunk);
    }
    var i = head.length >= 3 && head[0] == 0xEF && head[1] == 0xBB && head[2] == 0xBF ? 3 : 0;
    while (i < head.length && const {0x09, 0x0A, 0x0D, 0x20}.contains(head[i])) {
      i++;
    }
    // "<" (a web page or XML) and "{" (an error in JSON) start no audio format.
    if (i < head.length && (head[i] == 0x3C || head[i] == 0x7B)) {
      await file.delete();
      throw const HttpException('The server sent no audio');
    }
    return file;
  }

  bool _triesLater(DownloadJob job, Object error) => _retryable(error, delayed: true) && job._deferredAttempts < _maxDeferredAttempts;

  /// With [exact], only a stand-in as long as [track]: a remix's cuts would
  /// land elsewhere in a longer or shorter one.
  Future<File?> _fetchElsewhere(
    Track track,
    Directory staging,
    DownloadJob job,
    RequestCancellation cancellation, {
    bool exact = false,
  }) async {
    if (track.isLocal || track.isRadio || track.isPodcast) return null;
    final matches = findReplacements?.call(track);
    if (matches == null) return null;
    final candidates = StreamIterator(matches.take(3));
    final timeout = track.origin == TrackOrigin.saavn
        ? ListenFreeSource.requestTimeout : const Duration(seconds: 15);
    try {
      while (!cancellation.isCancelled && await Future.any([
        candidates.moveNext().timeout(timeout),
        cancellation.signal.then((_) => false),
      ])) {
        if (exact) {
          final wanted = track.duration, length = candidates.current.duration;
          if (wanted == null || length == null || (length - wanted).abs() > NonMusicSkips.maxLengthDifference) continue;
        }
        try {
          job.progress = 0;
          return await _fetchWithRetries(
            candidates.current, await _otherStaging(staging), job, cancellation, exact: exact,
          );
        } on FileSystemException {
          rethrow;
        } catch (_) {
          if (cancellation.isCancelled) rethrow;
        }
      }
    } on FileSystemException {
      rethrow;
    } catch (_) {
      if (cancellation.isCancelled) rethrow;
      // The original source error is used when no replacement worked.
    } finally {
      unawaited(candidates.cancel());
    }
    return null;
  }

  /// A folder of its own, emptied: a half file from the song's own source (or
  /// from an earlier stand-in) must not be continued with other audio.
  Future<Directory> _otherStaging(Directory staging) async {
    final other = Directory(p.join(staging.path, 'elsewhere'));
    if (await other.exists()) await other.delete(recursive: true);
    return other.create(recursive: true);
  }

  Future<void> _finish(DownloadJob job, Track track, String path, File? record) async {
    job
      ..progress = 1
      ..path = path;
    _pending.remove(job.track.id);
    onDownloaded?.call(track, path);
    // The app can flush the library's write before dropping its recovery record.
    // If the library could not be saved, the record stays to try again.
    final saved = await onRecorded?.call() ?? true;
    if (saved && record != null && await record.exists()) await record.delete();
    _forgetOldFinishedJobs();
  }

  /// Finished jobs are only kept so a row can show "done"; the library
  /// knows the file. Keep the most recent few hundred, not every song ever.
  void _forgetOldFinishedJobs({int keep = 300}) {
    final finished = [for (final e in jobs.entries) if (e.value.done) e.key];
    if (finished.length <= keep) return;
    for (final id in finished.take(finished.length - keep)) {
      jobs.remove(id);
    }
  }

  Future<bool> Function()? onRecorded;
  Future<void> Function(String path)? indexArtwork;
  bool Function(Track track)? shouldRestore;
  bool Function(Track track)? shareCopy;
  bool Function(Track a, Track b)? sameSong;

  /// The same song on another source. Used when a download fails for good;
  /// the file is saved for the song that was asked for.
  Stream<Track> Function(Track song)? findReplacements;

  /// Downloads the HiFi FLAC of a song instead, when that is wanted and there.
  FlacFirst? flac;

  /// Downloads the explicit copy of a song instead, likewise.
  ExplicitFirst? explicit;

  static final _temporaryYtDlpError = RegExp(
    r'timed? out|connection (reset|refused|aborted)|network is unreachable|temporary failure|http error (408|429|5[0-9][0-9])',
    caseSensitive: false,
  );

  static bool _retryable(Object error, {bool delayed = false}) =>
      switch (error) {
        DownloadHttpException error =>
          error.retryable &&
              (!delayed || (error.status != 401 && error.status != 403)),
        YtDlpException error => _temporaryYtDlpError.hasMatch(error.message),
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
      onlyKnownSites: track.origin == TrackOrigin.site,
      anyPage: resolver.anyPage(track.uri!.substring(StreamResolver.ytdlpScheme.length)),
    ),
  );

  /// For a Mail.ru song without a cover: the one found for it, else the
  /// artist's photo.
  Future<String?> Function(Track track)? standInCover;

  /// The picture you gave a song that had none.
  String? Function(String id)? ownCover;

  /// Puts the song's details and cover into its file. Never fails: the audio
  /// is what matters.
  ///
  /// [withGenres] also writes the song's genre into a file that has none: the
  /// source's own, else the one found online. Not for files already on disk.
  Future<void> tagFile(Track track, String path, {bool withGenres = true}) async {
    if (!TrackMetadata.supports(path)) return;
    var genres = const <String>[];
    if (withGenres) {
      try {
        genres = track.genres.isNotEmpty ? track.genres : await (GenreLookup.shared?.ensure(track) ?? Future.value(const <String>[]));
      } catch (_) {
        // The other details are still worth writing.
      }
    }
    Uint8List? cover;
    try {
      cover = await _coverBytes(track, path);
    } catch (_) {
      // No cover: the other details are still worth writing.
    }
    try {
      await TrackMetadata.tag(path, track, cover: cover, genres: genres);
    } catch (error) {
      debugPrint('Could not write tags: ${error.runtimeType}');
    }
  }

  /// Fills in what songs downloaded by earlier versions are missing.
  /// [pathOf] is asked just before each one: a file may have moved meanwhile.
  Future<void> tagExisting(Iterable<Track> tracks, String? Function(Track) pathOf) async {
    for (final track in tracks) {
      if (_disposed) return;
      final path = pathOf(track);
      if (path == null) continue;
      await tagFile(track, path, withGenres: false);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  Future<Uint8List?> _coverBytes(Track track, String path) async {
      final cache = artwork;
      final own = ownCover?.call(track.id);
      if (own != null && await File(own).exists()) return File(own).readAsBytes();
      if (track.origin == TrackOrigin.archive) {
        await cache?.cacheArchiveCover(track, localPath: path);
        final archive = cache?.archivePathFor(track);
        if (archive != null) return File(archive).readAsBytes();
      }
      var url = track.artUrl;
      // What the app shows for a song that came without a cover goes into the
      // file too.
      if (SongDetails.needsCover(track)) url = await standInCover?.call(track) ?? url;
      await cache?.cache(url);
      var cached = cache?.pathFor(url);
      // Sites turn a picture away now and then, more so for a whole album at
      // once: asked once more.
      if (cache != null && !cache.offline && url != null && cached == null && track.artBytes == null) {
        await Future<void>.delayed(const Duration(seconds: 2));
        await cache.cache(url);
        cached = cache.pathFor(url);
      }
      final bytes = track.artBytes ?? (cached == null ? null : await File(cached).readAsBytes());
      // Videos come with a wide frame; other sources' covers stay as they are.
      return bytes != null && hasVideoFrame(track) ? compute(cropWideCover, bytes) : bytes;
  }

  /// The FLAC of [track] when that is preferred and there, or null.
  Future<File?> _fetchFlac(
    Track track,
    Directory staging,
    DownloadJob job,
    RequestCancellation cancellation,
  ) async {
    final found = await flac?.find(track, cancellation);
    if (found == null) return null;
    // On its own, so a half-fetched FLAC is never mistaken for the song.
    final folder = Directory(p.join(staging.path, 'flac'));
    try {
      await folder.create();
      // Checked here, so that a web page in its place falls back to the song's own source.
      return await audioOnly(await _fetch(found.track, folder, job, cancellation, found.stream));
    } catch (_) {
      if (cancellation.isCancelled) rethrow;
      flac?.failed(found.track.origin);
      job.progress = 0;
      if (await folder.exists()) await folder.delete(recursive: true);
      return null;
    }
  }

  Future<File> _fetch(
    Track track,
    Directory staging,
    DownloadJob job,
    RequestCancellation cancellation, [
    ResolvedStream? ready,
  ]) async {
    final resolved = ready ?? await resolver.resolve(track);
    final uri = Uri.parse(resolved.url);
    final fromUrl = p.extension(uri.path).replaceFirst('.', '');
    // A game soundtrack may come as FLAC though its song says MP3.
    final gameFlac =
        (track.origin == TrackOrigin.khinsider || track.origin == TrackOrigin.zophar) &&
        fromUrl.toLowerCase() == 'flac';
    final candidate = resolved.extension ?? (gameFlac ? 'flac' : track.downloadExtension ?? fromUrl);
    final extension = RegExp(r'^[a-zA-Z0-9]{1,8}$').hasMatch(candidate)
        ? candidate
        : 'm4a';
    if (track.origin == TrackOrigin.hifi && uri.scheme == 'file') {
      final part = File(p.join(staging.path, 'hifi.part'));
      await File.fromUri(uri).copy(part.path);
      if (cancellation.isCancelled) throw const SocketException('Download paused');
      return part.rename(p.join(staging.path, 'audio.$extension'));
    }
    return downloadDirect(resolved, staging, extension, cancellation, (value) {
      // Only the start of the transfer changes what rows show (a spinner
      // becomes a ring); later ticks go to that one row.
      final started = job.progress == 0 && value > 0;
      job.progress = value;
      if (started) _notify();
    }, maxBytes: job.maxBytes);
  }

  @override
  void dispose() {
    _disposed = true;
    _connectivity?.cancel();
    _retryTimer?.cancel();
    for (final cancellation in [..._active.values, ..._ahead]) {
      cancellation.cancel();
    }
    super.dispose();
  }
}
