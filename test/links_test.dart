import 'package:arion/services/links.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a link shared on iPhone is taken out of its arion: wrapper', () {
    const link = 'https://music.youtube.com/watch?v=abc&si=x';
    expect(sharedLink(Uri.parse('arion://open?link=${Uri.encodeComponent(link)}')), link);
    // Only web links are handed on: no files, and nothing else in disguise.
    expect(sharedLink(Uri.parse('arion://open?link=file%3A%2F%2F%2Ftmp%2Fa.mp3')), isNull);
    expect(sharedLink(Uri.parse('arion:playlist/abc')), isNull);
    expect(sharedLink(Uri.parse(link)), isNull);
  });

  MusicLink? p(String s) => MusicLink.parse(s);
  test('YouTube Music', () {
    expect(p('https://music.youtube.com/watch?v=abc123&si=x'), const MusicLink('youtube', LinkKind.song, 'abc123'));
    expect(p('https://music.youtube.com/browse/MPREb_xyz'), const MusicLink('youtube', LinkKind.album, 'MPREb_xyz'));
    expect(p('https://music.youtube.com/playlist?list=OLAK5uy_q'), const MusicLink('youtube', LinkKind.album, 'VLOLAK5uy_q'));
    expect(p('https://youtu.be/abc123'), const MusicLink('youtube', LinkKind.song, 'abc123'));
    expect(p('https://www.youtube.com/@MadeUp'), const MusicLink('youtube', LinkKind.artist, '@MadeUp'));
    expect(p('https://youtube.com/@MadeUp/videos'), const MusicLink('youtube', LinkKind.artist, '@MadeUp'));
  });
  test('SoundCloud', () {
    expect(p('https://soundcloud.com/zillakami/chewing-gum?si=1'),
        const MusicLink('soundcloud', LinkKind.song, 'https://soundcloud.com/zillakami/chewing-gum'));
    expect(p('https://m.soundcloud.com/zillakami/chewing-gum'), isNotNull);
    expect(p('https://soundcloud.com/zillakami/sets/dog-boy')?.kind, LinkKind.playlist);
    expect(p('https://soundcloud.com/zillakami/likes'), isNull);
    expect(p('https://soundcloud.com/zillakami')?.kind, LinkKind.artist);
  });
  test('JioSaavn', () {
    expect(p('https://www.jiosaavn.com/song/tum-hi-ho/EToxUyFpcwQ'), const MusicLink('saavn', LinkKind.song, 'EToxUyFpcwQ'));
    expect(p('https://www.jiosaavn.com/album/aashiqui-2/xyz'), const MusicLink('saavn', LinkKind.album, 'xyz'));
    expect(p('https://www.jiosaavn.com/featured/top/abc'), const MusicLink('saavn', LinkKind.playlist, 'abc'));
  });
  test('Archive and KHInsider', () {
    expect(p('https://archive.org/details/gd1977'), const MusicLink('archive', LinkKind.album, 'gd1977'));
    expect(p('https://downloads.khinsider.com/game-soundtracks/album/pokemon-diamond'),
        const MusicLink('khinsider', LinkKind.album, 'https://downloads.khinsider.com/game-soundtracks/album/pokemon-diamond'));
  });
  test('not music links', () {
    expect(p('hello world'), isNull);
    expect(p('https://example.com/song'), isNull);
    expect(p('https://archive.org/search?q=x'), isNull);
  });
}
