import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:arion/core/request_cancellation.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/direct_streams.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;

const firstUrl = 'https://audio.example.invalid/first?signature=first-fixture';
const secondUrl =
    'https://audio.example.invalid/second?signature=second-fixture';

class FixtureExtractor extends YtDlp {
  final formats = <String>[];

  @override
  Future<String> run(List<String> args) async {
    final selector = args[args.indexOf('-f') + 1];
    formats.add(selector);
    final alternate = selector.contains('[format_id!=140]');
    return jsonEncode({
      'format_id': alternate ? '251' : '140',
      'url': alternate ? secondUrl : firstUrl,
      'ext': alternate ? 'webm' : 'm4a',
    });
  }
}

class FixtureSlowExtractor extends YtDlp {
  final started = Completer<void>();
  int cancelled = 0;

  @override
  Future<String> run(List<String> args) async {
    if (args.last.endsWith('fixture-fast')) {
      return jsonEncode({'format_id': '140', 'url': firstUrl, 'ext': 'm4a'});
    }
    if (!started.isCompleted) started.complete();
    await RequestCancellation.current!.signal;
    cancelled++;
    throw YtDlpException('Fixture cancelled');
  }
}

class FixtureAndroidExtractor extends YtDlp {
  @override
  Future<String> run(List<String> args) async =>
      await YtDlp.invokeAndroid<String>('run', {'args': args}) ?? '';
}

class FixturePlayer extends PlatformPlayer {
  FixturePlayer(this.failEveryOpen, {this.failDuringOpen = true})
    : super(configuration: const PlayerConfiguration());

  final bool failEveryOpen;
  final bool failDuringOpen;
  void reportOpenFailure() =>
      errorController.add('Failed to open ${urls.last}');
  final urls = <String>[];

