import 'dart:io';

import 'package:arion/l10n/tr.dart';
import 'package:arion/services/device_sync.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/sync_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:arion/services/player.dart';

class _Player extends ChangeNotifier implements PlayerService {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  testWidgets('a server is set up and left again, on a small phone in German', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 5000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Lang.set('de', 'de');
    addTearDown(() => Lang.set('en', 'en'));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = Directory.systemTemp.createTempSync('arion_sync_page');
    addTearDown(() => dir.deleteSync(recursive: true));
    var invite = '';
    late DeviceSyncService sync;
    late UserLibrary user;
    await tester.runAsync(() async {
      user = await UserLibrary.load(directory: dir);
      sync = DeviceSyncService(
        directory: dir, user: user, library: LibraryService(user), settings: settings,
        folders: () => [], incoming: () => dir.path, deviceName: 'Mein Telefon', discovery: false,
        serverClient: MockClient((request) async {
          invite = request.headers['x-arion-invite'] ?? invite;
          return http.Response(invite == 'RIGHT' ? '{}' : 'invite', invite == 'RIGHT' || request.url.queryParameters['do'] == 'hello' ? 200 : 403,
              headers: {'x-arion-sync': '1'});
        }),
      );
      await sync.start();
    });
    Future<void> tap(String text) async {
      await tester.ensureVisible(find.text(text));
      await tester.runAsync(() async {
        await tester.tap(find.text(text));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: sync),
        ChangeNotifierProvider<PlayerService>(create: (_) => _Player()),
      ],
      child: MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)), child: child!),
        home: const SyncPage(),
      ),
    ));
    await tap('Server verwenden');
    await tester.enterText(find.byType(TextField).first, 'example.com/arion');
    await tester.enterText(find.byType(TextField).last, 'WRONG');
    await tap('Verbinden');
    expect(find.textContaining('Einladungscode ist ungültig'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'RIGHT');
    await tap('Verbinden');
    expect(find.text(sync.server.box!.recoveryCode), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Fertig'));
    await tester.pumpAndSettle();
    expect(find.text('example.com'), findsOneWidget);
    await tap('Trennen');
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(FilledButton, 'Trennen'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    expect(sync.server.box, isNull);
    expect(find.text('Server verwenden'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.runAsync(sync.stop);
  });
}
