import 'dart:io';
import 'dart:typed_data';

import 'package:arion/services/track_metadata.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('arion_wav'));
  tearDown(() => dir.delete(recursive: true));

  Uint8List le(int v, int n) => Uint8List.fromList([for (var i = 0; i < n; i++) (v >> (8 * i)) & 255]);

  /// A second of silence, with no tags at all.
  File wav(int length) {
    final body = <int>[...'WAVE'.codeUnits, ...'fmt '.codeUnits, ...le(16, 4), ...le(1, 2), ...le(1, 2), ...le(8000, 4), ...le(8000, 4), ...le(1, 2), ...le(8, 2), ...'data'.codeUnits, ...le(length, 4), ...List.filled(length + (length & 1), 128)];
    return File('${dir.path}/a.wav')..writeAsBytesSync([...'RIFF'.codeUnits, ...le(body.length, 4), ...body]);
  }

  for (final length in [8000, 7999]) {
    test('writes and rewrites the tags of a WAV file ($length bytes of audio)', () async {
      final file = wav(length);
      for (final title in ['First', 'Second title']) {
        await TrackMetadata.write(file.path, title: title, artist: 'Artist', album: 'Album');
        final read = readMetadata(file);
        expect((read.title, read.artist, read.album), (title, 'Artist', 'Album'));
        expect(read.duration!.inMilliseconds, closeTo(1000, 5));
      }
    });
  }

  test('writes genres into a WAV file, leaves them alone without any, and clears them', () async {
    final file = wav(8000);
    await TrackMetadata.write(file.path, title: 'T', artist: 'A', album: 'B', genres: ['pop', 'Synth Wave']);
    expect(TrackMetadata.genresIn(file), ['Pop', 'Synth Wave']);
    await TrackMetadata.write(file.path, title: 'T2', artist: 'A', album: 'B');
    expect(TrackMetadata.genresIn(file), ['Pop', 'Synth Wave']);
    await TrackMetadata.write(file.path, title: 'T2', artist: 'A', album: 'B', genres: []);
    expect(TrackMetadata.genresIn(file), isEmpty);
  });
}
