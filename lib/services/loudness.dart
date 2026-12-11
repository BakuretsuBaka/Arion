import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

/// How loud a song is: overall (LUFS) and its highest peak (dB).
typedef Loudness = ({double lufs, double peak});

/// Evens out volume between songs: each song is measured once and then played
/// at one fixed level, so quiet and loud parts within it stay as they are.
class LoudnessService {
  LoudnessService(this.directory, {Future<Loudness?> Function(Media media)? meter}) : _meter = meter ?? _EngineMeter().measure {
    try {
      final j = jsonDecode(_file.readAsStringSync()) as Map<String, dynamic>;
      for (final e in j.entries) {
        final v = e.value as List;
        _known[e.key] = (lufs: (v[0] as num).toDouble(), peak: (v[1] as num).toDouble());
      }
    } catch (_) {
      // Nothing measured yet.
    }
  }

  final Directory directory;
  final Future<Loudness?> Function(Media media) _meter;
  File get _file => File(p.join(directory.path, 'loudness.json'));

  /// The level songs are brought to, as Spotify does.
  static const target = -14.0;

  /// What a song is turned down by until it has been measured: most music is
  /// made a good deal louder than [target].
  static const unmeasured = -5.0;

  final _known = <String, Loudness>{};
  final _asked = <String, Future<Loudness?>>{};
  Future<void> _queue = Future.value();
  Timer? _save;

  Loudness? of(String id) => _known[id];

  /// How much to turn a song up or down, in dB. A quiet song is only turned up
  /// as far as its peaks allow, so nothing ever clips.
  static double decibels(Loudness? l) {
    if (l == null) return unmeasured;
    var db = target - l.lufs;
    if (db > 0) db = min(db, max(0, -l.peak));
    return db.clamp(-20.0, 6.0);
  }

  /// [decibels] as a factor on the player's volume, which is cubic.
  static double volumeFactor(Loudness? l) => pow(10, decibels(l) / 60).toDouble();

  /// Measures a song, one at a time; null if it can't be.
  Future<Loudness?> measure(String id, Media media) {
    if (_known[id] case final known?) return Future.value(known);
    return _asked[id] ??= () {
      final done = Completer<Loudness?>();
      _queue = _queue.then((_) async {
        Loudness? result;
        try {
          result = await _meter(media);
        } catch (e) {
          debugPrint('Could not measure a song: ${e.runtimeType}');
        }
        if (result != null) {
          _known[id] = result;
          while (_known.length > 20000) {
            _known.remove(_known.keys.first);
          }
          _save ??= Timer(const Duration(seconds: 5), save);
        }
        _asked.remove(id);
        done.complete(result);
      });
      return done.future;
    }();
  }

  void save() {
    _save?.cancel();
    _save = null;
    try {
      _file.writeAsStringSync(jsonEncode({for (final e in _known.entries) e.key: [e.value.lufs, e.value.peak]}));
    } on FileSystemException catch (e) {
      debugPrint('Could not save loudness: ${e.osError?.errorCode}');
    }
  }

  static final _lufs = RegExp(r'\bI:\s+(-?[\d.]+) LUFS');
  static final _peak = RegExp(r'\bPeak:\s+(-?[\d.]+|-inf) dBFS');

  /// Reads the summary the measuring filter writes to the log.
  static Loudness? parse(String log) {
    final lufs = double.tryParse(_lufs.firstMatch(log)?.group(1) ?? '');
    final peak = _peak.firstMatch(log)?.group(1);
    // -70 is what silence (or nothing decoded) reads as.
    if (lufs == null || peak == null || lufs <= -69) return null;
    return (lufs: lufs, peak: double.tryParse(peak) ?? -70);
  }
}

/// A second, silent player that runs through a song as fast as it can be read.
class _EngineMeter {
  Player? _player;

  Future<Player> _open() async {
    if (_player case final p?) return p;
    final player = Player(configuration: const PlayerConfiguration(logLevel: MPVLogLevel.v));
    final native = player.platform as NativePlayer;
    await native.setProperty('ao', 'null');
    await native.setProperty('ao-null-untimed', 'yes');
    await native.setProperty('untimed', 'yes');
    await native.setProperty('af', 'lavfi=[ebur128=peak=sample:framelog=quiet]');
    return _player = player;
  }

  Future<Loudness?> measure(Media media) async {
    final player = await _open();
    final log = StringBuffer();
    final found = Completer<void>();
    final ended = Completer<void>();
    final subs = [
      player.stream.log.listen((l) {
        if (!l.text.contains('LUFS') && !l.text.contains('Peak:') && !l.text.contains('I:')) return;
        log.writeln(l.text);
        if (!found.isCompleted && LoudnessService.parse(log.toString()) != null) found.complete();
      }),
      player.stream.completed.listen((done) {
        if (done && !ended.isCompleted) ended.complete();
      }),
      player.stream.error.listen((_) {
        if (!ended.isCompleted) ended.complete();
      }),
    ];
    try {
      await player.open(media);
      await Future.any([found.future, ended.future]).timeout(const Duration(seconds: 90));
      // The summary is written as the filter closes.
      await player.stop();
      await found.future.timeout(const Duration(seconds: 2), onTimeout: () {});
      return LoudnessService.parse(log.toString());
    } on TimeoutException {
      await player.stop();
      return null;
    } finally {
      for (final s in subs) {
        await s.cancel();
      }
    }
  }
}
