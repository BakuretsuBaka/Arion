import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/artist_images.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:arion/ui/tabs/for_you_tab.dart';
import 'package:arion/ui/widgets/artwork.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _IdlePlayer extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  @override
  Track? get current => null;
  @override
  bool get offlineMode => false;
  @override
  bool get shuffle => false;
  @override
  bool get shuffleSetting => false;
  @override
  bool canPlay(Track track) => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Albums extends MusifySource {
  final asked = <String>[];
  @override
  Future<List<Track>> albumOf(Track t) async {
    asked.add(t.title);
    return [for (var i = 0; i < 3; i++) Track(id: 'musify:full$i', title: 'Full song $i', artist: 'Band', album: 'Glass Harbour', origin: TrackOrigin.musify, uri: 'https://example.com/$i')];
  }

  @override
  Future<List<DiscoverShelf>> discover() async => const [];
}

void main() {
  test('a single is one song under its own name, or a release named a single', () {
    bool single(String album, List<String> titles) =>
        Album(album, 'Band', [for (final t in titles) Track(id: 'local:/$t', title: t, artist: 'Band', album: album, origin: TrackOrigin.local)]).isSingle;
    expect(single('Glass Harbour', ['glass harbour']), isTrue);
    expect(single('Unknown album', ['Glass Harbour']), isTrue);
    // One song of an album is not a single.
    expect(single('Long Winter', ['Glass Harbour']), isFalse);
    expect(single('Glass Harbour', ['Glass Harbour', 'Low Tide']), isFalse);
    expect(single('Glass Harbour - Single', ['Glass Harbour', 'Glass Harbour (Live)']), isTrue);
    expect(single('Glass Harbour (Single)', ['One', 'Two', 'Three']), isTrue);
    expect(single('The Single Life', ['One', 'Two']), isFalse);
    expect(single('Singles', ['One', 'Two']), isFalse);
  });

  testWidgets('online, a suggested album opens the whole of it', (tester) async {
    final directory = Directory.systemTemp.createTempSync('arion-suggested');
    addTearDown(() => directory.deleteSync(recursive: true));
    final mine = [
      for (var i = 0; i < 2; i++) Track(id: 'musify:$i', title: 'Mine $i', artist: 'Band', album: 'Glass Harbour', origin: TrackOrigin.musify, uri: 'https://example.com/m$i'),
    ];
    File('${directory.path}/library.json').writeAsStringSync(jsonEncode({
      'tracks': {for (final t in mine) t.id: t.toJson()},
      'liked': {for (final t in mine) t.id: 1},
    }));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: directory)))!;
    final library = LibraryService(user);
    final images = ArtistImageService(YouTubeMusicSource())..offline = true;
    addTearDown(library.dispose);
    addTearDown(images.dispose);
    SharedPreferences.setMockInitialValues({'podcasts': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final source = _Albums();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: images),
        ChangeNotifierProvider<PlayerService>.value(value: _IdlePlayer()),
        ChangeNotifierProvider.value(value: DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()))),
        Provider<List<OnlineSource>>.value(value: [source]),
      ],
      child: MaterialApp(home: Scaffold(body: ForYouTab(offline: false, onGoOnline: () {}))),
    ));
    await tester.pump();
    // Nothing by someone you chose not to hear.
    final page = find.byType(Scrollable).first;
    user.setBlocked('Band', true);
    await tester.pump();
    await tester.drag(page, const Offset(0, -2000));
    await tester.pump();
    expect([find.text('Suggested albums'), find.text('Suggested artists')].expand((f) => f.evaluate()), isEmpty);
    user.setBlocked('Band', false);
    await tester.drag(page, const Offset(0, 2000));
    await tester.pump();
    await tester.scrollUntilVisible(find.text('Suggested albums'), 200, scrollable: find.byType(Scrollable).first);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -200));
    await tester.pump();
    final grid = find.byType(SliverGrid);
    expect(grid, findsOneWidget);
    await tester.tap(find.descendant(of: grid, matching: find.byType(Artwork)).first);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(source.asked, hasLength(1));
    expect(find.text('Full song 2'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
  });
}
