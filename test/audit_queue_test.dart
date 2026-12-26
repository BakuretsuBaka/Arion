import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/artist_shuffle.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;

const firstUrl = 'https://audio.example.invalid/first';
const secondUrl = 'https://audio.example.invalid/second';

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

Track song(String id) => Track(id: 'yt:$id', title: id, artist: 'Paper Ferries', origin: TrackOrigin.youtube, uri: 'ytdlp:https://www.youtube.com/watch?v=$id');

/// A source whose further songs arrive when the test says.
class Paged extends MusifySource {
  final pages = StreamController<List<Track>>();

  @override
  Stream<List<Track>> moreByArtist(OnlineResult artist, ArtistPageData page) => pages.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final artist = OnlineResult(title: 'Paper Ferries', subtitle: '', kind: ResultKind.artist, collectionId: '1');
  final page = ArtistPageData(const [], const []);
  late Directory dir;
  late PlayerService player;
  late Paged source;
  Future<void> turn() => Future<void>.delayed(const Duration(milliseconds: 20));

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('arion-audit');
    final user = await UserLibrary.load(directory: dir);
    final extractor = FixtureExtractor();
    player = PlayerService(user, StreamResolver(MusifySource(), extractor, KhinsiderSource()),
        player: Player(platformPlayer: FixturePlayer(false, failDuringOpen: false)));
    source = Paged();
    addTearDown(() async {
      player.dispose();
      extractor.dispose();
      await user.flush();
      user.dispose();
      await dir.delete(recursive: true);
    });
  });

  Iterable<String> queued() => player.queue.map((t) => t.title);

  test('skipping keeps the artist’s other songs coming', () async {
    await player.playQueue([song('a'), song('b')], shuffled: false);
    mixInArtist(player, source, artist, page).ignore();
    await player.next();
    source.pages.add([song('c')]);
    await turn();
    expect(queued(), ['a', 'b', 'c']);
  });

  test('another queue, or a preview, takes none of them', () async {
    await player.playQueue([song('a'), song('b')], shuffled: false);
    mixInArtist(player, source, artist, page).ignore();
    await player.preview(song('p'));
    source.pages.add([song('c')]);
    await turn();
    expect(queued(), ['p']);
    await player.endPreview();
    expect(queued(), ['a', 'b']);
  });

  test('a queue knows who started it until another replaces it', () async {
    await player.playQueue([song('a')]);
    player.queueOwner = artistQueue(source, artist);
    await player.next();
    expect(player.queueOwner, artistQueue(source, artist));
    final namesake = OnlineResult(title: 'Paper Ferries', subtitle: '', kind: ResultKind.artist, collectionId: '2');
    expect(player.queueOwner, isNot(artistQueue(source, namesake)));
    await player.playQueue([song('z')]);
    expect(player.queueOwner, isNull);
  });
}
