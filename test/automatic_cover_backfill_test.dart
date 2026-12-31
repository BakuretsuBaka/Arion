import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:arion/services/artwork_cache.dart';
import 'package:arion/services/automatic_cover_backfill.dart';
import 'package:arion/services/cover_backfill.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'automatic checking defaults on, waits for idle, and persists checked files',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = SettingsService(prefs);
      final directory = await Directory.systemTemp.createTemp(
        'arion-auto-covers',
      );
      addTearDown(() => directory.delete(recursive: true));
      await File(
        'test/fixtures/cover_backfill.m4a',
      ).copy('${directory.path}/track.m4a');
      final user = await UserLibrary.load(directory: directory);
      final artwork = ArtworkCache(Directory('${directory.path}/art'));
      final library = LibraryService(user);
      addTearDown(() {
        library.dispose();
        artwork.dispose();
        user.dispose();
        settings.dispose();
      });
      await library.scan([directory.path]);
      expect(library.localTracks, hasLength(1));
      expect(settings.autoEmbedCovers, isTrue);
      settings.autoEmbedCovers = false;
      expect(SettingsService(prefs).autoEmbedCovers, isFalse);
      var requests = 0;
      final lookup = Completer<void>();
      final index = File('${directory.path}/cover_checks.json');
      AutomaticCoverBackfill scheduler() => AutomaticCoverBackfill(
        library,
        user,
        settings,
        artwork,
        index,
        startupDelay: const Duration(milliseconds: 20),
        idleDelay: const Duration(milliseconds: 120),
        fileInterval: const Duration(milliseconds: 10),
        catalog: CoverCatalog(
          request: (_) async {
            requests++;
            if (!lookup.isCompleted) lookup.complete();
            return http.Response('{"results":[]}', 200);
          },
        ),
      );
      final first = scheduler()..start();
      await Future<void>.delayed(const Duration(milliseconds: 140));
      expect(requests, 0);
      first.markInput();
      settings.autoEmbedCovers = true;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(requests, 0);
      await lookup.future.timeout(const Duration(seconds: 5));
      for (var i = 0; i < 100 && !await index.exists(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(jsonDecode(await index.readAsString()), hasLength(1));
      first.dispose();

      final reopened = scheduler()..start();
      try {
        await Future<void>.delayed(const Duration(milliseconds: 350));
        expect(requests, 1);
      } finally {
        reopened.dispose();
      }
    },
  );

  test('a cover that could not be looked up is tried again later by itself', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final directory = await Directory.systemTemp.createTemp('arion-cover-again');
    addTearDown(() => directory.delete(recursive: true));
    await File('test/fixtures/cover_backfill.m4a').copy('${directory.path}/track.m4a');
    final user = await UserLibrary.load(directory: directory);
    final artwork = ArtworkCache(Directory('${directory.path}/art'));
    final library = LibraryService(user);
    await library.scan([directory.path]);
    var down = true;
    var requests = 0;
    final backfill = AutomaticCoverBackfill(
      library,
      user,
      settings,
      artwork,
      File('${directory.path}/cover_checks.json'),
      startupDelay: Duration.zero,
      idleDelay: Duration.zero,
      fileInterval: const Duration(milliseconds: 10),
      retryAfter: const Duration(milliseconds: 600),
      catalog: CoverCatalog(request: (_) async {
        requests++;
        return down ? http.Response('', 503) : http.Response('{"results":[]}', 200);
      }),
    )..start();
    addTearDown(() async {
      backfill.dispose();
      await backfill.flush();
      library.dispose();
      artwork.dispose();
      user.dispose();
      settings.dispose();
    });
    for (var i = 0; i < 200 && requests == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final failed = requests;
    expect(failed, greaterThan(0));
    down = false;
    for (var i = 0; i < 300 && requests == failed; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(requests, greaterThan(failed));
  });
}
