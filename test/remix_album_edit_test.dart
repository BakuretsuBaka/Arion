import 'dart:io';

import 'package:arion/core/remix.dart';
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
  testWidgets('renaming an album of remixes changes the remixes themselves', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('arion_remix_album')))!;
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final LibraryService library = _Library(user);
    final settings = SettingsService(await SharedPreferences.getInstance());
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    final original = Track(id: 'local:/m/a.ogg', title: 'a', artist: 'One', album: 'Old', origin: TrackOrigin.local, path: '/m/a.ogg');
    final remix = Track(id: 'remix:feed01', title: 'a (Remix)', artist: 'One', album: 'Remixes', origin: TrackOrigin.remix, remix: Remix(original, const RemixFx(bass: 3)));
    user.saveRemix(remix);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: player),
        ChangeNotifierProvider.value(value: settings),
      ],
      child: MaterialApp(home: Scaffold(body: Builder(builder: (context) => TextButton(
        onPressed: () => editAlbum(context, 'Remixes', [(user.stored(remix.id)!, '')]),
        child: const Text('edit'),
      )))),
    ));
    await tester.tap(find.text('edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Night mixes');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(user.stored(remix.id)!.album, 'Night mixes');
    expect(user.hasAppEdit(remix.id), isFalse);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(user.resolve(user.stored(remix.id)!).album, 'Remixes');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
  });
}
