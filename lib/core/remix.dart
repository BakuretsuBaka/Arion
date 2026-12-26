import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'track.dart';

/// What Audio Lab does to a song while it plays. Nothing is written to the
/// song itself.
class RemixFx {
  const RemixFx({
    this.speed = 1,
    this.preservePitch = true,
    this.pitch = 0,
    this.reverb = 0,
    this.decay = 0.5,
    this.bass = 0,
    this.treble = 0,
    this.trimStart = Duration.zero,
    this.trimEnd,
    this.fadeIn = Duration.zero,
    this.fadeOut = Duration.zero,
  });

  static const minSpeed = 0.5, maxSpeed = 2.0, maxPitch = 12, maxTone = 12;
  static const maxFade = Duration(seconds: 15);

  final double speed;

  /// Off, the pitch follows the speed, like a record.
  final bool preservePitch;

  /// Semitones, on top of what [speed] does.
  final double pitch;

  /// How much reverb, and how long it rings; both 0 to 1.
  final double reverb, decay;

  /// Decibels.
  final int bass, treble;

  /// The part of the original that plays; [trimEnd] null is its end.
  final Duration trimStart;
  final Duration? trimEnd;
  final Duration fadeIn, fadeOut;

  // The player, its seek bar and what it counts all go by the remix's own
  // time; only the engine, lyrics and waveform go by the original's.

  /// Where in the original [at], a place in the remix, is.
  Duration toSource(Duration at) => trimStart + at * speed;

  /// Where in the remix [at], a place in the original, is.
  Duration fromSource(Duration at) => at <= trimStart ? Duration.zero : (at - trimStart) * (1 / speed);

  /// How long the remix of a song that lasts [source] is.
  Duration lengthOf(Duration source) {
    final end = trimEnd;
    return fromSource(end == null || (source > Duration.zero && end > source) ? source : end);
  }

  /// The volume at [at] of a remix [length] long, for the fades. Where they
  /// overlap one works on top of the other, as in the saved file.
  double fadeAt(Duration at, Duration length) {
    var level = 1.0;
    if (fadeIn > Duration.zero && at < fadeIn) level = at.inMilliseconds / fadeIn.inMilliseconds;
    // Never longer than the remix.
    final out = fadeOut > length ? length : fadeOut;
    if (out > Duration.zero && length - at < out) {
      level *= (length - at).inMilliseconds / out.inMilliseconds;
    }
    return level.clamp(0.0, 1.0);
  }

  /// The FFmpeg filters for pitch, tone and reverb, for audio at 48 kHz.
  /// [eq] is the user's equalizer, which goes between pitch and reverb.
  List<String> filters([List<String> eq = const []]) {
    final ratio = pow(2, pitch / 12).toDouble();
    return [
      // Played as if recorded at another rate, then stretched back to length.
      // The other rate also moves the times each piece of sound carries, which
      // the engine's clock goes by: moved the opposite way first, they stay.
      if (pitch != 0) ...['asetpts=PTS*${ratio.toStringAsFixed(6)}', 'asetrate=${(48000 * ratio).round()}', 'aresample=48000', 'atempo=${(1 / ratio).toStringAsFixed(6)}'],
      ...eq,
      if (bass != 0) 'equalizer=f=100:t=o:w=2:g=$bass',
      if (treble != 0) 'equalizer=f=8000:t=o:w=2:g=$treble',
      if (reverb > 0) _echo(),
    ];
  }

  /// FFmpeg has no reverb in these builds: many short, fading echoes make one.
  String _echo() {
    const delays = [29, 47, 71, 103, 149, 211, 293];
    final spread = 0.6 + 1.2 * decay, keep = 0.55 + 0.35 * decay;
    final times = [for (final d in delays) (d * spread).round()];
    final levels = [for (var i = 0; i < delays.length; i++) (0.5 * reverb * pow(keep, i)).clamp(0.01, 1.0).toStringAsFixed(3)];
    // Quieter going in as more is added, so loud songs don't clip.
    return 'aecho=${(0.9 - 0.3 * reverb).toStringAsFixed(3)}:0.9:${times.join('|')}:${levels.join('|')}';
  }

