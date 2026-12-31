import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'artwork_cache.dart';
import 'cover_backfill.dart';
import 'library.dart';
import 'settings.dart';
import 'snapshot_writer.dart';
import 'track_metadata.dart';
import 'user_library.dart';

Iterable<CoverFile> coverBackfillFiles(
  LibraryService library,
  UserLibrary user, {
  bool skipKnownCovers = false,
}) sync* {
  final downloads = user.downloadedPaths;
  for (final track in user.downloadedTracksForDisplay) {
    if (track.isPodcast) continue;
    final path = user.downloadedPathForDisplay(track);
    if (path == null || !TrackMetadata.supports(path)) continue;
    if (skipKnownCovers) {
      final resolved = library.resolveForDisplay(track);
      if (resolved.artPath != null || resolved.artBytes != null) continue;
    }
    yield (path: path, download: track);
  }
  for (final track in library.localTracks) {
    final path = track.path;
    if (path == null ||
        downloads.contains(path) ||
        !TrackMetadata.supports(path)) {
      continue;
    }
    if (skipKnownCovers && (track.artPath != null || track.artBytes != null)) {
      continue;
    }
    yield (path: path, download: null);
  }
}

/// One file per idle interval. Keep the results on disk so reopening the app
/// doesn't keep parsing tags or looking up the same recordings.
class AutomaticCoverBackfill {
  AutomaticCoverBackfill(
    this.library,
    this.user,
    this.settings,
    this.artwork,
    this.index, {
    this.startupDelay = const Duration(seconds: 20),
    this.idleDelay = const Duration(seconds: 5),
    this.fileInterval = const Duration(seconds: 3),
    this.retryAfter = const Duration(days: 1),
    CoverCatalog? catalog,
  }) : _catalog = catalog ?? CoverCatalog();

  final LibraryService library;
  final UserLibrary user;
  final SettingsService settings;
  final ArtworkCache artwork;
  final File index;
  final Duration startupDelay;
  final Duration idleDelay;
  final Duration fileInterval;

  /// When a file is tried again whose cover couldn't be looked up.
  final Duration retryAfter;
  final CoverCatalog _catalog;
  final _writer = SnapshotWriter();
  final _processed = <String, (String, int)>{};
  final _clock = Stopwatch();
  Timer? _timer;
  Timer? _again;
  Duration _lastInput = Duration.zero;
  Duration _nextFile = Duration.zero;
  bool _ready = false;
  bool _disposed = false;
  bool _foreground = true;
  bool _refresh = true;
  int _revision = -1;
  int _manualRuns = 0;
  int _dirty = 0;
  Iterator<CoverFile>? _files;
  CoverFile? _current;
  CoverBackfill? _operation;
  Future<void>? _running;

  bool get _enabled =>
      !_disposed &&
      _foreground &&
      settings.autoEmbedCovers &&
      !settings.offlineMode &&
      _manualRuns == 0;
  bool get _canRun =>
      _enabled &&
      !library.scanning &&
      _clock.elapsed >= _nextFile &&
      _clock.elapsed - _lastInput >= idleDelay;

  void start() {
    if (_clock.isRunning || _disposed) return;
    _clock.start();
    _nextFile = startupDelay;
    settings.addListener(_schedule);
    library.addListener(_libraryChanged);
    _schedule();
  }

  void markInput() {
    _lastInput = _clock.elapsed;
    // The timer already checks the quiet period before doing any work.
    if (_timer == null && _running == null) _schedule();
  }

  void setForeground(bool foreground) {
    if (_foreground == foreground) return;
    _foreground = foreground;
    if (foreground) markInput();
    _schedule();
  }

  void _libraryChanged() {
    if (_revision != library.contentRevision) {
      _revision = library.contentRevision;
      _refresh = true;
    }
    _schedule();
  }

  void _schedule() {
    if (!_enabled || library.scanning) {
      _timer?.cancel();
      _timer = null;
      if (!_enabled) _operation?.cancel();
      return;
    }
    if (!_clock.isRunning ||
        _timer != null ||
        _running != null ||
        (!_refresh && _files == null && _current == null)) {
      return;
    }
    final quietUntil = _lastInput + idleDelay;
    final allowedAt = _nextFile > quietUntil ? _nextFile : quietUntil;
    final delay = allowedAt - _clock.elapsed;
    _timer = Timer(delay.isNegative ? Duration.zero : delay, () {
      _timer = null;
      if (!_canRun) {
        _schedule();
        return;
      }
      _running = _step().whenComplete(() {
        _running = null;
        _schedule();
      });
    });
  }