  @override
  Future<void> stop() async {
    playingController.add(false);
    bufferingController.add(false);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    final url = (playable as Media).uri;
    urls.add(url);
    playingController.add(play);
    if (failDuringOpen && (failEveryOpen || urls.length == 1)) {
      // The native player can report a failed open through an event without
      // throwing from open(), and may still report that it is playing.
      reportOpenFailure();
    }
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a selected export plays offline under the original track ID', () async {
    final directory = await Directory.systemTemp.createTemp('arion-play-export');
    addTearDown(() => directory.delete(recursive: true));
    final user = await UserLibrary.load(directory: directory);
    final platform = FixturePlayer(false, failDuringOpen: false);
    final extractor = FixtureExtractor();
    final resolver = StreamResolver(MusifySource(), extractor, KhinsiderSource());
    final player = PlayerService(user, resolver, player: Player(platformPlayer: platform));
    addTearDown(() async {
      player.dispose();
      extractor.dispose();
      await user.flush();
      user.dispose();
    });
    final track = Track(
      id: 'yt:export',
      title: 'Fixture',
      origin: TrackOrigin.youtube,
      uri: 'ytdlp:https://www.youtube.com/watch?v=fixture',
    );
    final managed = File('${directory.path}/managed.m4a')..writeAsBytesSync([1]);
    final exported = File('${directory.path}/exported.m4a')..writeAsBytesSync([2]);
    user.like(track);
    user.markDownloaded(track, managed.path);

    player.setOfflineMode(true);
    await player.playOne(track.copyWith(openedFile: exported.path));
    expect(player.current?.id, track.id);
    expect(platform.urls, [exported.path]);
    expect(extractor.formats, isEmpty);
  });

  for (final failEveryOpen in [false, true]) {
    test(
      failEveryOpen
          ? 'after both streams fail, playback stops and the UI redacts the signed link'
          : 'a failed open event recovers with a different YouTube audio format',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'arion-playback',
        );
        addTearDown(() => directory.delete(recursive: true));
        final user = await UserLibrary.load(directory: directory);
        final platform = FixturePlayer(failEveryOpen);
        final extractor = FixtureExtractor();
        final resolver = StreamResolver(
          MusifySource(),
          extractor,
          KhinsiderSource(),
        );
        final player = PlayerService(
          user,
          resolver,
          player: Player(platformPlayer: platform),
        );
        addTearDown(() {
          player.dispose();
          extractor.dispose();
          user.dispose();
        });
        await player.playOne(
          Track(
            id: 'one',
            title: 'Fixture',
            origin: TrackOrigin.youtube,
            uri: 'ytdlp:https://www.youtube.com/watch?v=fixture',
          ),
        );
        expect(platform.urls, [firstUrl, secondUrl]);
        expect(extractor.formats.first, YtDlp.audioFormat);
        expect(extractor.formats.last, contains('[format_id!=140]'));
        expect(player.playing, !failEveryOpen);
        expect(player.buffering, isFalse);
        if (failEveryOpen) {
          expect(player.lastError, isNotNull);
          expect(player.lastError, isNot(contains('signature')));
          expect(player.lastError, isNot(contains('https://')));
        } else {
          expect(player.lastError, isNull);
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }
      },
    );
  }
  test('when the site’s own link doesn’t play, yt-dlp still has both its tries', () async {
    final directory = await Directory.systemTemp.createTemp('arion-direct-playback');
    addTearDown(() => directory.delete(recursive: true));
    final user = await UserLibrary.load(directory: directory);
    final platform = FixturePlayer(true);
    final extractor = FixtureExtractor();
    const directUrl = 'https://audio.example.invalid/direct';
    final direct = DirectStreams(
      join: (_) => throw StateError('no playlist here'),
      youtube: (_) async => {
        'playabilityStatus': {'status': 'OK'},
        'streamingData': {
          'adaptiveFormats': [
            {'itag': 140, 'mimeType': 'audio/mp4', 'bitrate': 1, 'url': directUrl},
          ],
        },
      },
    );
    final player = PlayerService(
      user,
      StreamResolver(MusifySource(), extractor, KhinsiderSource(), direct: direct),
      player: Player(platformPlayer: platform),
    );
    addTearDown(() {
      player.dispose();
      extractor.dispose();
      user.dispose();
    });
    await player.playOne(
      Track(
        id: 'one',
        title: 'Fixture',
        origin: TrackOrigin.youtube,
        uri: 'ytdlp:https://www.youtube.com/watch?v=abcdefghijk',
      ),
    );
    expect(platform.urls, [directUrl, firstUrl, secondUrl]);
    expect(player.playing, isFalse);
    expect(player.lastError, isNotNull);
  });
  test('an error arriving after open returns also switches streams', () async {
    final directory = await Directory.systemTemp.createTemp(
      'arion-late-playback',
    );
    addTearDown(() => directory.delete(recursive: true));
    final user = await UserLibrary.load(directory: directory);
    final platform = FixturePlayer(false, failDuringOpen: false);
    final extractor = FixtureExtractor();
    final resolver = StreamResolver(
      MusifySource(),
      extractor,
      KhinsiderSource(),
    );
    final player = PlayerService(
      user,
      resolver,
      player: Player(platformPlayer: platform),
    );
    addTearDown(() {
      player.dispose();
      extractor.dispose();
      user.dispose();
    });
    await player.playOne(
      Track(
        id: 'one',
        title: 'Fixture',
        origin: TrackOrigin.youtube,
        uri: 'ytdlp:https://www.youtube.com/watch?v=fixture',
      ),
    );
    expect(platform.urls, [firstUrl]);
    platform.reportOpenFailure();
    for (var i = 0; i < 50 && platform.urls.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(platform.urls, [firstUrl, secondUrl]);
    expect(player.lastError, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(player.playing, isTrue);
  });
  test(
    'Android reports unavailable alternate formats back to the fallback',
    () async {
      const channel = MethodChannel('arion/ytdlp');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var requests = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        requests++;
        final args = (call.arguments as Map)['args'] as List;
        if (args.any((value) => '$value'.contains('[format_id!=140]'))) {
          throw PlatformException(
            code: 'ytdlp',
            message: 'YoutubeDLException: Requested format is not available',
          );
        }
        return jsonEncode({'format_id': '140', 'url': firstUrl, 'ext': 'm4a'});
      });
      final extractor = FixtureAndroidExtractor();
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        extractor.dispose();
      });
      final stream = await extractor.stream(
        'https://www.youtube.com/watch?v=fixture',
        excludeFormat: '140',
      );
      expect(requests, 2);
      expect(stream.formatId, '140');
      expect(stream.url, firstUrl);
    },
  );
  for (final skip in [true, false]) {
    test(
      skip
          ? 'leaving a song cancels its pending extraction'
          : 'a hung extraction times out and releases the player',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'arion-delayed-stream',
        );
        addTearDown(() => directory.delete(recursive: true));
        final user = await UserLibrary.load(directory: directory);
        final platform = FixturePlayer(false, failDuringOpen: false);
        final extractor = FixtureSlowExtractor();
        final resolver = StreamResolver(
          MusifySource(),
          extractor,
          KhinsiderSource(),
        );
        final player = PlayerService(
          user,
          resolver,
          player: Player(platformPlayer: platform),
          resolveTimeout: skip
              ? const Duration(seconds: 5)
              : const Duration(milliseconds: 50),
        );
        addTearDown(() {
          player.dispose();
          extractor.dispose();
          user.dispose();
        });
        Track song(String id) => Track(
          id: id,
          title: 'Fixture $id',
          origin: TrackOrigin.youtube,
          uri: 'ytdlp:https://www.youtube.com/watch?v=fixture-$id',
        );
        final opening = player.playOne(song('slow'));
        await extractor.started.future.timeout(const Duration(seconds: 3));
        if (skip) await player.playOne(song('fast'));
        await opening.timeout(const Duration(seconds: 3));
        expect(extractor.cancelled, skip ? 1 : 2);
        expect(player.buffering, isFalse);
        expect(player.playing, skip);
        if (skip) {
          expect(player.current?.id, 'fast');
          expect(platform.urls, [firstUrl]);
          await Future<void>.delayed(const Duration(milliseconds: 350));
        } else {
          expect(platform.urls, isEmpty);
          expect(player.lastError, isNotNull);
        }
      },
    );
  }
}
