import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:media_kit/ffi/ffi.dart';
import 'package:media_kit/generated/libmpv/bindings.dart';
// The library media_kit found is the one to render with.
// ignore: implementation_imports
import 'package:media_kit/src/player/native/core/native_library.dart';

import '../core/remix.dart';
import 'player.dart' show audioFilterGraph;

/// Writes a remix into an audio file: mpv plays the original with the remix's
/// effects into a FLAC instead of the speakers. Only where the library can
/// write one.
class RemixRender {
  static bool available = false;

  /// Asks the library whether it can write FLAC; sets [available].
  static Future<void> check() async {
    if (!(Platform.isMacOS || Platform.isWindows || Platform.isLinux || Platform.isAndroid || Platform.isIOS)) return;
    try {
      final library = NativeLibrary.path;
      available = await Isolate.run(() => _canWrite(library));
    } catch (_) {
      available = false;
    }
  }

  /// Renders [fx] of the file [input] into the FLAC [output].
  static Future<void> render(String input, String output, RemixFx fx) async {
    final library = NativeLibrary.path;
    await Isolate.run(() {
      final length = fx.fadeOut > Duration.zero && fx.trimEnd == null ? _lengthOf(library, input) : null;
      _play(library, input, renderOptions(fx, output, length: length));
    });
    final written = File(output);
    if (!written.existsSync() || written.lengthSync() == 0) {
      throw const FileSystemException('The remix could not be written');
    }
  }
}

/// mpv's options for writing [fx] into [output]. [length] is the original's,
/// needed to fade out at its end.
Map<String, String> renderOptions(RemixFx fx, String output, {Duration? length}) {
  String seconds(num ms) => (ms / 1000).toStringAsFixed(3);
  final end = fx.trimEnd ?? length;
  // The filters run before the change of speed, so the fades are placed and
  // measured in the original's time.
  // A fade out is never longer than what plays.
  final out = end == null ? 0.0 : min(fx.fadeOut.inMilliseconds * fx.speed, (end - fx.trimStart).inMilliseconds.toDouble());
  final fades = [
    if (fx.fadeIn > Duration.zero)
      'afade=t=in:st=${seconds(fx.trimStart.inMilliseconds)}:d=${seconds(fx.fadeIn.inMilliseconds * fx.speed)}',
    if (out > 0 && end != null) 'afade=t=out:st=${seconds((end.inMilliseconds - out).clamp(0, double.infinity))}:d=${seconds(out)}',
  ];
  final filters = audioFilterGraph(fx: fx, before: fades);
  return {
    'o': output,
    'oac': 'flac',
    'audio-format': 's16',
    'ocopy-metadata': 'no',
    'speed': '${fx.speed}',
    'audio-pitch-correction': fx.preservePitch ? 'yes' : 'no',
    if (fx.trimStart > Duration.zero) 'start': seconds(fx.trimStart.inMilliseconds),
    if (fx.trimEnd != null) 'end': seconds(fx.trimEnd!.inMilliseconds),
    if (filters.isNotEmpty) 'af': filters,
  };
}

const _fileLoaded = 8, _endFile = 7, _shutdown = 1;

/// A player of its own, apart from the one you hear.
T _withMpv<T>(String library, Map<String, String> options, T Function(MPV mpv, Pointer<mpv_handle> handle) use) {
  final mpv = MPV(DynamicLibrary.open(library));
  final handle = mpv.mpv_create();
  if (handle == nullptr) throw StateError('mpv could not start');
  try {
    return using((arena) {
      for (final option in {'config': 'no', 'vid': 'no', 'vo': 'null', 'load-scripts': 'no', 'ytdl': 'no', ...options}.entries) {
        final set = mpv.mpv_set_option_string(handle, option.key.toNativeUtf8(allocator: arena).cast(), option.value.toNativeUtf8(allocator: arena).cast());
        // A library without ytdl or scripts has no such option.
        if (set < 0 && options.containsKey(option.key)) throw StateError('mpv refused ${option.key}');
      }
      if (mpv.mpv_initialize(handle) < 0) throw StateError('mpv could not start');
      return use(mpv, handle);
    });
  } finally {
    // Also what finishes the file being written.
    mpv.mpv_terminate_destroy(handle);
  }
}

String _property(MPV mpv, Pointer<mpv_handle> handle, String name) => using((arena) {
  final value = mpv.mpv_get_property_string(handle, name.toNativeUtf8(allocator: arena).cast());
  if (value == nullptr) return '';
  final text = value.cast<Utf8>().toDartString();
  mpv.mpv_free(value.cast());
  return text;
});

bool _canWrite(String library) => _withMpv(library, const {}, (mpv, handle) => _property(mpv, handle, 'encoder-list').contains('"flac"'));

/// Loads [input] and returns once [until] comes; throws if it can't be played.
void _wait(MPV mpv, Pointer<mpv_handle> handle, String input, int until) => using((arena) {
  final command = arena<Pointer<Int8>>(3);
  command[0] = 'loadfile'.toNativeUtf8(allocator: arena).cast();
  command[1] = input.toNativeUtf8(allocator: arena).cast();
  command[2] = nullptr;
  if (mpv.mpv_command(handle, command) < 0) throw StateError('mpv could not open the file');
  final clock = Stopwatch()..start();
  while (clock.elapsed < const Duration(minutes: 15)) {
    final event = mpv.mpv_wait_event(handle, 1).ref;
    final id = event.event_id;
    if (id == _endFile) {
      final end = event.data.cast<mpv_event_end_file>().ref;
      if (until == _endFile && end.reason == 0) return;
      throw StateError('mpv could not play the file');
    }
    if (id == until) return;
    if (id == _shutdown) break;
  }
  throw StateError('mpv did not finish');
});

void _play(String library, String input, Map<String, String> options) =>
    _withMpv(library, options, (mpv, handle) => _wait(mpv, handle, input, _endFile));

Duration? _lengthOf(String library, String input) => _withMpv(library, const {'ao': 'null', 'pause': 'yes'}, (mpv, handle) {
  _wait(mpv, handle, input, _fileLoaded);
  final seconds = double.tryParse(_property(mpv, handle, 'duration'));
  return seconds == null ? null : Duration(milliseconds: (seconds * 1000).round());
});
