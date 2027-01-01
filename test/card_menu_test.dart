import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/widgets/result_cards.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Source extends OnlineSource {
  int loads = 0;
  bool down = false;
  @override
  String get id => 'audius';
  @override
  String get name => 'Audius';
  @override
  String get description => '';
  @override
  IconData get icon => Icons.music_note;
  @override
  Future<List<OnlineResult>> search(String query) async => const [];
  @override
  Future<List<Track>> expand(OnlineResult result) async {
    loads++;
    if (down) throw const SocketException('down');
    return [
      for (var i = 0; i < 3; i++)
        Track(id: 'audius:${result.title}$i', title: 'Song $i', artist: 'Band', album: result.title, origin: TrackOrigin.audius, uri: 'https://x.invalid/$i'),
    ];
  }
}

class _Player extends ChangeNotifier implements PlayerService {
  final queued = <Track>[];
  @override
  bool isOn(Object? context) => false;
  @override
  bool canPlay(Track t) => true;
  @override
  void addAllToQueue(List<Track> tracks, {bool next = false}) => queued.addAll(tracks);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  late UserLibrary user;
  late _Source source;
  late _Player player;
  final copied = <String>[];

  Future<void> show(WidgetTester tester, Widget card) async {
    final dir = Directory.systemTemp.createTempSync('arion_card_menu');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({'shareArionLinks': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    player = _Player();
    copied.clear();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        Provider<List<OnlineSource>>.value(value: [source]),
      ],
      child: MaterialApp(home: Scaffold(body: Center(child: SizedBox(width: 160, height: 222, child: card)))),
    ));
  }

  Future<void> pick(WidgetTester tester, Finder card, String label, {required bool phone}) async {
    phone ? await tester.longPress(card) : await tester.tap(card, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(label));
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  setUp(() => source = _Source());

  for (final (platform, phone) in [(TargetPlatform.iOS, true), (TargetPlatform.windows, false)]) {
    testWidgets('an album’s card can queue, save and share it unopened, on ${platform.name}', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      final album = OnlineResult(title: 'Tides', subtitle: 'Band', kind: ResultKind.collection, collectionType: 'album', collectionId: '1', pageUrl: 'https://audius.co/band/album/tides');
      await show(tester, CollectionCard(result: album, source: source));
      final card = find.byType(CollectionCard);
      await pick(tester, card, 'Add to queue', phone: phone);
      expect([for (final t in player.queued) t.title], ['Song 0', 'Song 1', 'Song 2']);
      await pick(tester, card, 'Save to your library', phone: phone);
      expect(user.savedAlbums.single.trackIds, hasLength(3));
      await pick(tester, card, 'Save to your library', phone: phone);
      expect(user.savedAlbums, hasLength(1), reason: 'it is there already');
      if (!phone) {
        await pick(tester, card, 'Copy link', phone: phone);
        expect(copied, [album.pageUrl]);
      }
      expect(find.text('Play next'), findsNothing);
      // What can't be loaded says so.
      source.down = true;
      await pick(tester, card, 'Add to queue', phone: phone);
      expect(player.queued, hasLength(3));
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('an online playlist is saved as one of yours, and its card knows', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final list = OnlineResult(title: 'Evenings', subtitle: '3 songs', kind: ResultKind.collection, collectionType: 'playlist', collectionId: '2', pageUrl: 'https://audius.co/band/playlist/evenings');
    await show(tester, CollectionCard(result: list, source: source));
    await pick(tester, find.byType(CollectionCard), 'Save to your library', phone: false);
    expect(user.playlists.single.savedFrom, list.pageUrl);
    await tester.tap(find.byType(CollectionCard), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Remove from your library'), findsOneWidget);
    expect(find.text('Go to artist'), findsNothing);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle(const Duration(seconds: 5));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('an artist can be followed from their card', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final artist = OnlineResult(title: 'Band', subtitle: 'Artist', kind: ResultKind.artist, collectionId: 'band');
    await show(tester, ArtistCard(result: artist, source: source));
    await pick(tester, find.byType(ArtistCard), 'Follow', phone: true);
    expect(user.isFollowing('Band'), isTrue);
    await pick(tester, find.byType(ArtistCard), 'Unfollow', phone: true);
    expect(user.isFollowing('Band'), isFalse);
    expect(source.loads, 0);
    await tester.pump(const Duration(seconds: 10));
    debugDefaultTargetPlatformOverride = null;
  });
}
