import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/genre_lookup.dart';
import 'package:arion/ui/edit_track_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the metadata editor shows the genres the app shows, found online or in the file', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-edit-genres');
    addTearDown(() => dir.deleteSync(recursive: true));
    Track song(String title, {List<String> genres = const []}) =>
        Track(id: 'local:/m/$title.mp3', title: title, artist: 'Some Band', origin: TrackOrigin.local, genres: genres, path: '/m/$title.mp3');
    final found = song('Found online');
    File('${dir.path}/genres.json').writeAsStringSync(jsonEncode({
      GenreLookup.key(found): {'g': ['Rock', 'Metal'], 'at': DateTime.now().millisecondsSinceEpoch},
    }));
    final lookup = GenreLookup(File('${dir.path}/genres.json'));
    await tester.runAsync(lookup.load);
    GenreLookup.shared = lookup;
    addTearDown(() => GenreLookup.shared = null);

    Future<String> shown(Track t) async {
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (context) => TextButton(onPressed: () => editTrackMetadata(context, t, t.path!), child: const Text('edit'))),
      ));
      await tester.tap(find.text('edit'));
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.widgetWithText(TextField, 'Rock, Metal').evaluate().isEmpty
          ? find.byType(TextField).at(3)
          : find.widgetWithText(TextField, 'Rock, Metal'));
      final text = field.controller!.text;
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      return text;
    }

    expect(await shown(found), 'Rock, Metal');
    // Its own genres come first, all of them.
    expect(await shown(song('In the file', genres: const ['Jazz', 'Blues', 'Soul', 'Funk'])), 'Jazz, Blues, Soul, Funk');
    expect(await shown(song('Nothing known')), '');
  });
}
