// Hits the real services. Run with: flutter test test/live
@Tags(['live'])
library;

import 'package:arion/sources/archive.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/lucida.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/saavn.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('saavn search returns playable tracks', () async {
    final r = await SaavnSource().search('believer');
    expect(r, isNotEmpty);
    final uri = r.first.track!.uri!;
    expect(uri, contains('_320.mp4'));
    final head = await httpClient.head(Uri.parse(uri));
    expect(head.statusCode, 200);
    // ignore: avoid_print
    print('saavn: ${r.length} • ${r.first.title} — ${r.first.subtitle}');
  });

  test('saavn album search + full album', () async {
    final src = SaavnSource();
    final albums = await src.searchAlbums('evolve imagine dragons');
    expect(albums, isNotEmpty);
    final tracks = await src.expand(albums.first);
    expect(tracks.length, greaterThan(5));
    expect(tracks.every((t) => t.album == tracks.first.album && t.albumId != null), isTrue);
    // ignore: avoid_print
    print('saavn album: ${albums.first.title} -> ${tracks.length} tracks');
  });

  test('archive search + expand', () async {
    final src = ArchiveSource();
    final r = await src.search('jazz');
    expect(r, isNotEmpty);
    final tracks = await src.expand(r.first);
    expect(tracks, isNotEmpty);
    // ignore: avoid_print
    print('archive: ${r.length} items • ${r.first.title} -> ${tracks.length} tracks, ${tracks.first.uri}');
  });

  test('musify search', () async {
    final r = await MusifySource().search('believer');
    expect(r, isNotEmpty);
    // ignore: avoid_print
    print('musify: ${r.length} • ${r.first.title} — ${r.first.subtitle} • ${r.first.pageUrl}');
  });

  test('lucida links', () async {
    final r = await LucidaSource().search('believer');
    expect(r.first.pageUrl, startsWith('https://lucida.to/search?'));
  });

  test('youtube music search + album', () async {
    final src = YouTubeMusicSource();
    final songs = await src.search('daft punk one more time');
    expect(songs, isNotEmpty);
    final t = songs.first.track!;
    expect(t.uri, startsWith('ytdlp:https://music.youtube.com/watch?v='));
    expect(t.artist, contains('Daft Punk'));
    expect(t.duration, isNotNull);
    expect(t.albumId, isNotNull);
    final albums = await src.searchAlbums('daft punk discovery');
    expect(albums, isNotEmpty);
    final tracks = await src.expand(albums.first);
    expect(tracks.length, greaterThan(5));
    expect(tracks.every((x) => x.album == tracks.first.album && x.albumId == albums.first.collectionId), isTrue);
    // ignore: avoid_print
    print('ytm: ${t.title} — ${t.artist} • ${t.album} ${t.duration}; album ${albums.first.title}: ${tracks.length} tracks, '
        '#1 ${tracks.first.title} — ${tracks.first.artist}');
  });

  test('saavn artists + playlists', () async {
    final src = SaavnSource();
    final artists = await src.searchArtists('arijit singh');
    expect(artists, isNotEmpty);
    final page = await src.artist(artists.first);
    expect(page.topSongs, isNotEmpty);
    expect(page.collections, isNotEmpty);
    final playlists = await src.searchPlaylists('bollywood hits');
    expect(playlists, isNotEmpty);
    final tracks = await src.expand(playlists.first);
    expect(tracks, isNotEmpty);
    // ignore: avoid_print
    print('artist ${artists.first.title}: ${page.topSongs.length} songs, ${page.collections.length} releases; '
        'playlist ${playlists.first.title}: ${tracks.length} tracks');
  });

  test('musify covers are absolute, censored ones replaced', () async {
    final r = await MusifySource().search('metallica');
    expect(r, isNotEmpty);
    for (final x in r) {
      if (x.artUrl != null) expect(x.artUrl, startsWith('https://'));
      expect(x.artUrl ?? '', isNot(contains('censored')));
    }
    // ignore: avoid_print
    print('musify art: ${r.where((x) => x.artUrl != null).length}/${r.length}; '
        '${r.where((x) => x.artUrl?.contains('mzstatic') ?? false).length} from iTunes');
  });

  test('khinsider album search, album, stream', () async {
    final src = KhinsiderSource();
    final albums = await src.searchAlbums('ocarina of time');
    expect(albums, isNotEmpty);
    final tracks = await src.expand(albums.first);
    expect(tracks, isNotEmpty);
    final s = await src.stream(tracks.first);
    final res = await httpClient.get(Uri.parse(s.url), headers: {...?s.headers, 'Range': 'bytes=0-1023'});
    expect(res.statusCode, anyOf(200, 206));
    // ignore: avoid_print
    print('khinsider: ${albums.first.title}: ${tracks.length} tracks, #1 ${tracks.first.title} — ${tracks.first.artist} '
        '${tracks.first.duration}; ${res.headers['content-type']}');
  });

  test('discover feeds', () async {
    for (final src in <OnlineSource>[SaavnSource(), YouTubeMusicSource(), KhinsiderSource()]) {
      final shelves = await src.discover();
      expect(shelves, isNotEmpty, reason: src.name);
      // ignore: avoid_print
      print('${src.name}: ${[for (final s in shelves) '${s.title} (${s.items.length})'].join(', ')}');
    }
    final yt = YouTubeMusicSource();
    final pl = (await yt.discover()).expand((s) => s.items).firstWhere((r) => r.collectionType == 'playlist');
    final tracks = await yt.expand(pl);
    expect(tracks, isNotEmpty);
    // ignore: avoid_print
    print('yt playlist ${pl.title}: ${tracks.length} tracks, #1 ${tracks.first.title} — ${tracks.first.artist} (${tracks.first.album})');
    final saavn = SaavnSource();
    final spl = (await saavn.discover()).expand((s) => s.items).firstWhere((r) => r.collectionType == 'playlist');
    expect(await saavn.expand(spl), isNotEmpty);
  });

  test('youtube music artist photos', () async {
    final yt = YouTubeMusicSource();
    final url = await yt.artistImage('Lana Del Rey');
    expect(url, contains('w544-h544'));
    expect((await httpClient.get(Uri.parse(url!))).statusCode, 200);
    expect(await yt.artistImage('zzqx nonexistent artist 9182'), isNull);
    // ignore: avoid_print
    print('photo: $url');
  });
}
