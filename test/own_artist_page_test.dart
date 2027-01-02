import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/artist_images.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/collection_page.dart';
import 'package:arion/ui/widgets/track_actions.dart' show PlayRow;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Player extends ChangeNotifier implements PlayerService {
  @override
  noSuchMethod(Invocation invocation) => null;
  @override
  bool get shuffle => false;
  @override
  bool get offlineMode => false;
  @override
  bool get shuffleSetting => false;
  @override
  bool get playing => false;
  @override
  bool get playingOrStarting => false;
  @override
  Track? get current => null;
  @override
  String? get playingFrom => null;
  @override
  bool isOn(Object? from) => false;
}

class _NoPhotos extends ChangeNotifier implements ArtistImageService {
  @override
  noSuchMethod(Invocation invocation) => null;
  @override
  String? cachedPathFor(String artist) => null;
}

Track _song(int i, {String album = 'Swan Songs'}) =>
    Track(id: 'yt:$i', title: 'Song $i', artist: 'Band', album: album, origin: TrackOrigin.youtube, uri: 'ytdlp:$i');

void main() {
  testWidgets('your own artist page: centred like the online one, with albums and playlists', (tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = Directory.systemTemp.createTempSync('arion-own-artist');
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final songs = [for (var i = 0; i < 8; i++) _song(i)];
    // (The save timers have to run on the real clock.)
    await tester.runAsync(() async {
      user.likeAll(songs);
      user.addToPlaylist(user.createPlaylist('Loud ones'), songs.first);
      user.createPlaylist('Quiet ones');
      await user.flush();
    });
    final library = LibraryService(user);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider<ArtistImageService>.value(value: _NoPhotos()),
        ChangeNotifierProvider<PlayerService>.value(value: _Player()),
        ChangeNotifierProvider.value(value: DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()))),
        Provider<List<OnlineSource>>.value(value: const []),
      ],
      child: MaterialApp(home: CollectionPage(title: 'Band', subtitle: '', tracks: songs, artistName: 'Band', artUrl: 'https://example.com/band.jpg')),
    ));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(tester.getCenter(find.byType(PlayRow)).dx, closeTo(195, 1));
    expect(tester.getCenter(find.text('Band').first).dx, closeTo(195, 1));
    expect(find.text('Albums'), findsOneWidget);
    expect(find.text('Swan Songs'), findsWidgets);
    expect(find.text('Playlists'), findsOneWidget);
    expect(find.text('Loud ones'), findsOneWidget);
    expect(find.text('Quiet ones'), findsNothing);
    // The first few songs, so the rows are not far down; the rest on asking.
    expect(find.text('Song 7'), findsNothing);
    await tester.tap(find.text('See more'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Song 7'), findsOneWidget);
  });
}
