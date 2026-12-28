import 'package:arion/core/track.dart';
import 'package:arion/services/links.dart';
import 'package:arion/services/music_video.dart';
import 'package:arion/sources/mailru.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;

VideoHit _hit(String id, String title, String channel, {bool official = false}) => (id: id, title: title, channel: channel, official: official);

Track _song({TrackOrigin origin = TrackOrigin.saavn, String? pageUrl}) =>
    Track(id: 'x', title: 'Glass Harbour', artist: 'Paper Kites Club', uri: 'https://example.com/x', origin: origin, pageUrl: pageUrl);

class _YouTube extends YouTubeMusicSource {
  _YouTube({this.video = true});
  final bool video;

  @override
  Future<bool> isVideo(String videoId) async => video;

  @override
  Future<List<VideoHit>> videos(String query) async => [_hit('dQw4w9WgXcQ', 'Glass Harbour', 'Paper Kites Club')];
}

void main() {
  test('other songs, and Musify pages without a video, are searched on YouTube', () async {
    Future<String> page(Uri _) async => '<div></div>';
    const found = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';
    expect(await findMusicVideo(_song(), youtube: _YouTube(), get: page), found);
    expect(await findMusicVideo(_song(origin: TrackOrigin.musify, pageUrl: 'https://musify.club/track/glass-1'), youtube: _YouTube(), get: page), found);
  });

  test('Musify playlists and releases are read off its English pages', () {
    final themes = html.parse('<div><a href="/en/playlist/night-7"><img src="https://41s.musify.club/a.jpg"></a>'
        '<div><h3><a href="/en/playlist/night-7">Night</a></h3></div></div>');
    final playlist = MusifySource.parsePlaylists(themes).single;
    expect((playlist.title, playlist.collectionId, playlist.collectionType), ('Night', '/playlist/night-7', 'playlist'));
    expect(playlist.artUrl, isNotNull);
    // Each has its own picture, or none, never its neighbour's.
    String card(String name, String? picture) => '<div class="release-thumbnail"><a href="/playlist/$name-1">${picture == null ? '' : '<img src="$picture">'}</a>'
        '<h3><a href="/playlist/$name-1">$name</a></h3></div>';
    final grid = html.parse('<div>${card('one', 'https://a.invalid/1.jpg')}${card('two', 'https://a.invalid/2.jpg')}${card('three', null)}</div>');
    expect([for (final p in MusifySource.parsePlaylists(grid)) p.artUrl], ['https://a.invalid/1.jpg', 'https://a.invalid/2.jpg', null]);
    final home = html.parse('<div id="topAlbums"><article class="release-thumbnail"><h3 class="release-thumbnail__title">'
        '<a href="/en/release/kites-2026-5">Kites</a></h3></article></div>');
    expect(MusifySource.releaseRow(home, '#topAlbums').single.collectionId, '/release/kites-2026-5');
  });

  test('the chart songs on Musify’s home page are songs, with addresses Arion opens', () {
    final home = html.parse('<div class="playlist__item" data-song-id="7" data-name="One" data-artist="A">'
        '<div class="tracklist__title"><a href="/en/track/a-one-7">One</a></div></div>');
    final song = MusifySource.chartSongs(home).single;
    expect((song.kind, song.track!.title, song.pageUrl), (ResultKind.track, 'One', 'https://musify.club/track/a-one-7'));
    expect(MusicLink.parse(song.track!.pageUrl!)?.kind, LinkKind.song);
  });

  test('a Musify chart’s songs are not filed as one album', () {
    final doc = html.parse('<h1>Top 100</h1><div><div class="playlist__item" data-song-id="1" data-name="One" data-artist="A"></div></div>');
    final chart = OnlineResult(title: 'Top 100', subtitle: '', kind: ResultKind.collection, collectionType: 'playlist', collectionId: '/hits/top100week');
    expect(MusifySource.parseReleaseTracks(doc, chart).single.album, 'One');
    expect(MusicLink.parse('https://musify.club/hits/top100week')?.kind, LinkKind.playlist);
    expect(MusicLink.parse('https://musify.club/playlist/night-7')?.id, '/playlist/night-7');
  });

  test('Mail.ru playlists are read off the data in its pages', () {
    final found = MailRuSource.playlistsOn('"playlistURL":"/music/playlists/night-30","displayedName":"Night \\"Drive\\"",'
        '"displayedCoverURL__2x":"https://filed4-19.my.mail.ru/pic?a=1"}'
        ',"playlistURL":"/music/playlists/night-30","displayedName":"Night"');
    expect(found.single.title, 'Night "Drive"');
    expect(found.single.collectionId, 'playlists/night-30');
    expect(found.single.artUrl, startsWith('https://'));
  });

  test('the surest music video is picked, else one naming the artist', () {
    String? pick(List<VideoHit> hits) => pickVideo(hits, artist: 'Paper Kites Club', title: 'Glass Harbour')?.id;
    expect(pick([_hit('a', 'Glass Harbour cover', 'Someone'), _hit('b', 'Glass Harbour', 'Paper Kites Club')]), 'b');
    expect(pick([_hit('a', 'Glass Harbour live', 'Someone'), _hit('b', 'Glass Harbour (Official Music Video)', 'A Label')]), 'b');
    expect(pick([_hit('a', 'Glass Harbour live', 'Someone'), _hit('b', 'Glass Harbour lyrics', 'Other')]), 'a');
    // Their channel's other song is not this one.
    expect(pick([_hit('a', 'Northbound', 'Paper Kites Club', official: true), _hit('b', 'Glass Harbour', 'Someone')]), 'b');
    // Naming the artist is enough for a fan's video; naming neither is not.
    expect(pick([_hit('a', 'Something', 'Someone'), _hit('b', 'Paper Kites Club - fan edit', 'A Fan')]), 'b');
    expect(pick([_hit('a', 'Something', 'Someone')]), isNull);
    expect(pickVideo([_hit('a', 'Glass Harbour', 'Someone')], artist: 'Paper Kites Club', title: 'Glass Harbour (Remastered) [feat. X]')?.id, 'a');
    // A music video goes before the artist's own audio or lyric upload.
    expect(pick([_hit('a', 'Glass Harbour (Official Audio)', 'Paper Kites Club'), _hit('b', 'Glass Harbour (Lyric Video)', 'Paper Kites Club'), _hit('c', 'Glass Harbour - Music Video', 'A Fan')]), 'c');
    expect(pick([_hit('a', 'Glass Harbour (Visualizer)', 'Paper Kites Club'), _hit('b', 'Glass Harbour', 'Someone')]), 'b');
    expect(pick([_hit('a', 'Glass Harbour', 'Someone'), _hit('b', 'Glass Harbour MV', 'Someone')]), 'b');
    // Words of the song itself don't count against a video.
    expect(pickVideo([_hit('a', 'Live Wire', 'Someone'), _hit('b', 'Live Wire (lyrics)', 'Someone')], artist: 'Paper Kites Club', title: 'Live Wire')?.id, 'a');
    expect(pick([]), isNull);
  });

  test('a Musify song opens the video its own page plays', () async {
    final song = _song(origin: TrackOrigin.musify, pageUrl: 'https://musify.club/track/glass-1');
    Future<String> page(Uri _) async => '<div data-video-key="S4ccWigfEA0"></div>';
    expect(await findMusicVideo(song, get: page), 'https://www.youtube.com/watch?v=S4ccWigfEA0');
    expect(await findMusicVideo(song, get: (_) async => '<div></div>'), isNull);
    expect(videoOnMusify('<div data-video-key="../x"></div>'), isNull);
    expect(canFindVideo(song, youtube: false), isTrue);
    expect(canFindVideo(_song(), youtube: false), isFalse);
    expect(canFindVideo(_song(), youtube: true), isTrue);
  });

  test('a song added from a video link opens that video', () async {
    Track linked(String page, [TrackOrigin origin = TrackOrigin.site]) =>
        _song(origin: origin, pageUrl: page);
    Future<String> none(Uri _) async => throw StateError('nothing to ask');
    for (final page in ['https://vimeo.com/123', 'https://odysee.com/@a:1/b:2', 'https://www.dailymotion.com/video/x1']) {
      expect(canFindVideo(linked(page), youtube: false), isTrue);
      expect(await findMusicVideo(linked(page), get: none), page);
    }
    // A page that isn't a video site is searched for like any song.
    expect(canFindVideo(linked('https://example.com/song'), youtube: false), isFalse);
    final own = Track(id: 'yt:aaaaaaaaaaa', title: 'Glass', artist: 'Someone', origin: TrackOrigin.youtube);
    expect(await findMusicVideo(own, get: none), 'https://www.youtube.com/watch?v=aaaaaaaaaaa');
    expect(await findMusicVideo(own, youtube: _YouTube(video: true), get: none), 'https://www.youtube.com/watch?v=aaaaaaaaaaa');
    // YouTube Music's audio track of a release: its video is looked for.
    expect(await findMusicVideo(own, youtube: _YouTube(video: false), get: none), 'https://www.youtube.com/watch?v=dQw4w9WgXcQ');
  });
}
