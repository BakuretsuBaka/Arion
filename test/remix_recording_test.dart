import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/remix.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/explicit_first.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/recording_length.dart';
import 'package:arion/services/user_library.dart' show UserLibrary;
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;

/// Keeps a playlist like the real engine and can move on to its next entry.
class _Engine extends PlatformPlayer {
  _Engine() : super(configuration: const PlayerConfiguration());
  var queued = <String>[];
  var loads = 0;
  void fail(String error) => errorController.add(error);
  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> seek(Duration duration) async {}
  @override
  Future<void> stop() async {
    queued = [];
    playingController.add(false);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    loads++;
    queued = [(playable as Media).uri];
    playingController.add(play);
  }

  @override
  Future<void> add(Media media) async => queued.add(media.uri);
  @override
  Future<void> remove(int index) async => queued.removeAt(index);

  /// The current song ends: "finished" first, then on to the next.
  void advance() {
    completedController.add(true);
    completedController.add(false);
    playlistController.add(Playlist([for (final u in queued) Media(u)], index: 1));
  }
}

class _Counting extends StreamResolver {
  _Counting() : super(MusifySource(), YtDlp(), KhinsiderSource());
  final asked = <String>[];
  @override
  bool needsResolve(Track t) => true;
  @override
  Future<ResolvedStream> resolve(Track t, {String? excludeFormat}) async {
    asked.add(t.id);
    return ResolvedStream('https://example.invalid/${t.id}.mp3');
  }
}

Track song(String n, {int seconds = 200, bool explicit = false}) => Track(id: 'saavn:$n', title: 'Ferry', artist: 'Paper Ferries', album: 'Crossing', duration: Duration(seconds: seconds), origin: TrackOrigin.saavn, uri: 'https://example.invalid/$n.mp3', explicit: explicit);

Track remixOf(Track t) => Track(id: '${Remix.prefix}r', title: 'Ferry slow', artist: 'Paper Ferries', album: 'Remixes', duration: t.duration, origin: TrackOrigin.remix, remix: Remix(t, const RemixFx(bass: 3)));

/// A silent WAV file of [seconds].
File wav(Directory dir, String name, int seconds) {
  const rate = 8000;
  final data = rate * seconds;
  final header = ByteData(44);
  void text(int at, String s) => s.codeUnits.asMap().forEach((i, c) => header.setUint8(at + i, c));
  text(0, 'RIFF');
  header.setUint32(4, 36 + data, Endian.little);
  text(8, 'WAVE');
  text(12, 'fmt ');
  header
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, rate, Endian.little)
    ..setUint32(28, rate, Endian.little)
    ..setUint16(32, 1, Endian.little)
    ..setUint16(34, 8, Endian.little);
  text(36, 'data');
  header.setUint32(40, data, Endian.little);
  return File('${dir.path}/$name.wav')..writeAsBytesSync([...header.buffer.asUint8List(), ...List.filled(data, 128)]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late UserLibrary user;
  late _Engine engine;
  late PlayerService player;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('arion-remix-recording');
    user = await UserLibrary.load(directory: dir);
    engine = _Engine();
    player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine));
  });
  tearDown(() async {
    player.dispose();
    await user.flushed();
    await dir.delete(recursive: true);
  });

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await pumpEventQueue();
    }
  }

  Future<void> play(Track t) async {
    await player.playQueue([t], shuffled: false);
    await settle();
  }

  Track saved(Track source) {
    final remix = remixOf(source);
    user.saveRemix(remix);
    user.like(remix);
    return remix;
  }

  test('a HiFi song of unknown length isn’t fetched before it is wanted', () async {
    final resolver = _Counting();
    final other = PlayerService(user, resolver, player: Player(platformPlayer: _Engine()))..gapless = true;
    addTearDown(other.dispose);
    final unsized = Track(id: 'hifi:2', title: 'Long', origin: TrackOrigin.hifi, uri: 'hifi://2');
    await other.playQueue([song('first'), unsized], shuffled: false);
    await settle();
    expect(resolver.asked, ['saavn:first']);
    await other.playQueue([song('first'), unsized.copyWith(duration: const Duration(seconds: 100))], shuffled: false);
    await settle();
    expect(resolver.asked, contains('hifi:2'));
  });

  test('the length of a file is read from it', () async {
    expect(await audioFileLength(wav(dir, 'a', 3).path), const Duration(seconds: 3));
    expect(await audioFileLength('${dir.path}/missing'), isNull);
    expect(sameLength(const Duration(seconds: 200), const Duration(seconds: 202)), isTrue);
    expect(sameLength(const Duration(seconds: 200), const Duration(seconds: 203)), isFalse);
    expect(sameLength(null, const Duration(seconds: 200)), isFalse);
  });

  test('a remix doesn’t play the other version found for its original', () async {
    player.explicit = ExplicitFirst(enabled: () => true, searches: () => [(q) async => [song('explicit', explicit: true)]]);
    await play(song('clean'));
    expect(engine.queued.single, endsWith('explicit.mp3'));
    await play(saved(song('clean')));
    expect(engine.queued.single, endsWith('clean.mp3'));
  });

  test('a download of another length is passed over, one that fits is played', () async {
    final short = song('clean', seconds: 10);
    final remix = saved(short);
    user.markDownloaded(short, wav(dir, 'longer', 30).path);
    await play(remix);
    expect(engine.queued.single, endsWith('clean.mp3'));
    user.markDownloaded(short, wav(dir, 'fits', 10).path);
    await play(remix);
    expect(engine.queued.single, endsWith('fits.wav'));
    // Without a network the other is better than nothing.
    user.markDownloaded(short, wav(dir, 'longer2', 30).path);
    player.setOfflineMode(true);
    await play(remix);
    expect(engine.queued.single, endsWith('longer2.wav'));
  });

  test('only a stand-in as long as the original plays for a remix', () async {
    player.findReplacements = (t) => Stream.fromIterable([song('longer', seconds: 206), song('fits', seconds: 201)]);
    await play(saved(song('clean')));
    engine.fail('Failed to open the stream.');
    await settle();
    expect(engine.queued.single, endsWith('fits.mp3'));
  });

  test('a remix’s broken download is noticed and fetched again', () async {
    final original = song('clean', seconds: 10);
    final remix = saved(original);
    final file = wav(dir, 'broken', 10);
    user.markDownloaded(original, file.path);
    final again = <String>[];
    player.onUnreadableDownload = (t) => again.add(t.id);
    await play(remix);
    engine.fail('Failed to open ${file.path}.');
    await settle();
    expect(again, [original.id]);
    expect(user.downloadedPath(original), isNull);
    expect(engine.queued.single, endsWith('clean.mp3'));
  });

  test('a clean version doesn’t take the explicit one’s file', () async {
    final loud = song('loud', explicit: true), clean = song('clean');
    user.like(loud);
    user.like(clean);
    user.markDownloaded(loud, wav(dir, 'loud', 10).path);
    expect(user.downloadedPath(clean), isNull);
    expect(user.shareDownload(clean), isFalse);
  });

  test('a remix’s original gets the file another copy of the song was downloaded to', () async {
    final original = song('other-id');
    saved(original);
    final file = wav(dir, 'copy', 10);
    final copy = song('liked');
    user.like(copy);
    user.markDownloaded(copy, file.path);
    expect(user.downloadedPath(original), file.path);
  });
}