  RemixFx copyWith({
    double? speed, bool? preservePitch, double? pitch, double? reverb, double? decay, int? bass, int? treble,
    Duration? trimStart, Duration? Function()? trimEnd, Duration? fadeIn, Duration? fadeOut,
  }) => RemixFx(
    speed: speed ?? this.speed,
    preservePitch: preservePitch ?? this.preservePitch,
    pitch: pitch ?? this.pitch,
    reverb: reverb ?? this.reverb,
    decay: decay ?? this.decay,
    bass: bass ?? this.bass,
    treble: treble ?? this.treble,
    trimStart: trimStart ?? this.trimStart,
    trimEnd: trimEnd == null ? this.trimEnd : trimEnd(),
    fadeIn: fadeIn ?? this.fadeIn,
    fadeOut: fadeOut ?? this.fadeOut,
  );

  Map<String, dynamic> toJson() => {
    'speed': speed,
    'keepPitch': preservePitch,
    'pitch': pitch,
    'reverb': reverb,
    'decay': decay,
    'bass': bass,
    'treble': treble,
    'startMs': trimStart.inMilliseconds,
    if (trimEnd != null) 'endMs': trimEnd!.inMilliseconds,
    'fadeInMs': fadeIn.inMilliseconds,
    'fadeOutMs': fadeOut.inMilliseconds,
  };

  /// Anyone can write a playlist file, so every value is held to its range.
  factory RemixFx.fromJson(Object? raw) {
    final j = raw is Map ? raw : const {};
    double number(String key, double fallback, double low, double high) {
      final v = j[key];
      return v is num && v.isFinite ? v.toDouble().clamp(low, high) : fallback;
    }

    Duration time(String key, int high) => Duration(milliseconds: number(key, 0, 0, high.toDouble()).round());
    const day = 24 * 60 * 60 * 1000;
    final start = time('startMs', day), end = j['endMs'] is num ? time('endMs', day) : null;
    return RemixFx(
      speed: number('speed', 1, minSpeed, maxSpeed),
      preservePitch: j['keepPitch'] != false,
      pitch: number('pitch', 0, -maxPitch.toDouble(), maxPitch.toDouble()),
      reverb: number('reverb', 0, 0, 1),
      decay: number('decay', 0.5, 0, 1),
      bass: number('bass', 0, -maxTone.toDouble(), maxTone.toDouble()).round(),
      treble: number('treble', 0, -maxTone.toDouble(), maxTone.toDouble()).round(),
      trimStart: start,
      trimEnd: end != null && end > start ? end : null,
      fadeIn: time('fadeInMs', maxFade.inMilliseconds),
      fadeOut: time('fadeOutMs', maxFade.inMilliseconds),
    );
  }

  @override
  bool operator ==(Object other) => other is RemixFx && jsonEncode(toJson()) == jsonEncode(other.toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

/// A remix: the song it is made from, and what is done to it.
class Remix {
  const Remix(this.source, this.fx);

  /// The original as it was when saved; never itself a remix.
  final Track source;
  final RemixFx fx;

  static const prefix = 'remix:';
  static String newId() => '$prefix${[for (var i = 0; i < 12; i++) Random.secure().nextInt(16).toRadixString(16)].join()}';

  /// Stands for one of your files without naming where it is.
  static String fingerprint(String localId) => 'local#${sha256.convert(utf8.encode(localId))}';

  Map<String, dynamic> toJson() => {'source': source.toJson(), 'fx': fx.toJson()};

  /// For anything that leaves this device: one of your files goes by its
  /// fingerprint, never its place. One still waiting for its file from your
  /// other device keeps the name sync knows it by, which names no place.
  Map<String, dynamic> toPortableJson() => {
    'source': source.isLocal
        ? {
            'id': source.id.startsWith('local#') || source.id.startsWith('file:') ? source.id : fingerprint(source.id),
            'origin': TrackOrigin.local.name,
            'title': source.rawTitle,
            'artist': source.rawArtist,
            'album': source.album,
            if (source.duration != null) 'durationMs': source.duration!.inMilliseconds,
          }
        : source.toPortableJson(),
    'fx': fx.toJson(),
  };
}
