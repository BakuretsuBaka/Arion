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
import 'package:arion/services/device_sync.dart' show RemoteState;
import 'package:arion/ui/collection_page.dart' show pageOwner;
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

  test('a list Recently played doesn’t keep still knows it is on', () async {
    final page = pageOwner('On Repeat');
    player.playOwned(page, () => player.playQueue([song('a'), song('b')], shuffled: false));
    await turn();
    expect((player.isOn(page), player.isOn(pageOwner('Rock')), player.isOn(null)), (true, false, false));
    expect(player.playingContext, isNull);
    await player.playQueue([song('z')]);
    expect(player.isOn(page), isFalse);
    // Nothing that plays changes nothing.
    player.playOwned(page, () => player.playQueue(const []));
    expect(player.isOn(page), isFalse);
  });

  test('another device is told the song a station has on, and only a station’s', () async {
    RemoteState there() => RemoteState('s', player.nowPlaying());
    await player.playQueue([Track(id: 'radio:1', title: 'Waves FM', origin: TrackOrigin.radio, uri: 'https://radio.invalid/live')]);
    expect(there().onAir, isNull);
    player.liveTitle = 'Band - Tide';
    expect((there().title, there().onAir), ('Waves FM', 'Band - Tide'));
    await player.playQueue([song('a')]);
    expect(there().onAir, isNull);
  });

  test('another device sees and sets shuffle, repeat and the heart', () async {
    await player.playQueue([song('a'), song('b'), song('c')], start: 0, shuffled: false);
    RemoteState there() => RemoteState('s', player.nowPlaying());
    expect((there().shuffle, there().repeat, there().liked), (0, 0, false));
    await player.remote('shuffle', 0);
    await player.remote('repeat', 0);
    // A second press with what was true before is not another step.
    await player.remote('repeat', 0);
    await player.remote('like', 1);
    await player.remote('like', 1);
    expect((there().shuffle! > 0, there().repeat, there().liked), (true, 1, true));
    await player.remote('like', 0, only: 'another song');
    expect(there().liked, isTrue);
    await player.remote('like', 0, only: there().song);
    expect(there().liked, isFalse);
    // An older Arion says nothing of them.
    final old = RemoteState('s', {'title': 'x'});
    expect((old.shuffle, old.repeat, old.liked), (null, null, null));
  });
}
