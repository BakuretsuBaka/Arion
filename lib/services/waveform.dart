import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

/// One reading of a song's loudness: the time in seconds and the level (LUFS).
typedef Level = (double time, double loudness);

/// The loudness of a song from start to end, for the waveform seek bar. Only
/// songs that are files here are read; each once, then remembered.
class WaveformService extends ChangeNotifier {
  WaveformService(this.directory, {Future<List<Level>> Function(String path)? meter}) : _meter = meter ?? _EngineLevels().read {
    try {
      final j = jsonDecode(_file.readAsStringSync()) as Map<String, dynamic>;
      for (final e in j.entries) {
        _known[e.key] = base64Decode(e.value as String);
      }
    } catch (_) {
      // Nothing read yet.
    }
  }

  final Directory directory;
  final Future<List<Level>> Function(String path) _meter;
  File get _file => File(p.join(directory.path, 'waveforms.json'));

  static const count = 200;
  static const _kept = 2000;

  final _known = <String, Uint8List>{};
  final _failed = <String>{};
  (String, String, Duration)? _next;
  String? _reading;
  Timer? _save;
  bool _disposed = false;

  /// [count] bar heights (0 to 255), or null while unknown.
  Uint8List? of(String id) => _known[id];

  /// Reads the song at [path] soon. Only the latest request waits, so skipping
  /// through songs doesn't queue them all up.
  void request(String id, String path, Duration total) {
    if (total <= Duration.zero || _known.containsKey(id) || _failed.contains(id) || _reading == id) return;
    _next = (id, path, total);
    if (_reading == null) unawaited(_run());
  }

  Future<void> _run() async {
    while (_next != null && !_disposed) {
      final (id, path, total) = _next!;
      _next = null;
      _reading = id;
      Uint8List? found;
      try {
        found = bars(await _meter(path), total);
      } catch (e) {
        debugPrint('Could not read a waveform: ${e.runtimeType}');
      }
      _reading = null;
      if (_disposed) return;
      if (found == null) {
        _failed.add(id);
        continue;
      }
      _known[id] = found;
      while (_known.length > _kept) {
        _known.remove(_known.keys.first);
      }
      _save ??= Timer(const Duration(seconds: 5), save);
      notifyListeners();
    }
  }

  void save() {
    _save?.cancel();
    _save = null;
    try {
      _file.writeAsStringSync(jsonEncode({for (final e in _known.entries) e.key: base64Encode(e.value)}));
    } on FileSystemException catch (e) {
      debugPrint('Could not save waveforms: ${e.osError?.errorCode}');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _save?.cancel();
    super.dispose();
  }

  static final _line = RegExp(r'\bt:\s*([\d.]+)\s.*?\bM:\s*(-?[\d.]+|-inf|nan)');

  /// The reading in one line the measuring filter logs, or null.
  static Level? parseLine(String line) {
    final m = _line.firstMatch(line);
    final t = double.tryParse(m?.group(1) ?? '');
    if (m == null || t == null) return null;
    return (t, max(-70.0, double.tryParse(m.group(2)!) ?? -70));
  }

  /// [count] bar heights from [levels] over a song [total] long, its loudest
  /// part full height and 30 dB below that nothing. Null when too little of the
  /// song was read (the engine can drop log lines).
  static Uint8List? bars(List<Level> levels, Duration total) {
    final seconds = total.inMilliseconds / 1000;
    // Ten readings a second are expected.
    if (seconds <= 0 || levels.length < max(10, seconds * 5)) return null;
    final sums = List.filled(count, 0.0), many = List.filled(count, 0);
    var top = -70.0;
    for (final (t, loudness) in levels) {
      final i = (t / seconds * count).floor().clamp(0, count - 1);
      sums[i] += loudness;
      many[i]++;
      top = max(top, loudness);
    }
    if (top <= -69) return null; // silence
    final out = Uint8List(count);
    var last = 0;
    for (var i = 0; i < count; i++) {
      // A short song has fewer readings than bars: a gap repeats the last one.
      if (many[i] > 0) last = (((sums[i] / many[i] - (top - 30)) / 30).clamp(0.0, 1.0) * 255).round();
      out[i] = last;
    }
    return out;
  }
}

/// A silent player that runs through a file as fast as it can be read.
class _EngineLevels {
  Player? _player;

  Future<Player> _open() async {
    if (_player case final p?) return p;
    final player = Player(configuration: const PlayerConfiguration(logLevel: MPVLogLevel.v));
    final native = player.platform as NativePlayer;
    await native.setProperty('ao', 'null');
    await native.setProperty('ao-null-untimed', 'yes');
    await native.setProperty('untimed', 'yes');
    // tool/check_audio_filters.py runs this graph against the real engines.
    await native.setProperty('af', 'lavfi=[ebur128=framelog=info]');
    return _player = player;
  }

  Future<List<Level>> read(String path) async {
    final player = await _open();
    final levels = <Level>[];
    final ended = Completer<void>();
    final subs = [
      player.stream.log.listen((l) {
        if (WaveformService.parseLine(l.text) case final level?) levels.add(level);
      }),
      player.stream.completed.listen((done) {
        if (done && !ended.isCompleted) ended.complete();
      }),
      player.stream.error.listen((_) {
        if (!ended.isCompleted) ended.complete();
      }),
    ];
    try {
      await player.open(Media(path));
      await ended.future.timeout(const Duration(seconds: 90));
      // The last lines arrive a moment after the end.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return levels;
    } on TimeoutException {
      return const [];
    } finally {
      await player.stop();
      for (final s in subs) {
        await s.cancel();
      }
    }
  }
}
