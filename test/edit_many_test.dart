import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/ui/edit_track_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> stop() async {}
}

/// The real one rescans on another isolate, which a widget test can't wait for.
class _Library extends LibraryService {
  _Library(super.user);
  @override
  Future<void> scan(List<String> folders) async {}
}

void main() {
  testWidgets('several songs get a new album at once, each keeping the rest, with Undo', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('arion_many')))!;
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final LibraryService library = _Library(user);
    final settings = SettingsService(await SharedPreferences.getInstance());
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    // A format Arion can't write tags into: the changes stay in Arion.
    Track song(String title, String artist) =>
        Track(id: 'local:/m/$title.ogg', title: title, artist: artist, album: 'Old', origin: TrackOrigin.local, path: '/m/$title.ogg');
    final songs = [song('a', 'One'), song('b', 'Two')];
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: player),
        ChangeNotifierProvider.value(value: settings),
      ],
      child: MaterialApp(home: Scaffold(body: Builder(builder: (context) => TextButton(
        onPressed: () => editManyMetadata(context, [for (final t in songs) (t, t.path!)]),
        child: const Text('edit'),
      )))),
    ));
    await tester.tap(find.text('edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(1), 'New');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    (String, String, String) now(Track t) => (user.resolve(t).title, user.resolve(t).artist, user.resolve(t).album);
    expect(songs.map(now), [('a', 'One', 'New'), ('b', 'Two', 'New')]);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(songs.map(now), [('a', 'One', 'Old'), ('b', 'Two', 'Old')]);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
  });
}
