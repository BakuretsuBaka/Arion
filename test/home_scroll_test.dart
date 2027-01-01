import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:arion/core/request_cancellation.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/artist_images.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/tabs/for_you_tab.dart';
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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DiscoverSource extends OnlineSource {
  _DiscoverSource(this.id, {this.pending});

  @override
  final String id;
  final Completer<List<DiscoverShelf>>? pending;
  RequestCancellation? request;
  int calls = 0;

  @override
  String get name => id;
  @override
  String get description => id;
  @override
  IconData get icon => Icons.music_note;

  @override
  Future<List<OnlineResult>> search(String query) async => [];

  @override
  Future<List<DiscoverShelf>> discover() async {
    calls++;
    request = RequestCancellation.current;
    return pending?.future ?? [DiscoverShelf('New releases', [], this)];
  }
}

void main() {
  testWidgets(
    'Home scrolls song shelves horizontally and sections vertically',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 460);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final directory = Directory.systemTemp.createTempSync(
        'arion-home-scroll',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final tracks = [
        for (var i = 0; i < 30; i++)
          Track(
            id: 'song-$i',
            title: 'Recent song $i',
            artist: 'Artist $i',
            album: 'Album $i',
            origin: TrackOrigin.saavn,
            uri: 'https://example.com/song-$i',
          ),
      ];
      File('${directory.path}/library.json').writeAsStringSync(
        jsonEncode({
          'tracks': {for (final track in tracks) track.id: track.toJson()},
          'liked': {for (final track in tracks) track.id: 1},
          'recent': [for (final track in tracks) track.toJson()],
        }),
      );

      final user = (await tester.runAsync(
        () => UserLibrary.load(directory: directory),
      ))!;
      final library = LibraryService(user);
      final artistImages = ArtistImageService(YouTubeMusicSource())
        ..offline = true;
      final player = _IdlePlayer();
      addTearDown(user.dispose);
      addTearDown(library.dispose);
      addTearDown(artistImages.dispose);
      addTearDown(player.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: user),
            ChangeNotifierProvider.value(value: library),
            ChangeNotifierProvider.value(value: artistImages),
            ChangeNotifierProvider<PlayerService>.value(value: player),
          ],
          child: MaterialApp(
            home: Scaffold(body: ForYouTab(offline: true, onGoOnline: () {})),
          ),
        ),
      );

      expect(find.text('Liked Songs').hitTestable(), findsOneWidget);
      final recent = find
          .byWidgetPredicate(
            (w) => w is ListView && w.scrollDirection == Axis.horizontal,
          )
          .first;
      final recentScroll = find
          .descendant(of: recent, matching: find.byType(Scrollable))
          .first;
      final position = tester.state<ScrollableState>(recentScroll).position;
      await tester.drag(recent, const Offset(-900, 0));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0));
      expect(find.text('Recent song 10').hitTestable(), findsOneWidget);
      final recentOffset = position.pixels;
      tester.view.physicalSize = const Size(1000, 220);
      await tester.pumpAndSettle();

      final vertical = find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      );
      await tester.scrollUntilVisible(
        find.text('Suggested artists'),
        240,
        scrollable: vertical,
      );
      expect(find.text('Suggested artists').hitTestable(), findsOneWidget);
      tester.state<ScrollableState>(vertical).position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(
        tester.state<ScrollableState>(recentScroll).position.pixels,
        recentOffset,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Home shows Discover only online and cancels it when going offline',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'arion-home-discover',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      SharedPreferences.setMockInitialValues({'podcasts': false, 'smartPlaylists': false});
      final user = (await tester.runAsync(
        () => UserLibrary.load(directory: directory),
      ))!;
      final settings = SettingsService(await SharedPreferences.getInstance());
      final library = LibraryService(user);
      final player = _IdlePlayer();
      final fast = _DiscoverSource('fast');
      final pending = Completer<List<DiscoverShelf>>();
      final slow = _DiscoverSource('slow', pending: pending);
      final offline = ValueNotifier(true);
      addTearDown(user.dispose);
      addTearDown(settings.dispose);
      addTearDown(library.dispose);
      addTearDown(player.dispose);
      addTearDown(offline.dispose);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: user),
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: library),
            ChangeNotifierProvider<PlayerService>.value(value: player),
            Provider<List<OnlineSource>>.value(value: [fast, slow]),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: offline,
                builder: (_, value, _) =>
                    ForYouTab(offline: value, onGoOnline: () {}),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Your library is empty'), findsOneWidget);
      expect(find.text('Discover'), findsNothing);
      expect(fast.calls, 0);

      offline.value = false;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(fast.calls, 1);
      expect(slow.request?.isCancelled, isFalse);
      expect(find.text('Your library is empty'), findsOneWidget);
      expect(find.text('Discover'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('New releases'),
        150,
        scrollable: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      );
      expect(find.text('New releases').hitTestable(), findsOneWidget);

      offline.value = true;
      await tester.pumpAndSettle();
      expect(find.text('Discover'), findsNothing);
      expect(find.text('Your library is empty'), findsOneWidget);
      expect(slow.request?.isCancelled, isTrue);
      pending.complete([DiscoverShelf('Late releases', [], slow)]);
      await tester.pumpAndSettle();
      expect(find.text('Late releases'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
