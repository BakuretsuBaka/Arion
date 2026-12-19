import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/track.dart';
import 'package:arion/services/album_folders.dart';
import 'package:arion/services/export_track_identity.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/track_metadata.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Uint8List _box(String type, List<int> payload) {
  final out = Uint8List(8 + payload.length);
  ByteData.sublistView(out).setUint32(0, out.length);
  out.setAll(4, type.codeUnits);
  out.setAll(8, payload);
  return out;
}

List<int> _u32(int v) => (ByteData(4)..setUint32(0, v)).buffer.asUint8List();

/// An .m4a without any tag section, its audio after "moov".
Uint8List _bareM4a() {
  final ftyp = _box('ftyp', 'M4A \x00\x00\x00\x00isom'.codeUnits);
  List<int> moov(int audioAt) => _box('moov', [
    ..._box('mvhd', [...List.filled(12, 0), ..._u32(1000), ..._u32(1000), ...List.filled(80, 0)]),
    ..._box('trak', _box('mdia', _box('minf', _box('stbl', _box('stco', [..._u32(0), ..._u32(1), ..._u32(audioAt)]))))),
  ]);
  final audioAt = ftyp.length + moov(0).length + 8;
  return Uint8List.fromList([...ftyp, ...moov(audioAt), ..._box('mdat', 'AUDIO'.codeUnits)]);
}

