import 'dart:io';

import 'package:arion/core/request_cancellation.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/flac_first.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  final opened = <String>[];
  @override
  Future<void> stop() async {}
  @override
  Future<void> open(Playable playable, {bool play = true}) async => opened.add((playable as Media).uri);
  @override
  Future<void> seek(Duration duration) async {}
}

Track song({String title = 'Song', Duration? length = const Duration(seconds: 200)}) => Track(
    id: 'saavn:1', title: title, artist: 'Band', duration: length, origin: TrackOrigin.saavn, uri: 'https://own.example.invalid/1.mp4');

Track hifi({String id = '7', String title = 'Song', String artist = 'Band', int seconds = 201}) => Track(
    id: 'hifi:$id', title: title, artist: artist, duration: Duration(seconds: seconds), origin: TrackOrigin.hifi, uri: 'hifi:$id');

OnlineResult result(Track t) => OnlineResult(title: t.title, subtitle: t.artist, kind: ResultKind.track, track: t);

const flacUrl = 'https://sp.audio.tidal.com/a.flac';

void main() {
  var enabled = true;
  var searches = 0;
  List<Track> catalog = [];
  Object? outage;
  var lossless = true;
  var now = DateTime(2026);

  FlacFirst finder() => FlacFirst(
        enabled: () => enabled,
        search: (q) async {
          searches++;
          return [for (final t in catalog) result(t)];
        },
        stream: (t) async {
          if (outage case final error?) throw error;
          return ResolvedStream.withExtension(flacUrl, 'flac', lossless: lossless);
        },
        now: () => now,
      );

  setUp(() {
    enabled = true;
    searches = 0;
    catalog = [hifi()];
    outage = null;
    lossless = true;
    now = DateTime(2026);
  });

  test('only the same recording counts', () {
    Track? pick(List<Track> found, [Track? wanted]) => FlacFirst.sameRecording(wanted ?? song(), found);
    expect(pick([hifi()])?.id, 'hifi:7');
    expect(pick([hifi(title: 'Song (Slowed)')]), isNull);
    expect(pick([hifi(title: 'Song (Live)')]), isNull);
    expect(pick([hifi(artist: 'Someone Else')]), isNull);
    expect(pick([hifi(seconds: 230)]), isNull);
    expect(pick([hifi(title: 'Song (Slowed)', id: '8'), hifi()])?.id, 'hifi:7');
    expect(pick([hifi()], song(length: null))?.id, 'hifi:7');
    expect(pick([hifi(title: 'Song Two')], song(length: null)), isNull);
  });

  test('off, without a match or without FLAC, the song’s own source is used', () async {
    final flac = finder();
    Future<Object?> find() => flac.find(song(), RequestCancellation());
    enabled = false;
    expect(await find(), isNull);
    expect(searches, 0);
    enabled = true;
    lossless = false;
    expect(await find(), isNull);
    // Remembered: not asked again for this song.
    expect(await find(), isNull);
    expect(searches, 1);
  });

  test('after a failure HiFi is left alone for a while', () async {
    final flac = finder();
    Future<Object?> find() => flac.find(song(), RequestCancellation());
    outage = StateError('only previews');
    expect(await find(), isNull);
    outage = null;
    expect(await find(), isNull);
    expect(searches, 1);
    now = now.add(const Duration(minutes: 11));
    expect(await find(), isNotNull);
  });

  test('the player plays the FLAC, and the song’s own source when it can’t', () async {
    final dir = await Directory.systemTemp.createTemp('arion-flac');
    final user = await UserLibrary.load(directory: dir);
    final engine = _Quiet();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine));
    addTearDown(() async {
      player.dispose();
      user.dispose();
      await dir.delete(recursive: true);
    });
    player.flac = finder();

    await player.playOne(song());
    expect(engine.opened.last, flacUrl);
    expect(player.current!.id, 'saavn:1');
    expect(player.replacementOrigin, TrackOrigin.hifi);

    // Turned off: back to the song's own source, without the note.
    enabled = false;
    await player.playOne(song());
    expect(engine.opened.last, 'https://own.example.invalid/1.mp4');
    expect(player.replacementOrigin, isNull);

    enabled = true;
    outage = StateError('down');
    player.flac = finder();
    await player.playOne(song());
    expect(engine.opened.last, 'https://own.example.invalid/1.mp4');
    expect(player.replacementOrigin, isNull);
  });
}
