import 'dart:io';

import 'package:arion/core/play_context.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/playlist_actions.dart';
import 'package:arion/ui/tabs/for_you_tab.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _IdlePlayer extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  @override
  bool canPlay(Track track) => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('an album from Recently played has a right-click menu', (tester) async {
    late Directory dir;
    late UserLibrary user;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('arion_context_menu');
      user = await UserLibrary.load(directory: dir);
    });
    final song = Track(id: 'saavn:one', title: 'one', origin: TrackOrigin.saavn, uri: 'https://example.invalid/one.mp3');
    user.createPlaylist('Evening', tracks: [song]);
    final album = PlayContext.collection(title: 'Made Up Album', subtitle: 'Made Up Band', isAlbum: true, tracks: [song]);
    final songs = LibraryService(user);
    final player = _IdlePlayer();
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<UserLibrary>.value(value: user),
        ChangeNotifierProvider<LibraryService>.value(value: songs),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<SettingsService>.value(value: settings),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => GestureDetector(
              onSecondaryTapUp: (d) => showPlayContextMenu(context, album, d.globalPosition),
              child: const Text('tile'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('tile'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Add to playlist'), findsOneWidget);
    expect(find.text('Play next'), findsOneWidget);
    await tester.tapAt(const Offset(1, 500));
    await tester.pumpAndSettle();

    // A playlist right-clicked gets the small menu at the pointer too, not the
    // sheet a long press opens.
    final playlist = user.playlists.single;
    final context = tester.element(find.text('tile'));
    showPlaylistMenu(context, playlist, at: const Offset(100, 100)).ignore();
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenuItem<VoidCallback>), findsWidgets);
    expect(find.byType(BottomSheet), findsNothing);
    await tester.tapAt(const Offset(700, 500));
    await tester.pumpAndSettle();
    showPlaylistMenu(context, playlist).ignore();
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    songs.dispose();
    player.dispose();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 5));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    }
    user.dispose();
    await tester.runAsync(() => dir.delete(recursive: true));
  });
}
