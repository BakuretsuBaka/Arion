import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/tabs/genres_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

void main() {
  testWidgets('the Genres tab shows a tile for each genre with its song count', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-genres-tab');
    addTearDown(() => dir.deleteSync(recursive: true));
    Track song(String id, List<String> genres) =>
        Track(id: id, title: 'Song $id', artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://x.invalid/$id', genres: genres);
    final songs = [song('1', ['Pop']), song('2', ['Pop']), song('3', ['Hip-Hop/Rap']), song('4', [])];
    File(p.join(dir.path, 'library.json')).writeAsStringSync(jsonEncode({
      'tracks': {for (final s in songs) s.id: s.toJson()},
      'liked': {for (final s in songs) s.id: 1},
    }));
    final library = LibraryService((await tester.runAsync(() => UserLibrary.load(directory: dir)))!);

    Future<void> show(String query) => tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: library,
        child: MaterialApp(home: Scaffold(body: GenresTab(onGoOnline: () {}, query: query))),
      ),
    );

    await show('');
    expect(find.text('Pop'), findsOneWidget);
    expect(find.text('Hip-Hop/Rap'), findsOneWidget);
    expect(find.text('2 songs'), findsOneWidget);
    expect(find.text('1 song'), findsOneWidget);

    // Painted on the tile itself, so it goes away with its tab.
    expect(find.byType(Ink), findsNothing);

    await show('hip');
    expect(find.text('Pop'), findsNothing);
    expect(find.text('Hip-Hop/Rap'), findsOneWidget);
    await show('zzz');
    expect(find.text('No genres found'), findsOneWidget);
  });
}
