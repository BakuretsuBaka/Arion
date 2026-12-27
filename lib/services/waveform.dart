import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'snapshot_writer.dart';

/// One reading of a song's loudness: the time in seconds and the level (dB).
typedef Level = (double time, double loudness);

/// The loudness of a song from start to end, for the waveform seek bar. Only
/// songs that are files here are read; each once, then remembered.
class WaveformService extends ChangeNotifier {
  WaveformService(this.directory, {Future<List<Level>> Function(String path)? meter, this.retryAfter = const Duration(minutes: 2)})
      : _meter = meter ?? _EngineLevels().read {
    try {
      final j = jsonDecode(savedText(_file.readAsStringSync())) as Map<String, dynamic>;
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
  /// Songs that couldn't be read: which file, and when. Tried again later, or
  /// at once for another file.
  final _failed = <String, (String, DateTime)>{};
  final Duration retryAfter;
  (String, String, Duration)? _next, _ahead;
  String? _reading;
  Timer? _save;
  bool _disposed = false;

  /// [count] bar heights (0 to 255), or null while unknown.
  Uint8List? of(String id) => _known[id];

  final _reads = <String, Future<Uint8List?>>{};

  /// Where to start a short listen to a song [total] long: a little before its
  /// loudest ten seconds. Without [bars], a third of the way in.
  static Duration highlight(Uint8List? bars, Duration total) {
    var at = total * 0.3;
    if (bars != null && total > Duration.zero) {
      final window = (10000 / total.inMilliseconds * bars.length).round().clamp(1, bars.length);
      var sum = 0;
      for (var i = 0; i < window; i++) {
        sum += bars[i];
      }
      var best = sum, first = 0;
      for (var i = window; i < bars.length; i++) {
        sum += bars[i] - bars[i - window];
        if (sum > best) {
          best = sum;
          first = i - window + 1;
        }
      }
      at = total * (first / bars.length) - const Duration(seconds: 5);
    }
    // Not so late that it is over at once.
    final latest = total - const Duration(seconds: 30);
    if (at > latest) at = latest;
    return at > Duration.zero ? at : Duration.zero;
  }

  /// The bars of the song at [path], read now if need be.
  Future<Uint8List?> read(String id, String path, Duration total) {
    if (_known[id] case final known?) return Future.value(known);
    if (total <= Duration.zero) return Future.value(null);
    if (_reads[id] case final reading?) return reading;
    if (_failedLately(id, path)) return Future.value(null);
    return _reads[id] = () async {
      try {
        final found = bars(await _decode(path), total);
        if (_disposed) return found;
        if (found == null) {
          _failed[id] = (path, DateTime.now());
        } else {
          _keep(id, found);
        }
        return found;
      } catch (e) {
        debugPrint('Could not read a waveform: ${e.runtimeType}');
        _failed[id] = (path, DateTime.now());
        return null;
      } finally {
        _reads.remove(id);
      }
    }();
  }

  bool _failedLately(String id, String path) =>
      switch (_failed[id]) { (final failed, final at) => failed == path && DateTime.now().difference(at) < retryAfter, null => false };

  Future<void>? _turn;

  /// One file at a time, whoever asks: each read runs an audio engine.
  Future<List<Level>> _decode(String path) {
    final before = _turn;
    final result = before == null ? _meter(path) : before.then((_) => _disposed ? Future.value(<Level>[]) : _meter(path));
    late final Future<void> mine;
    void done() {
      if (identical(_turn, mine)) _turn = null;
    }
    mine = result.then((_) => done(), onError: (_) => done());
    _turn = mine;
    return result;
  }

  void _keep(String id, Uint8List found) {
    _failed.remove(id);
    _known[id] = found;
    while (_known.length > _kept) {
      _known.remove(_known.keys.first);
    }
    _save ??= Timer(const Duration(seconds: 5), save);
    notifyListeners();
  }

  /// Reads the song at [path] soon. Only the latest request waits, so skipping
  /// through songs doesn't queue them all up.
  void request(String id, String path, Duration total) {
    if (total <= Duration.zero || _known.containsKey(id) || _reading == id) return;
    if (_failedLately(id, path)) return;
    _next = (id, path, total);
    if (_reading == null) unawaited(_run());
  }

  /// Reads the song that comes after this one, once nothing else waits.
  void prepare(String id, String path, Duration total) {
    if (total <= Duration.zero || _known.containsKey(id) || _reading == id) return;
    if (_failedLately(id, path)) return;
    _ahead = (id, path, total);
    if (_reading == null) unawaited(_run());
  }

  Future<void> _run() async {
    while ((_next ?? _ahead) != null && !_disposed) {
      final (id, path, total) = (_next ?? _ahead)!;
      if (_next != null) {
        _next = null;
      } else {
        _ahead = null;
      }
      _reading = id;
      await read(id, path, total);
      _reading = null;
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

  /// The rate of the samples the engine writes out, mono and 16 bits.
  static const rate = 8000;

  /// Ten readings a second from those samples.
  static List<Level> levelsOf(Uint8List bytes) {
    final samples = Int16List.view(bytes.buffer, bytes.offsetInBytes, bytes.length ~/ 2);
    const window = rate ~/ 10;
    final out = <Level>[];
    for (var from = 0; from + window <= samples.length; from += window) {
      var sum = 0.0;
      for (var i = from; i < from + window; i++) {
        sum += samples[i] * samples[i].toDouble();
      }
      final mean = sum / window / (32768.0 * 32768.0);
      out.add(((from + window) / rate, mean <= 0 ? -70.0 : max(-70.0, 10 * log(mean) / ln10)));
    }
    return out;
  }

  /// [count] bar heights from [levels] over a song [total] long, its loudest
  /// part full height and 30 dB below that nothing. Null when too little of the
  /// song was read.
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

/// Has the engine write a file out as plain samples, as fast as it can read it.
/// Not through a filter's log lines: the engine gives those to one player only,
/// the one playing music.
class _EngineLevels {
  /// On another isolate. A function of its own, so that the closure takes only
  /// the bytes with it (a player can't be sent).
  static Future<List<Level>> _apart(Uint8List bytes) => Isolate.run(() => WaveformService.levelsOf(bytes));

  Future<List<Level>> read(String path) async {
    final folder = await Directory.systemTemp.createTemp('arion_waveform');
    final out = File(p.join(folder.path, 'samples.pcm'));
    final player = Player();
    final ended = Completer<bool>();
    final subs = [
      player.stream.completed.listen((done) {
        if (done && !ended.isCompleted) ended.complete(true);
      }),
      player.stream.error.listen((_) {
        if (!ended.isCompleted) ended.complete(false);
      }),
    ];
    try {
      final native = player.platform as NativePlayer;
      for (final (name, value) in [
        ('ao', 'pcm'),
        ('ao-pcm-file', out.path),
        ('ao-pcm-waveheader', 'no'),
        ('audio-samplerate', '${WaveformService.rate}'),
        ('audio-channels', 'mono'),
        ('audio-format', 's16'),
      ]) {
        await native.setProperty(name, value);
      }
      await player.open(Media(path));
      final whole = await ended.future.timeout(const Duration(seconds: 90), onTimeout: () => false);
      // The file is complete once the output is closed.
      await player.stop();
      if (!whole || !await out.exists()) return const [];
      final bytes = await out.readAsBytes();
      return await _apart(bytes);
    } finally {
      for (final s in subs) {
        await s.cancel();
      }
      await player.dispose();
      try {
        await folder.delete(recursive: true);
      } on FileSystemException catch (_) {
        // The system clears its temporary files anyway.
      }
    }
  }
}
