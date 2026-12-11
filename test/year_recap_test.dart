import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/listening_history.dart';
import 'package:arion/services/recap_playlist.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/recap_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Track song(int n, {String artist = 'Band', String album = 'Record'}) => Track(
  id: 'saavn:$n', title: 'Song $n', artist: artist, album: album, origin: TrackOrigin.saavn, uri: 'https://x.invalid/$n', duration: const Duration(minutes: 3),
);

Future<(UserLibrary, ListeningHistory, Directory)> open() async {
  final dir = Directory.systemTemp.createTempSync('arion_recap');
  final user = await UserLibrary.load(directory: dir);
  final history = await ListeningHistory.load(File(p.join(dir.path, 'history.json')));
  return (user, history, dir);
}

void main() {
  test('a year is counted from its plays', () async {
    final (_, history, _) = await open();
    // Song 1: 3 plays, song 2: 2 plays (later), song 3: 2 plays (earlier), 12 more once.
    for (final (n, day) in [(1, 1), (1, 2), (1, 3), (3, 5), (3, 6), (2, 10), (2, 11)]) {
      history.record(song(n), DateTime(2026, 3, day, 12));
    }
    for (var n = 10; n < 22; n++) {
      history.record(song(n, artist: 'Other'), DateTime(2026, 7, 1, 8));
    }
    history.record(song(99), DateTime(2025, 5, 5));
    final recap = history.recap(2026)!;
    expect(recap.plays, 19);
    expect(recap.songs, 15);
    expect([for (final s in recap.topSongs.take(3)) s.track.id], ['saavn:1', 'saavn:2', 'saavn:3']);
    // The twelve songs by one artist outweigh the seven by another.
    expect([for (final a in recap.topArtists) (a.name, a.plays)], [('Other', 12), ('Band', 7)]);
    expect(recap.listened, const Duration(minutes: 57));
    expect(recap.days, 8);
    expect(recap.longestStreak, 3);
    expect(recap.busiestDay, DateTime(2026, 7, 1));
    expect(recap.busiestMonth, 7);
    expect(history.years, [2026, 2025]);
    expect(history.recap(2024), isNull);
  });

  test('the Top Songs playlist is made once, in December', () async {
    final (user, history, _) = await open();
    for (var n = 0; n < 12; n++) {
      for (var k = 0; k <= n; k++) {
        history.record(song(n), DateTime(2026, 4, 1 + k));
      }
    }
    RecapPlaylist.makeDue(user, history, DateTime(2026, 11, 30));
    expect(user.playlists, isEmpty);
    RecapPlaylist.makeDue(user, history, DateTime(2026, 12, 1));
    final list = user.playlists.single;
    expect(list.name, 'Your Top Songs 2026');
    expect(list.trackIds.first, 'saavn:11');
    expect(list.trackIds, hasLength(12));
    // Deleted on purpose: it stays gone.
    user.deletePlaylist(list);
    RecapPlaylist.makeDue(user, history, DateTime(2027, 1, 5));
    expect(user.playlists, isEmpty);
    // Asked for by hand, it is made again.
    expect(RecapPlaylist.make(user, history, 2026, force: true), isNotNull);
    expect(user.playlists, hasLength(1));
    await history.flush();
    await user.flush();
    final again = await ListeningHistory.load(File(p.join((await Directory.systemTemp.createTemp()).path, 'x.json')));
    expect(again.isEmpty, isTrue);
  });

  test('last year’s plays are kept into the next one', () async {
    final (_, history, _) = await open();
    final now = DateTime.now();
    history.record(song(2), DateTime(now.year - 2, 12, 30));
    history.record(song(1), DateTime(now.year - 1, 1, 2));
    history.record(song(3), now);
    expect(history.length, 2);
  });

  testWidgets('the recap page shows your numbers', (tester) async {
    SharedPreferences.setMockInitialValues({});
    late SettingsService settings;
    late UserLibrary user;
    late ListeningHistory history;
    await tester.runAsync(() async {
      settings = SettingsService(await SharedPreferences.getInstance());
      (user, history, _) = await open();
    });
    for (var n = 0; n < 12; n++) {
      for (var k = 0; k <= n; k++) {
        history.record(song(n), DateTime(2026, 4, 1 + k));
      }
    }
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<ListeningHistory>.value(value: history),
        ChangeNotifierProvider<UserLibrary>.value(value: user),
        ChangeNotifierProvider<SettingsService>.value(value: settings),
      ],
      child: const MaterialApp(home: RecapPage()),
    ));
    await tester.pump();
    expect(find.text('Your 2026 recap'), findsOneWidget);
    for (var i = 0; i < 7; i++) {
      await tester.tap(find.widgetWithIcon(IconButton, Icons.chevron_right_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(find.text('Your Top Songs 2026'), findsOneWidget);
    expect(find.text('Save as playlist'), findsOneWidget);
  });
}
