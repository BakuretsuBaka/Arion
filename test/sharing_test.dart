import 'package:arion/core/track.dart';
import 'package:arion/services/sharing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final tracks = [
    for (var i = 0; i < 30; i++)
      Track(
        id: 'yt:vid$i',
        title: 'Song number $i',
        artist: 'Lana Del Rey',
        album: 'Born To Die',
        origin: TrackOrigin.youtube,
        artUrl: 'https://lh3.googleusercontent.com/abcdefghijklmnop$i=w544-h544',
        duration: Duration(seconds: 200 + i),
        uri: 'ytdlp:https://music.youtube.com/watch?v=vid$i',
        pageUrl: 'https://music.youtube.com/watch?v=vid$i',
      ),
    Track(id: '/Users/x/a.mp3', title: 'Local', artist: 'Me', album: 'Mine', origin: TrackOrigin.local, path: '/Users/x/a.mp3'),
  ];

  test('playlist link round-trips, leaves out local files', () {
    final link = PlaylistCode.encode('Gym', tracks, description: 'loud');
    expect(link, startsWith('https://bakuretsubaka.github.io/Arion/p/#'));
    // ignore: avoid_print
    print('30 songs -> ${link.length} characters');
    final back = PlaylistCode.decode('“Gym” on Arion: $link')!;
    expect(back.by, isNull);
    expect(PlaylistCode.decode(PlaylistCode.encode('Gym', tracks, by: ' Flo '))!.by, 'Flo');
    expect(back.name, 'Gym');
    expect(back.description, 'loud');
    expect(back.tracks.length, 30);
    expect(back.tracks.first.title, 'Song number 0');
    expect(back.tracks.first.uri, tracks.first.uri);
  });

  test('arion: links and junk', () {
    final code = PlaylistCode.encode('X', tracks.take(2).toList()).split('#').last;
    expect(PlaylistCode.decode('arion:playlist/$code')?.tracks.length, 2);
    expect(PlaylistCode.decode('https://bakuretsubaka.github.io/Arion/p/#notgzip'), isNull);
    expect(PlaylistCode.decode('hello'), isNull);
  });

  test('a playlist too big for a link is not turned into one Arion would refuse', () {
    final big = [
      for (var i = 0; i < 20000; i++)
        Track(id: 'saavn:$i', title: 'T$i ${'x' * 80}', artist: 'A', origin: TrackOrigin.saavn, uri: 'https://x.invalid/$i'),
    ];
    expect(PlaylistCode.encodeOrNull('Big', big), isNull);
    final small = PlaylistCode.encodeOrNull('Small', big.take(5).toList())!;
    expect(PlaylistCode.decode(small)!.tracks, hasLength(5));
  });
}
