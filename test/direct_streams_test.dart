import 'dart:convert';
import 'dart:io';

import 'package:arion/core/request_cancellation.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/direct_streams.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/soundcloud_web.dart';
import 'package:flutter_test/flutter_test.dart';

class _YtDlp implements YtDlp {
  final asked = <String?>[];
  @override
  bool offline = false;
  @override
  Future<YtStream> stream(String url, {String? excludeFormat, bool onlyKnownSites = false, bool anyPage = false}) async {
    asked.add(excludeFormat);
    return YtStream('https://ytdlp.invalid/a', null, 'm4a', formatId: '140');
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Map<String, dynamic> _format(int itag, int bitrate, {String mime = 'audio/mp4; codecs="mp4a.40.2"', String? track, bool drc = false}) => {
  'itag': itag,
  'mimeType': mime,
  'bitrate': bitrate,
  'url': 'https://video.invalid/$itag/$track',
  if (track != null) 'audioTrack': {'displayName': track},
  if (drc) 'isDrc': true,
};

Map<String, dynamic> _video(List<Map<String, dynamic>> formats, {String status = 'OK', String? reason, bool live = false}) => {
  'playabilityStatus': {'status': status, 'reason': ?reason},
  'videoDetails': {'isLive': live},
  'streamingData': {'adaptiveFormats': formats},
};

const _page = 'https://music.youtube.com/watch?v=abcdefghijk';
Track _song(String page) => Track(id: 'yt:a', title: 'a', artist: 'x', album: 'a', origin: TrackOrigin.youtube, uri: 'ytdlp:$page');

void main() {
  final good = _video([_format(139, 48000), _format(140, 129000), _format(140, 130000, drc: true), _format(251, 140000, mime: 'audio/webm; codecs="opus"')]);

  group('YouTube’s answer', () {
    test('gives the best AAC sound', () {
      final found = DirectStreams.youtubeStream(good)!;
      expect((found.url, found.formatId, found.ext), ('https://video.invalid/140/null', 'direct-140', 'm4a'));
      expect(found.headers, contains('User-Agent'));
    });

    test('of a dubbed video gives the original, or is left to yt-dlp', () {
      final german = _format(140, 130000, track: 'German');
      expect(DirectStreams.youtubeStream(_video([german, _format(140, 129000, track: 'English original')]))!.url, contains('English'));
      expect(DirectStreams.youtubeStream(_video([german])), isNull);
    });

    test('for a video it doesn’t give is left to yt-dlp, and one that is no answer is a failure', () {
      expect(DirectStreams.youtubeStream(_video([], status: 'LOGIN_REQUIRED', reason: 'This video may be inappropriate')), isNull);
      expect(DirectStreams.youtubeStream(_video([_format(140, 1)], live: true)), isNull);
      expect(() => DirectStreams.youtubeStream(_video([], status: 'LOGIN_REQUIRED', reason: 'Sign in to confirm you’re not a bot')), throwsException);
      expect(() => DirectStreams.youtubeStream(_video([])), throwsFormatException);
      expect(() => DirectStreams.youtubeStream(const {}), throwsFormatException);
    });
  });

  group('SoundCloud', () {
    const key = 'abcdefghijklmnopqrstuvwxyz012345';
    Map<String, Object?> format(String preset, String protocol, {bool snipped = false}) => {
      'url': 'https://api-v2.soundcloud.com/media/$preset/$protocol',
      'preset': preset,
      'snipped': snipped,
      'format': {'protocol': protocol},
    };
    DirectStreams direct(List<Map<String, Object?>> formats, List<String> joined) => DirectStreams(
      join: (playlist) async {
        joined.add(playlist);
        return '/tmp/joined.m4a';
      },
      soundcloud: SoundCloudWeb(get: (uri) async {
        if (uri.host == 'soundcloud.com') return '<script src="https://a-v2.sndcdn.com/assets/app.js"></script>';
        if (uri.host == 'a-v2.sndcdn.com') return 'client_id:"$key"';
        if (uri.path == '/resolve') return jsonEncode({'kind': 'track', 'track_authorization': 'may', 'media': {'transcodings': formats}});
        expect(uri.queryParameters, {'track_authorization': 'may', 'client_id': key});
        return jsonEncode({'url': 'https://sound.invalid${uri.path}'});
      }),
    );
    const page = 'https://soundcloud.com/ferries/one';

    test('gives the best AAC sound, joined to one file', () async {
      final joined = <String>[];
      final found = await direct([format('mp3_1_0', 'progressive'), format('aac_96k', 'hls'), format('aac_160k', 'hls'), format('abr_sq', 'hls')], joined).find(page);
      expect((found!.url, found.formatId), ('/tmp/joined.m4a', 'direct-aac_160k'));
      expect(joined, ['https://sound.invalid/media/aac_160k/hls']);
    });

    test('an MP3 is played as it is', () async {
      final joined = <String>[];
      final found = await direct([format('mp3_1_0', 'hls'), format('mp3_1_0', 'progressive')], joined).find(page);
      expect((found!.url, found.ext), ('https://sound.invalid/media/mp3_1_0/progressive', 'mp3'));
      expect(joined, isEmpty);
    });

    test('protected songs and previews are left to yt-dlp, and so are sets', () async {
      expect(await direct([format('aac_160k', 'ctr-encrypted-hls'), format('aac_160k', 'hls', snipped: true)], []).find(page), isNull);
      expect(await direct([format('aac_160k', 'hls')], []).find('https://soundcloud.com/ferries/sets/one'), isNull);
    });
  });

  group('yt-dlp', () {
    late _YtDlp ytdlp;
    late DateTime now;
    late int asked;
    late Future<Map<String, dynamic>> Function() answer;
    late StreamResolver resolver;
    setUp(() {
      ytdlp = _YtDlp();
      now = DateTime(2026);
      asked = 0;
      answer = () async => good;
      resolver = StreamResolver(MusifySource(), ytdlp, KhinsiderSource(), direct: DirectStreams(
        join: (_) => throw StateError('no playlist here'),
        youtube: (id) {
          asked++;
          expect(id, 'abcdefghijk');
          return answer();
        },
        now: () => now,
      ));
    });
    Future<String> resolve({String? failed}) async => (await resolver.resolve(_song(_page), excludeFormat: failed)).url;

    test('isn’t asked when the site gave the sound', () async {
      expect(await resolve(), contains('video.invalid'));
      expect(ytdlp.asked, isEmpty);
    });

    test('is asked when the site gave none, and alone after three failures, for a while', () async {
      answer = () async => throw const FormatException('changed');
      for (var i = 0; i < 5; i++) {
        expect(await resolve(), contains('ytdlp.invalid'));
      }
      expect((asked, ytdlp.asked.length), (3, 5));
      now = now.add(const Duration(minutes: 31));
      answer = () async => good;
      expect(await resolve(), contains('video.invalid'));
    });

    test('is asked for any format when a link didn’t play, which counts as a failure too', () async {
      for (var i = 0; i < 3; i++) {
        expect((await resolver.resolve(_song(_page))).formatId, 'direct-140');
        expect(await resolve(failed: 'direct-140'), contains('ytdlp.invalid'));
      }
      expect(ytdlp.asked, [null, null, null]);
      expect(await resolve(), contains('ytdlp.invalid'), reason: 'three links in a row didn’t play');
      expect(asked, 3);
      // Its own formats are still told apart.
      await resolve(failed: '140');
      expect(ytdlp.asked.last, '140');
    });

    test('songs that play in between keep the site in use', () async {
      for (var i = 0; i < 6; i++) {
        await resolve();
        await resolve(failed: 'direct-140');
        await resolve();
        await resolve();
      }
      expect(asked, 18);
    });

    test('no connection, Offline mode and going on to another song say nothing about the site', () async {
      answer = () async => throw const SocketException('no network');
      for (var i = 0; i < 4; i++) {
        await resolve();
      }
      final cancellation = RequestCancellation();
      answer = () async {
        cancellation.cancel();
        throw Exception('aborted');
      };
      for (var i = 0; i < 4; i++) {
        await expectLater(cancellation.run(resolve), throwsException);
      }
      ytdlp.offline = true;
      await resolve();
      expect(asked, 8);
      ytdlp.offline = false;
      answer = () async => good;
      expect(await resolve(), contains('video.invalid'));
    });
  });
}
