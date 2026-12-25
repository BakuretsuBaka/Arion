import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/artwork_cache.dart';
import 'package:arion/services/large_cover.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:shared_preferences/shared_preferences.dart';

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> stop() async {}
  @override
  Future<void> open(Playable playable, {bool play = true}) async {}
  @override
  Future<void> seek(Duration duration) async {}
}

Map<String, String> _result(String release, String picture) => {'artistName': 'Made Up Band', 'trackName': 'Made Up Song', 'collectionName': release, 'artworkUrl100': 'https://a.invalid/$picture/100x100bb.jpg'};

void main() {
  test('the cover of the same release, or for a chart collection the song’s own release', () {
    final results = [_result('100 Single Charts', 'chart'), _result('Made Up Album', 'album'), _result('Made Up Song - Single', 'single')];
    String? cover(String release) => MusifySource.songCoverIn(results, 'Made Up Band', 'Made Up Song', release)?.split('/')[3];
    expect(cover('Made Up Song'), 'single');
    expect(cover('Made Up Album'), 'album');
    expect(cover('Some Film Soundtrack'), isNull);
    expect(cover('German Top 100 [2016.05.02]'), 'album');
  });

  test('the large cover becomes the song’s cover everywhere', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final dir = Directory.systemTemp.createTempSync('arion-large-cover');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final user = await UserLibrary.load(directory: dir);
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    final song = Track(id: 'musify:1', title: 'Made Up Song', artist: 'Made Up Band', origin: TrackOrigin.musify, uri: 'https://a.invalid/a.mp3', artUrl: 'https://a.invalid/small.jpg');
    user.toggleLike(song);
    user.addRecent(song);
    await player.playQueue([song]);

    const large = 'https://a.invalid/large.jpg';
    // A picture that doesn't arrive leaves the working one.
    final unreachable = ArtworkCache(Directory('${dir.path}/art'))..offline = true;
    await useLargeCover(song, user: user, player: player, cache: unreachable, find: (_) async => large);
    expect(player.current!.artUrl, song.artUrl);
    await useLargeCover(song, user: user, player: player, find: (_) async => large);
    expect(player.current!.artUrl, large);
    expect(user.stored(song.id)!.artUrl, large);
    expect(user.recent.first.track!.artUrl, large);
    // The same song as a search result or page row finds it again.
    expect(user.resolveForDisplay(song).artUrl, large);
    final unsaved = song.copyWith(id: 'musify:2');
    user.setArtUrl(unsaved.id, large);
    expect(user.resolveForDisplay(unsaved).artUrl, large);
    user.forgetLargeCovers();
    expect(user.resolveForDisplay(unsaved).artUrl, unsaved.artUrl);
    player.dispose();
  });
}
