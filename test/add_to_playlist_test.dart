import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/widgets/track_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

Track _song(String n) => Track(id: 'saavn:$n', title: n, origin: TrackOrigin.saavn, uri: 'https://example.invalid/$n.mp3');

void main() {
  testWidgets('ticks show where a song is; Done adds and removes several at once', (tester) async {
    late Directory dir;
    late UserLibrary user;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('arion_add_sheet');
      user = await UserLibrary.load(directory: dir);
    });
    final song = _song('one');
    final has = user.createPlaylist('Evening', tracks: [song]);
    final road = user.createPlaylist('Road trip', tracks: [_song('two')]);
    final gym = user.createPlaylist('Gym');
    final songs = LibraryService(user);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<UserLibrary>.value(value: user),
        ChangeNotifierProvider<LibraryService>.value(value: songs),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(builder: (context) => TextButton(onPressed: () => showAddToPlaylist(context, [song]), child: const Text('open'))),
        ),
      ),
    ));
    Future<void> open() async {
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    await open();
    // Liked Songs has the heart; it is not offered here.
    expect(find.text('Liked Songs'), findsNothing);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'road');
    await tester.pumpAndSettle();
    expect(find.text('Gym'), findsNothing);
    await tester.tap(find.text('Road trip'));
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gym'));
    await tester.tap(find.text('Evening'));
    await tester.pump();
    // Nothing changes before Done.
    expect([has.trackIds.length, road.trackIds.length, gym.trackIds.length], [1, 1, 0]);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect([has.trackIds, road.trackIds, gym.trackIds], [<String>[], ['saavn:two', song.id], [song.id]]);
    expect(find.text('Playlists updated'), findsOneWidget);

    // Swiped away, nothing changes.
    await open();
    await tester.tap(find.text('Gym'));
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(gym.trackIds, [song.id]);

    songs.dispose();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(seconds: 5));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    }
    user.dispose();
    await tester.runAsync(() => dir.delete(recursive: true));
  });
}