  Future<void> _step() async {
    try {
      if (!_ready) await _load();
      if (!_canRun) return;
      if (_files == null && _current == null && _refresh) {
        _refresh = false;
        _files = coverBackfillFiles(
          library,
          user,
          skipKnownCovers: true,
        ).toList(growable: false).iterator;
      }
      if (_current == null) {
        if (_files?.moveNext() != true) {
          _files = null;
          _save();
          _planAgain();
          return;
        }
        _current = _files!.current;
      }
      final file = _current!;
      final path = p.normalize(p.absolute(file.path));
      final key = sha256.convert(utf8.encode(path)).toString();
      final before = await File(path).stat();
      if (!_canRun) return;
      if (before.type != FileSystemEntityType.file ||
          _isProcessed(key, before)) {
        _current = null;
        return;
      }
      final operation = _operation = CoverBackfill(artwork, catalog: _catalog);
      final result = await operation.process(file, canProceed: () => _canRun);
      if (result == CoverBackfillOutcome.deferred) return;
      _current = null;
      if (result == CoverBackfillOutcome.added) {
        final stat = await File(path).stat();
        _remember(key, stat, const Duration(days: 30));
        await library.refreshEmbeddedArtwork(path);
      } else {
        _remember(
          key,
          before,
          result == CoverBackfillOutcome.failed
              ? retryAfter
              : const Duration(days: 30),
        );
      }
    } on FileSystemException {
      _current = null;
    } finally {
      _nextFile =
          _clock.elapsed +
          (_operation == null
              ? const Duration(milliseconds: 25)
              : fileInterval);
      _operation = null;
    }
  }

  /// With all files done, looks at them again once the first may be tried
  /// again, also when nothing in the library changes until then.
  void _planAgain() {
    _again?.cancel();
    if (_disposed) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final next = _processed.values.map((mark) => mark.$2).where((until) => until > now).fold<int?>(null, (a, b) => a == null || b < a ? b : a);
    if (next == null) return;
    _again = Timer(Duration(milliseconds: next - now + 1), () {
      _refresh = true;
      _schedule();
    });
  }

  /// The "2" looks at every file once more, now that any picture format can
  /// be saved.
  static String _stamp(FileStat stat) =>
      '2/${stat.size}/${stat.modified.microsecondsSinceEpoch}/${stat.changed.microsecondsSinceEpoch}';

  bool _isProcessed(String key, FileStat stat) {
    final mark = _processed[key];
    return mark != null &&
        mark.$1 == _stamp(stat) &&
        mark.$2 > DateTime.now().millisecondsSinceEpoch;
  }

  void _remember(String key, FileStat stat, Duration expires) {
    _processed[key] = (
      _stamp(stat),
      DateTime.now().add(expires).millisecondsSinceEpoch,
    );
    if (++_dirty >= 16) _save();
  }

  Future<void> _load() async {
    _ready = true;
    try {
      final values = await readJsonMap(index);
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final entry in values.entries) {
        if (entry.value case [
          final String stamp,
          final int until,
        ] when until > now) {
          _processed[entry.key] = (stamp, until);
        }
      }
    } catch (_) {
      // Unavailable or unreadable cache. The library remains usable.
    }
  }

  /// Writes unsaved progress now (before quitting).
  Future<void> flush() {
    _save();
    return _writer.idle;
  }

  void _save() {
    if (_dirty == 0) return;
    _dirty = 0;
    unawaited(
      _writer.saveLatestJson(index, {
        for (final entry in _processed.entries)
          entry.key: [entry.value.$1, entry.value.$2],
      }, background: _processed.length > 200),
    );
  }

  Future<T> duringManual<T>(Future<T> Function() work) async {
    _manualRuns++;
    _schedule();
    try {
      await _running;
      return await work();
    } finally {
      _manualRuns--;
      markInput();
      _schedule();
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _again?.cancel();
    _operation?.cancel();
    settings.removeListener(_schedule);
    library.removeListener(_libraryChanged);
    _save();
  }
}
