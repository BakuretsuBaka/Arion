import 'package:arion/core/track.dart';
import 'package:arion/services/playlist_import.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an M3U playlist gives its songs and names their files', () {
    final list = PlaylistImport.fromM3u(
      '\uFEFF#EXTM3U\n#PLAYLIST:Evenings\n#EXTINF:215,Lamp Post - Tide\nD:\\Music\\Lamp Post\\01 Tide.mp3\n\nFerries/02 - Harbour.flac\n'
      'https://example.com/stream\n',
      name: 'file',
    );
    expect(list.name, 'Evenings');
    expect(list.songs.map((s) => '$s'), ['Lamp Post - Tide', 'Harbour']);
    expect(list.songs.first.duration, const Duration(seconds: 215));
    expect(() => PlaylistImport.fromM3u('#EXTM3U\n#EXT-X-VERSION:3\nseg.ts'), throwsA(isA<ImportException>()));
  });

  test('your file is found by the end of its path, unless two fit', () {
    Track own(String path) => Track(id: path, title: 't', artist: 'a', origin: TrackOrigin.local, path: path);
    final find = PlaylistImport.byPath([own('/sd/Music/Lamp Post/01 Tide.mp3'), own('/sd/Music/Ferries/01 Tide.mp3')]);
    expect(find(r'D:\Music\Lamp Post\01 Tide.mp3')?.id, '/sd/Music/Lamp Post/01 Tide.mp3');
    expect(find('01 Tide.mp3'), isNull);
    expect(find('other.mp3'), isNull);
  });
}
