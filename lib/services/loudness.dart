import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

import '../core/told_loudness.dart';
import 'snapshot_writer.dart';

/// How loud a song is: overall (LUFS) and its highest peak (dB).
typedef Loudness = ({double lufs, double peak});

/// Evens out volume between songs: each song is measured once and then played
/// at one fixed level, so quiet and loud parts within it stay as they are.
class LoudnessService {
  LoudnessService(this.directory, {Future<Loudness?> Function(Media media)? meter}) : _meter = meter ?? _EngineMeter().measure {
    try {
      final j = jsonDecode(savedText(_file.readAsStringSync())) as Map<String, dynamic>;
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

  /// As measured, else as the song's service says.
  Loudness? of(String id) => _known[id] ?? ToldLoudness.of(id);

  /// How much to turn a song up or down, in dB. A quiet song is only turned up
  /// as far as its peaks allow, so nothing ever clips.
  static double decibels(Loudness? l) {
    if (l == null) return unmeasured;
    var db = target - l.lufs;
    if (db > 0) db = min(db, max(0, -l.peak));
    return db.clamp(-20.0, 6.0);
  }

  /// Several songs' loudness as one, for an album: the average of their power,
  /// and the highest peak. Null without any.
  static Loudness? combined(Iterable<Loudness> songs) {
    var sum = 0.0, count = 0, peak = -100.0;
    for (final l in songs) {
      sum += pow(10, l.lufs / 10);
      count++;
      peak = max(peak, l.peak);
    }
    return count == 0 ? null : (lufs: 10 * log(sum / count) / ln10, peak: peak);
  }

  /// [decibels] as a factor on the player's volume, which is cubic.
  static double volumeFactor(Loudness? l) => pow(10, decibels(l) / 60).toDouble();

  /// Measures a song, one at a time; null if it can't be, or isn't [wanted]
  /// any more once it is its turn.
  Future<Loudness?> measure(String id, Media media, {bool Function()? wanted}) {
    if (_known[id] case final known?) return Future.value(known);
    return _asked[id] ??= () {
      final done = Completer<Loudness?>();
      _queue = _queue.then((_) async {
        Loudness? result;
        try {
          if (wanted?.call() ?? true) result = await _meter(media);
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

  /// Reads what the measuring filter says about its last frame: the loudness
  /// of everything so far, and the highest sample (1 = full scale).
  static Loudness? parse(String metadata) {
    final Object? json;
    try {
      json = jsonDecode(metadata);
    } on FormatException {
      return null;
    }
    if (json is! Map) return null;
    final lufs = double.tryParse('${json['lavfi.r128.I']}');
    final peak = double.tryParse('${json['lavfi.r128.sample_peak']}');
    // -70 is what silence (or nothing decoded) reads as.
    if (lufs == null || peak == null || lufs <= -69) return null;
    return (lufs: lufs, peak: peak <= 0 ? -70 : max(-70, 20 * log(peak) / ln10));
  }
}

/// A second, silent player that runs through a song as fast as it can be read.
/// The result is asked from the filter, not read from the log: the engine gives
/// a filter's log lines to one player only, the one playing music.
class _EngineMeter {
  Player? _player;

  Future<Player> _open() async {
    if (_player case final p?) return p;
    final player = Player();
    final native = player.platform as NativePlayer;
    await native.setProperty('ao', 'null');
    await native.setProperty('ao-null-untimed', 'yes');
    await native.setProperty('untimed', 'yes');
    // The filter has to be there still when the song has ended.
    await native.setProperty('keep-open', 'yes');
    // tool/check_audio_filters.py runs this graph against the real engines.
    await native.setProperty('af', '@meter:lavfi=[ebur128=peak=sample:metadata=1:framelog=verbose]');
    return _player = player;
  }

  Future<Loudness?> measure(Media media) async {
    final player = await _open();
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
      await player.open(media);
      if (!await ended.future.timeout(const Duration(seconds: 90), onTimeout: () => false)) return null;
      return LoudnessService.parse(await (player.platform as NativePlayer).getProperty('af-metadata/meter'));
    } finally {
      await player.stop();
      for (final s in subs) {
        await s.cancel();
      }
    }
  }
}
