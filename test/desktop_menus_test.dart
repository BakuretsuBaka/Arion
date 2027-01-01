import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/widgets/add_to_playlist_sheet.dart';
import 'package:arion/ui/widgets/pointer_popup.dart';
import 'package:arion/ui/widgets/track_actions.dart' show showAddToPlaylist;
import 'package:arion/ui/widgets/sleep_timer.dart';
import 'package:arion/services/player.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _IdlePlayer extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  @override
  get current => null;
  @override
  bool get sleepActive => false;
  Duration? set;
  @override
  void setSleepTimer(Duration? after, {bool endOfSong = false}) => set = after;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('on a computer the sleep timer opens by the mouse, not as a sheet', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    watchPointer();
    final player = _IdlePlayer();
    await tester.pumpWidget(ChangeNotifierProvider<PlayerService>.value(
      value: player,
      child: MaterialApp(home: Scaffold(body: Align(alignment: const Alignment(0.2, -0.6), child: Builder(builder: (context) => TextButton(
        onPressed: () => showSleepTimer(context),
        child: const Text('open'),
      ))))),
    ));
    final click = tester.getCenter(find.text('open'));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    // A corner of the menu is at the mouse, whichever side had the room.
    final entry = tester.getRect(find.ancestor(of: find.text('5 minutes'), matching: find.byType(PopupMenuItem<VoidCallback>)));
    expect([(entry.left - click.dx).abs(), (entry.right - click.dx).abs()].reduce((a, b) => a < b ? a : b), lessThan(12));
    expect((entry.top - click.dy).abs(), lessThan(12));
    await tester.tap(find.text('5 minutes'));
    await tester.pumpAndSettle();
    expect(player.set, const Duration(minutes: 5));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a panel by the mouse stays inside the window', (tester) async {
    watchPointer();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Align(alignment: Alignment.bottomRight, child: Builder(builder: (context) => TextButton(
      onPressed: () => showAtPointer<void>(context, width: 340, builder: (_) => const SizedBox(height: 420, child: Text('panel'))),
      child: const Text('open'),
    ))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final box = tester.getRect(find.byType(CustomSingleChildLayout).last);
    final panel = tester.getRect(find.ancestor(of: find.text('panel'), matching: find.byType(Material)).first);
    expect(panel.size, const Size(340, 420));
    expect(box.contains(panel.topLeft) && box.contains(panel.bottomRight - const Offset(1, 1)), isTrue);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('panel'), findsNothing);
  });

  testWidgets('on a computer "Add to playlist" is a panel by the mouse and still adds', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    watchPointer();
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('arion_desktop_add')))!;
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final list = user.createPlaylist('Evening');
    final song = Track(id: 'saavn:one', title: 'one', origin: TrackOrigin.saavn, uri: 'https://example.invalid/one.mp3');
    final library = LibraryService(user);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<UserLibrary>.value(value: user),
        ChangeNotifierProvider<LibraryService>.value(value: library),
      ],
      child: MaterialApp(home: Scaffold(body: Builder(builder: (context) => TextButton(
        onPressed: () => showAddToPlaylist(context, [song]),
        child: const Text('open'),
      )))),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.getSize(find.byType(AddToPlaylistSheet)), const Size(340, 420));
    await tester.tap(find.text('Evening'));
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(list.trackIds, [song.id]);
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
  });
}
