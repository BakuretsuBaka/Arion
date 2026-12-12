import 'dart:io';

import 'package:arion/services/library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/tabs/search_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Recording extends OnlineSource {
  final queries = <String>[];
  @override
  String get id => 'recording-test';
  @override
  String get name => id;
  @override
  String get description => id;
  @override
  IconData get icon => Icons.album;
  @override
  Future<List<OnlineResult>> search(String query) async {
    queries.add(query);
    return const [];
  }
}

void main() {
  testWidgets('a pasted link is not also searched for as words', (tester) async {
    final directory = Directory.systemTemp.createTempSync('arion-search-link');
    addTearDown(() => directory.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: directory)))!;
    final library = LibraryService(user);
    addTearDown(library.dispose);
    final source = _Recording();
    SharedPreferences.setMockInitialValues({'podcasts': false, 'smartPlaylists': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: library),
          Provider<List<OnlineSource>>.value(value: [source]),
        ],
        child: const MaterialApp(home: Scaffold(body: SearchTab())),
      ),
    );
    await tester.pump();

    for (final link in ['https://example.com/a/song.mp3', 'https://vimeo.com/123456', 'https://www.youtube.com/watch?v=abc']) {
      await tester.enterText(find.byType(EditableText), link);
      await tester.pump(const Duration(milliseconds: 700));
    }
    expect(source.queries, isEmpty);

    await tester.enterText(find.byType(EditableText), 'plain words');
    await tester.pump(const Duration(milliseconds: 700));
    expect(source.queries, ['plain words']);

    await tester.pumpWidget(const SizedBox());
  });
}