Track _song({String album = 'Record', String artist = 'Main, Guest', String title = 'Sóng'}) =>
    Track(id: 'yt:a', title: title, artist: artist, album: album, year: 2020, trackNumber: 3, origin: TrackOrigin.youtube);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('arion-tags'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('an m4a with no tag section gets one, and its audio stays findable', () async {
    final file = File(p.join(dir.path, 'a.m4a'))..writeAsBytesSync(_bareM4a());
    expect(await TrackMetadata.tag(file.path, _song()), isTrue);
    final m = readMetadata(file);
    expect((m.title, m.artist, m.album, m.trackNumber), ('Sóng', 'Main, Guest', 'Record', 3));
    // The position stored in "stco" still points at the audio.
    final bytes = file.readAsBytesSync();
    final stco = String.fromCharCodes(bytes).indexOf('stco');
    final at = ByteData.sublistView(bytes).getUint32(stco + 12);
    expect(String.fromCharCodes(bytes.sublist(at, at + 5)), 'AUDIO');
    await ExportTrackIdentity.write(file.path, 'song-a');
    final taggedSize = file.lengthSync();
    await ExportTrackIdentity.write(file.path, 'song-b');
    expect(file.lengthSync(), taggedSize);
    expect(ExportTrackIdentity.read(file.path), ExportTrackIdentity.keyFor('song-b'));
    final exported = file.readAsBytesSync();
    expect(String.fromCharCodes(exported.sublist(at, at + 5)), 'AUDIO');
    expect(readMetadata(file).title, 'Sóng');
  });

  test('a bare mp3 is tagged; what it already says stays', () async {
    final frame = [0xff, 0xfb, 0x90, 0x00, ...List.filled(413, 0)];
    final file = File(p.join(dir.path, 'a.mp3'))..writeAsBytesSync([for (var i = 0; i < 20; i++) ...frame]);
    expect(await TrackMetadata.tag(file.path, _song()), isTrue);
    expect((readMetadata(file).title, readMetadata(file).artist), ('Sóng', 'Main, Guest'));
    expect(await TrackMetadata.tag(file.path, _song(title: 'Other')), isFalse);
    expect(readMetadata(file).title, 'Sóng');
    await ExportTrackIdentity.write(file.path, 'song-a');
    final taggedSize = file.lengthSync();
    await ExportTrackIdentity.write(file.path, 'song-b');
    expect(file.lengthSync(), taggedSize);
    expect(ExportTrackIdentity.read(file.path), ExportTrackIdentity.keyFor('song-b'));
    expect((readMetadata(file).title, readMetadata(file).artist), ('Sóng', 'Main, Guest'));
    final exported = file.readAsBytesSync();
    expect(exported.sublist(exported.length - 20 * frame.length), [for (var i = 0; i < 20; i++) ...frame]);
  });

  test('genres are written into an mp3, kept when not given, and cleared', () async {
    final frame = [0xff, 0xfb, 0x90, 0x00, ...List.filled(413, 0)];
    final file = File(p.join(dir.path, 'g.mp3'))..writeAsBytesSync([for (var i = 0; i < 20; i++) ...frame]);
    await TrackMetadata.write(file.path, title: 'T', artist: 'A', album: 'B', genres: ['pop', 'Synth Wave', 'Pop']);
    expect(TrackMetadata.genresIn(file), ['Pop', 'Synth Wave']);
    await TrackMetadata.write(file.path, title: 'T2', artist: 'A', album: 'B');
    expect(TrackMetadata.genresIn(file), ['Pop', 'Synth Wave']);
    expect(readMetadata(file).title, 'T2');
    await TrackMetadata.write(file.path, title: 'T2', artist: 'A', album: 'B', genres: []);
    expect(TrackMetadata.genresIn(file), isEmpty);
  });

  test('a name cut off at 30 characters is completed', () async {
    final frame = [0xff, 0xfb, 0x90, 0x00, ...List.filled(413, 0)];
    final file = File(p.join(dir.path, 'a.mp3'))..writeAsBytesSync([for (var i = 0; i < 20; i++) ...frame]);
    const full = 'Find Yourself (Standerwick Remix)';
    await TrackMetadata.tag(file.path, _song(title: full.substring(0, 30)));
    expect(await TrackMetadata.tag(file.path, _song(title: full)), isTrue);
    expect(readMetadata(file).title, full);
  });

  test('saved albums get folder names, told apart when they share one', () {
    Playlist album(String id, String name, int day, List<String> tracks) =>
        Playlist(id: id, name: name, created: DateTime(2026, 1, day), trackIds: tracks);
    final names = AlbumFolders.folderNames(
      [album('b', 'Hits', 2, ['2', '1']), album('a', 'Hits', 1, ['1']), album('c', 'Aux', 3, ['3'])],
      (id) => _song(artist: id == '2' ? 'ABBA, Guest' : 'Queen'),
    );
    expect(names, {'1': 'Hits', '2': 'Hits (ABBA)', '3': '_Aux'});
  });

  test('hearting an album moves its downloads in, removing it moves them back', () async {
    final root = Directory(p.join(dir.path, 'music'))..createSync();
    final file = File(p.join(root.path, 'Main - One.mp3'))..writeAsBytesSync([1, 2, 3]);
    final other = File(p.join(root.path, 'Main - Two.mp3'))..writeAsBytesSync([4]);
    final user = await UserLibrary.load(directory: Directory(p.join(dir.path, 'data'))..createSync());
    final first = Track(id: 'yt:1', title: 'One', artist: 'Main', album: 'Record', origin: TrackOrigin.youtube);
    final second = Track(id: 'yt:2', title: 'Two', artist: 'Main', album: 'Else', origin: TrackOrigin.youtube);
    user.like(first);
    user.like(second);
    user.markDownloaded(first, file.path);
    user.markDownloaded(second, other.path);
    final folders = AlbumFolders(user, root: () => root.path);

    final album = user.saveAlbum('Record', [first]);
    await folders.sort();
    final inside = p.join(root.path, 'Record', 'Main - One.mp3');
    expect(user.downloadedPath(first), inside);
    expect(user.downloadedPath(second), other.path);

    user.removeSavedAlbum(album);
    await folders.sort();
    expect(user.downloadedPath(first), file.path);
    expect(Directory(p.join(root.path, 'Record')).existsSync(), isFalse);
    await user.flush();
  });

  test('a genre is written into a file that has none, and never over one it has', () async {
    final file = File(p.join(dir.path, 'g.m4a'))..writeAsBytesSync(_bareM4a());
    expect(await TrackMetadata.tag(file.path, _song(), genres: const ['Pop', 'Rock']), isTrue);
    expect(TrackMetadata.genresIn(file), ['Pop', 'Rock']);
    // Its own genre stays, whatever is found.
    expect(await TrackMetadata.addGenres(file.path, const ['Jazz']), isFalse);
    expect(await TrackMetadata.tag(file.path, _song(), genres: const ['Jazz']), isFalse);
    expect(TrackMetadata.genresIn(file), ['Pop', 'Rock']);

    final bare = File(p.join(dir.path, 'h.m4a'))..writeAsBytesSync(_bareM4a());
    expect(TrackMetadata.genresIn(bare), isEmpty);
    expect(await TrackMetadata.addGenres(bare.path, const ['Jazz']), isTrue);
    expect(TrackMetadata.genresIn(bare), ['Jazz']);
    expect(await TrackMetadata.addGenres(bare.path, const []), isFalse);
  });
}
