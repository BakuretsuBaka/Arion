import 'dart:io';
import 'dart:isolate';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';

import 'non_music_skips.dart';

/// A remix is cut, faded and timed for one recording. These say whether
/// something else is as long as it, the only sign there is that it's the same.
bool sameLength(Duration? a, Duration? b) =>
    a != null && b != null && (a - b).abs() <= NonMusicSkips.maxLengthDifference;

/// The length of the audio in [path], or null when the file doesn't say.
Future<Duration?> audioFileLength(String path) => Isolate.run(() {
      try {
        final length = readMetadata(File(path), getImage: false).duration;
        return length == null || length <= Duration.zero ? null : length;
      } catch (_) {
        return null;
      }
    });

/// False only when the file at [path] is known to be longer or shorter than
/// [wanted]: an explicit or stand-in version saved under the same song.
Future<bool> fileFits(String path, Duration? wanted, [Future<Duration?> Function(String) length = audioFileLength]) async {
  if (wanted == null) return true;
  final found = await length(path);
  return found == null || sameLength(found, wanted);
}
