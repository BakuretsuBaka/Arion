import 'dart:async';
import 'dart:io';

import 'package:arion/core/request_cancellation.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/tabs/search_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CollectionsSource extends OnlineSource {
  _CollectionsSource(this.id);

  @override
  final String id;
  @override
  String get name => id;
  @override
  String get description => id;
  @override
  IconData get icon => Icons.album;

  final pending = <String, Completer<List<OnlineResult>>>{};
  final cancellations = <String, RequestCancellation?>{};

  @override
  Future<List<OnlineResult>> search(String query) async => const [];

  @override
  Future<List<OnlineResult>> searchAlbums(String query) {
    cancellations[query] = RequestCancellation.current;
    return pending.putIfAbsent(query, Completer<List<OnlineResult>>.new).future;
  }

  void answer(String query, String title) {
    pending[query]!.complete([
      OnlineResult(
        title: title,
        subtitle: '',
        kind: ResultKind.collection,
        collectionId: title,
      ),
    ]);
  }
}

void main() {
  testWidgets(
    'a fast source renders while a slow one is pending and obsolete results are ignored',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'arion-search-progress',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final user = (await tester.runAsync(
        () => UserLibrary.load(directory: directory),
      ))!;
      final library = LibraryService(user);
      addTearDown(library.dispose);
      final fast = _CollectionsSource('fast-test');
      final slow = _CollectionsSource('slow-test');

      SharedPreferences.setMockInitialValues({'podcasts': false, 'smartPlaylists': false});
      final settings = SettingsService(await SharedPreferences.getInstance());
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: library),
            Provider<List<OnlineSource>>.value(value: [fast, slow]),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SearchTab(initialQuery: 'first-query-fixture'),
            ),
          ),
        ),
      );
      await tester.pump();
      fast.answer('first-query-fixture', 'Fast album');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Fast album'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      await tester.enterText(find.byType(EditableText), 'second-query-fixture');
      await tester.pump(const Duration(milliseconds: 500));
      expect(slow.cancellations['first-query-fixture']?.isCancelled, isTrue);
      slow.answer('first-query-fixture', 'Obsolete album');
      fast.answer('second-query-fixture', 'New album');
      slow.answer('second-query-fixture', 'Slow new album');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('New album'), findsOneWidget);
      expect(find.text('Obsolete album'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      await tester.pumpWidget(const SizedBox());
    },
  );
}
