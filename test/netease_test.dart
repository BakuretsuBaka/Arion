import 'dart:convert';

import 'package:arion/core/external_track.dart';
import 'package:arion/services/links.dart';
import 'package:arion/services/song_match.dart';
import 'package:arion/sources/netease.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> song(int id) => {
  'id': id, 'name': 'Example $id', 'dt': 125000,
  'ar': [{'name': 'Example artist'}],
  'al': {'id': 42, 'name': 'Example album', 'picUrl': 'http://p1.music.126.net/image.jpg'},
};

void main() {
  const mirrors = ['https://first.invalid/api', 'https://second.invalid'];
  test('mirror fallback and detail enrichment retain stable catalog identity', () async {
    final calls = <Uri>[];
    final source = NetEaseSource(mirrors: mirrors, metingPlatforms: const [], fetch: (u) async {
      calls.add(u);
      if (u.host == 'first.invalid') throw StateError('unavailable');
      if (u.path == '/search') {
        expect(u.queryParameters['keywords'], 'example & more');
        return jsonEncode({'code': 200, 'result': {'songs': [{'id': 11, 'name': 'Example 11'}]}});
      }
      expect(u.path, '/song/detail');
      expect(u.queryParameters['ids'], '11');
      return jsonEncode({'code': 200, 'songs': [song(11)]});
    });
    final t = (await source.search('example & more')).single.track!;
    expect(calls.map((u) => u.path), ['/api/search', '/search', '/song/detail']);
    expect(t.id, 'netease:11');
    expect(t.uri, t.id);
    expect(t.artist, 'Example artist');
    expect(t.duration, const Duration(seconds: 125));
    expect(t.artUrl, 'https://p1.music.126.net/image.jpg');
    expect(albumLink([t]), 'https://music.163.com/album?id=42');
    expect(t.isDownloadable, isTrue);
  });

  test('stream resolves audio URL from native mirror', () async {
    final source = NetEaseSource(mirrors: ['https://mirror.invalid'], metingPlatforms: const [], fetch: (u) async {
      if (u.path == '/song/url') {
        expect(u.queryParameters['id'], '11');
        return jsonEncode({'code': 200, 'data': [{'id': 11, 'url': 'https://m801.music.126.net/audio.mp3'}]});
      }
      throw StateError('unexpected call: ${u.path}');
    });
    final t = NetEaseSource.nativeTrack(song(11))!;
    final resolved = await source.stream(t);
    expect(resolved.url, 'https://m801.music.126.net/audio.mp3');
  });

  test('Prefer FLAC asks for it, and takes the MP3 of a song without one', () async {
    var flac = false;
    final source = NetEaseSource(mirrors: ['https://mirror.invalid'], preferFlac: () => flac, fetch: (u) async {
      expect(u.path, '/song/url');
      final lossless = u.queryParameters['br'] == '999000' && u.queryParameters['id'] == '11';
      final type = lossless ? 'flac' : 'mp3';
      return jsonEncode({'code': 200, 'data': [{'url': 'http://m801.music.126.net/a.$type', 'type': type, 'freeTrialInfo': null}]});
    });
    Future<(String, String?, bool)> of(int id) async {
      final s = await source.stream(NetEaseSource.nativeTrack(song(id))!);
      return (s.url, s.extension, s.lossless);
    }
    expect(await of(11), ('https://m801.music.126.net/a.mp3', 'mp3', false));
    flac = true;
    expect(await of(11), ('https://m801.music.126.net/a.flac', 'flac', true));
    expect(await of(12), ('https://m801.music.126.net/a.mp3', 'mp3', false));
  });

  test('looking for a FLAC takes one request and knows explicit songs', () async {
    final calls = <String>[];
    final source = NetEaseSource(mirrors: ['https://mirror.invalid'], fetch: (u) async {
      calls.add(u.path);
      return jsonEncode({'code': 200, 'result': {'songs': [
        {...song(11), 'mark': 17180139520},
        {...song(12), 'mark': 17181188096},
        song(13),
      ]}});
    });
    final found = await source.searchFlac('example');
    expect(calls, ['/search']);
    expect([for (final r in found) r.track!.explicit], [false, true, false]);
  });

  test('a preview is never taken for the song', () async {
    var whole = true;
    final source = NetEaseSource(mirrors: mirrors, fetch: (u) async {
      if (u.path.endsWith('/song/url')) {
        final preview = u.host == 'first.invalid' || !whole;
        return jsonEncode({'code': 200, 'data': [{
          'url': 'https://m801.music.126.net/${preview ? 'preview' : 'whole'}.mp3', 'type': 'mp3',
          'freeTrialInfo': preview ? {'start': 0, 'end': 45} : null,
        }]});
      }
      return jsonEncode({'url': 'https://music.163.com/song/media/outer/url?id=11.mp3'});
    });
    final t = NetEaseSource.nativeTrack(song(11))!;
    expect((await source.stream(t)).url, 'https://m801.music.126.net/whole.mp3');
    whole = false;
    expect((await source.stream(t)).url, 'https://music.163.com/song/media/outer/url?id=11.mp3');
  });

  test('stream falls back to Meting when native mirrors fail', () async {
    final calls = <Uri>[];
    final source = NetEaseSource(mirrors: ['https://mirror.invalid'], metingPlatforms: const [], fetch: (u) async {
      calls.add(u);
      if (u.host == 'mirror.invalid') throw StateError('down');
      if (u.host == 'meting-woker.elaina.cat') {
        return jsonEncode({'url': 'https://m801.music.126.net/fallback.mp3'});
      }
      throw StateError('unexpected');
    });
    final t = NetEaseSource.nativeTrack(song(11))!;
    final resolved = await source.stream(t);
    expect(resolved.url, 'https://m801.music.126.net/fallback.mp3');
  });

  test('metadata sharing retains identity and rejects substituted media URLs', () {
    final t = NetEaseSource.nativeTrack(song(11))!;
    final raw = t.toPortableJson();
    expect(trackFromExternalJson(raw)?.id, t.id);
    expect(trackFromExternalJson({...raw, 'uri': 'https://untrusted.invalid/audio'}), isNull);
    expect(trackFromExternalJson({...raw, 'uri': 'netease:12'}), isNull);
    expect(NetEaseSource.nativeTrack({...song(11), 'id': '../unsafe'}), isNull);
    final meting = NetEaseSource.metingTrack({
      'id': '11', 'name': 'Example', 'source': 'netease',
      'url': 'https://untrusted.invalid/audio', 'pic': 'https://untrusted.invalid/image',
    }, 'netease')!;
    expect(meting.uri, 'netease:11');
    expect(meting.artUrl, isNull);
  });

  test('NetEase canonical and hash links accept only supported numeric ids', () {
    for (final url in ['https://music.163.com/song?id=11', 'https://music.163.com/#/song?id=11']) {
      final link = MusicLink.parse(url)!;
      expect(link.source, 'netease');
      expect(link.id, '11');
      expect(link.kind, LinkKind.song);
    }
    expect(MusicLink.parse('https://music.163.com/song?id=bad'), isNull);
  });

  test('playlist detail fills missing entries in catalog order including duplicates', () async {
    final source = NetEaseSource(mirrors: [mirrors.last], fetch: (u) async {
      if (u.path == '/playlist/detail') {
        return jsonEncode({'code': 200, 'playlist': {
          'name': 'Example playlist', 'trackCount': 3,
          'tracks': [song(11)], 'trackIds': [{'id': 11}, {'id': 12}, {'id': 11}],
        }});
      }
      expect(u.path, '/song/detail');
      expect(u.queryParameters['ids'], '12');
      return jsonEncode({'code': 200, 'songs': [song(12)]});
    });
    final (name, tracks) = await source.playlistPage('99');
    expect(name, 'Example playlist');
    expect(tracks.map((t) => t.id), ['netease:11', 'netease:12', 'netease:11']);
  });

  test('incomplete playlist is not silently imported', () async {
    final source = NetEaseSource(mirrors: [mirrors.last], fetch: (_) async => jsonEncode({
      'code': 200, 'playlist': {'trackCount': 2, 'tracks': [song(11)]},
    }));
    await expectLater(source.playlistPage('99'), throwsStateError);
  });

  test('a playlist one mirror gives only in part is completed by another', () async {
    final asked = <String>[];
    final source = NetEaseSource(mirrors: mirrors, fetch: (u) async {
      asked.add('${u.host} ${u.pathSegments.last}');
      final first = u.host == 'first.invalid';
      if (u.path.endsWith('playlist/detail')) {
        return jsonEncode({'code': 200, 'playlist': u.queryParameters['id'] == '99'
            ? {'trackCount': 2, 'tracks': first ? [song(11)] : [song(12), song(11)]}
            : {'trackCount': 3, 'tracks': [song(11)], 'trackIds': [{'id': 13}, {'id': 11}, {'id': 12}]}});
      }
      return jsonEncode({'code': 200, 'songs': [first ? song(12) : song(13)]});
    });
    expect([for (final t in (await source.playlistPage('99')).$2) t.id], ['netease:12', 'netease:11']);
    expect(asked, ['first.invalid detail', 'second.invalid detail']);
    asked.clear();
    // The songs left out by one are kept from it when another has the rest.
    expect([for (final t in (await source.playlistPage('98')).$2) t.id], ['netease:13', 'netease:11', 'netease:12']);
    expect(asked, ['first.invalid detail', 'first.invalid detail', 'second.invalid detail']);
  });

  test('automatic playback matching includes the source', () async {
    var calls = 0;
    final source = NetEaseSource(mirrors: ['https://mirror.invalid'], metingPlatforms: const [], fetch: (u) async {
      calls++;
      if (u.path == '/search') {
        return jsonEncode({'code': 200, 'result': {'songs': [song(11)]}});
      }
      if (u.path == '/song/detail') {
        return jsonEncode({'code': 200, 'songs': [song(11)]});
      }
      throw StateError('unexpected: ${u.path}');
    });
    final found = await findSong('Example artist Example 11', [source]);
    expect(calls, greaterThan(0));
    expect(found?.id, 'netease:11');
  });
}
