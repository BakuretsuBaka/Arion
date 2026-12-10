import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/song_details.dart';
import 'package:arion/services/square_cover.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/cover_dialog.dart';
import 'package:arion/ui/crop_dialog.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('a picture is cut to its middle square and kept small', () {
    final wide = img.Image(width: 3000, height: 1500);
    final out = img.decodeImage(squareCover(img.encodePng(wide))!)!;
    expect((out.width, out.height), (1000, 1000));
    final small = img.decodeImage(squareCover(img.encodePng(img.Image(width: 40, height: 90)))!)!;
    expect((small.width, small.height), (40, 40));
    expect(squareCover(img.encodePng(wide).sublist(0, 5)), isNull);
  });

  test('a given cover shows for the song and is remembered', () async {
    final dir = Directory.systemTemp.createTempSync('arion_cover');
    final user = await UserLibrary.load(directory: dir);
    final song = Track(id: 'soundcloud:1', title: 'a', origin: TrackOrigin.soundcloud, uri: 'ytdlp:x');
    expect(user.resolveForDisplay(song).artPath, isNull);
    await user.setCover(song.id, squareCover(img.encodePng(img.Image(width: 10, height: 10)))!);
    final path = user.resolveForDisplay(song).artPath!;
    expect(File(path).existsSync(), isTrue);
    expect(user.resolve(song).artPath, path);
    await user.flush();
    final again = await UserLibrary.load(directory: dir);
    expect(again.resolveForDisplay(song).artPath, path);
  });

  test('"A x B" gets the first artist’s photo when the pair has none', () async {
    final asked = <String>[];
    final details = SongDetails(
      get: (_) async => '{"data": [], "results": []}',
      spacing: Duration.zero,
      artistPhoto: (name) async {
        asked.add(name);
        return name == 'ZillaKami' ? 'https://example.com/z.jpg' : null;
      },
    );
    final song = Track(id: 'mailru:1', title: 'Wardog Anthem', artist: 'ZillaKami x SosMula', origin: TrackOrigin.mailru);
    expect(await details.listCover(song), 'https://example.com/z.jpg');
    expect(asked, ['ZillaKami x SosMula', 'ZillaKami']);
    expect(details.showsArtistPhoto(song), isTrue);
  });

  testWidgets('a cover found by searching is shown, then applied', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: Directory.systemTemp.createTempSync('arion_cover_ui'))))!;
    final library = LibraryService(user);
    final song = Track(id: 'soundcloud:2', title: 'b', origin: TrackOrigin.soundcloud, uri: 'ytdlp:y');
    final found = img.encodePng(img.Image(width: 60, height: 30));
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: library),
      ],
      child: MaterialApp(home: Scaffold(body: CoverDialog(track: song, find: (_) async => found))),
    ));
    FilledButton apply() => tester.widget<FilledButton>(find.byType(FilledButton));
    expect(apply().onPressed, isNull);
    Future<void> settle() async {
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump(const Duration(milliseconds: 25));
      }
    }

    await tester.tap(find.text('Search for a cover'));
    await settle();
    expect(find.byType(Image), findsOneWidget);
    expect(user.coverPath(song.id), isNull);
    await tester.tap(find.text('Apply'));
    await settle();
    expect(user.coverPath(song.id), isNotNull);
    await tester.pump(const Duration(seconds: 1));
    await settle();
    library.dispose();
  });

  testWidgets('dragging and zooming chooses the part of a picture', (tester) async {
    // Left half red, right half blue.
    final wide = img.Image(width: 200, height: 100);
    img.fillRect(wide, x1: 0, y1: 0, x2: 99, y2: 99, color: img.ColorRgb8(255, 0, 0));
    img.fillRect(wide, x1: 100, y1: 0, x2: 199, y2: 99, color: img.ColorRgb8(0, 0, 255));
    final picture = readPicture(img.encodePng(wide))!;
    Uint8List? cut;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => TextButton(
      onPressed: () async => cut = await cropPicture(context, picture),
      child: const Text('open'),
    ))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    // Pulling the picture to the right shows its left side.
    await tester.drag(find.byKey(const ValueKey('crop')), const Offset(1000, 0));
    await tester.pump();
    await tester.tap(find.text('Done'));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 25));
    }
    final out = img.decodeJpg(cut!)!;
    expect((out.width, out.height), (100, 100));
    final right = out.getPixel(95, 50);
    expect(right.r, greaterThan(200));
    expect(right.b, lessThan(60));
  });
}
