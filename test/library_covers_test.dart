import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/jam.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/tabs/library_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Player extends ChangeNotifier implements JamPlayer {
  @override
  String? liveTitle;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Idle extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  @override
  Track? get current => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // The app uses compact density (closer to Spotify), where a ListTile caps
  // its leading widget at 48 px high. Bigger covers got squashed into
  // rectangles and cropped (Library → Playlists).
  testWidgets('Library rows show square covers', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-covers');
    addTearDown(() => dir.deleteSync(recursive: true));
    final cover = File(p.join(dir.path, 'cover.png'))..writeAsBytesSync(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP4z8Dwn4GBgQEAFP4D/ZqZ6l8AAAAASUVORK5CYII='));
    final song = Track(id: 'a', title: 'A', artist: 'B', uri: 'https://example.com/a', origin: TrackOrigin.saavn);
    File(p.join(dir.path, 'library.json')).writeAsStringSync(jsonEncode({
      'tracks': {'a': song.toJson()},
      'liked': {'a': 1},
      'playlists': [
        {'id': 'p1', 'name': 'With photo', 'created': 1, 'tracks': ['a'], 'cover': cover.path},
        {'id': 'p2', 'name': 'Plain', 'created': 2, 'tracks': ['a']},
      ],
    }));
    SharedPreferences.setMockInitialValues({'podcasts': false, 'smartPlaylists': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final library = LibraryService(user);

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider<PlayerService>.value(value: _Idle()),
        ChangeNotifierProvider.value(value: JamService(_Player(), const [])),
      ],
      child: MaterialApp(
        theme: ThemeData(visualDensity: VisualDensity.compact, listTileTheme: const ListTileThemeData(minVerticalPadding: 6)),
        home: Scaffold(body: LibraryTab(onGoSearch: () {})),
      ),
    ));
    await tester.pump();

    final tiles = tester.widgetList<ListTile>(find.byType(ListTile)).where((t) => t.leading != null).toList();
    expect(tiles.length, greaterThanOrEqualTo(4));
    for (final t in tiles) {
      final size = tester.getSize(find.byWidget(t.leading!));
      expect(size.width, size.height, reason: '${t.title is Text ? (t.title as Text).data : t.title}: $size');
    }

    // A long swipe to the left is the next chip, to the right the one before.
    ChoiceChip chip(String label) => tester.widget(find.widgetWithText(ChoiceChip, label));
    expect(chip('Playlists').selected, isTrue);
    await tester.timedDrag(find.text('Plain'), const Offset(-500, 0), const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect((chip('Playlists').selected, chip('Albums').selected), (false, true));
    await tester.timedDragFrom(const Offset(200, 400), const Offset(500, 0), const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(chip('Playlists').selected, isTrue);
  });
}
