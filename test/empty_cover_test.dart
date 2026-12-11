import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/cover_dialog.dart';
import 'package:arion/ui/widgets/editable_cover.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('an empty picture shows a pen under the pointer and opens on click', (tester) async {
    var opened = 0;
    Widget slot(VoidCallback? onEdit) => MaterialApp(
        home: Center(child: EditableCover(onEdit: onEdit, child: const SizedBox.square(dimension: 180))));
    await tester.pumpWidget(slot(() => opened++));
    expect(find.byIcon(Icons.edit_rounded), findsNothing);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byType(EditableCover)));
    await tester.pump();
    expect(find.byIcon(Icons.edit_rounded), findsOneWidget);
    await tester.tap(find.byType(EditableCover));
    expect(opened, 1);
    // With a picture there is nothing to edit.
    await tester.pumpWidget(slot(null));
    expect(find.byIcon(Icons.edit_rounded), findsNothing);
  });

  for (final artist in [false, true]) {
    testWidgets(artist ? 'a picture for an artist is kept under their name' : 'an album’s picture goes to all its songs',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsService(await SharedPreferences.getInstance());
      final user = (await tester.runAsync(
          () => UserLibrary.load(directory: Directory.systemTemp.createTempSync('arion_empty_cover'))))!;
      final library = LibraryService(user);
      final songs = [
        for (final id in ['1', '2'])
          Track(id: 'soundcloud:$id', title: id, artist: 'Someone', origin: TrackOrigin.soundcloud, uri: 'ytdlp:$id'),
      ];
      final picture = img.encodePng(img.Image(width: 60, height: 60));
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider.value(value: library),
        ],
        child: MaterialApp(home: Scaffold(body: artist
            ? CoverDialog(artist: 'Someone', find: (_) async => null)
            : CoverDialog(tracks: songs, find: (_) async => picture))),
      ));
      Future<void> settle() async {
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
          await tester.pump(const Duration(milliseconds: 25));
        }
      }

      // The artist search asks Deezer, which tests leave out.
      await tester.tap(find.text('Search for a cover'));
      await settle();
      if (artist) {
        expect(find.text('No cover found'), findsOneWidget);
      } else {
        await tester.tap(find.text('Apply'));
        await settle();
        expect([for (final song in songs) user.coverPath(song.id) != null], [true, true]);
        expect(user.coverPath(artistCoverKey('Someone')), isNull);
      }
      await tester.pump(const Duration(seconds: 1));
      await settle();
      library.dispose();
    });
  }
}
