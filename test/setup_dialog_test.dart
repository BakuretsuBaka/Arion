import 'dart:io';

import 'package:arion/services/library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/archive.dart';
import 'package:arion/sources/audius.dart';
import 'package:arion/sources/bandcamp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/mailru.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/saavn.dart';
import 'package:arion/sources/soundcloud.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:arion/ui/playlist_import_page.dart';
import 'package:arion/ui/setup_dialog.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Notes what it was asked to scan instead of reading the disk.
class _Library extends LibraryService {
  _Library(super.user);

  List<String>? scanned;

  @override
  Future<void> scan(List<String> folders) async => scanned = folders;
}

Future<_Library> _library(WidgetTester tester) async => _Library((await tester.runAsync(
    () => UserLibrary.load(directory: Directory.systemTemp.createTempSync('arion_setup'))))!);

Future<SettingsService> _open(WidgetTester tester, {required bool phone, Key? boundary, SettingsService? existing, LibraryService? library}) async {
  final settings = existing ?? SettingsService(await SharedPreferences.getInstance())..setupPending = true;
  final ytdlp = YtDlp();
  final sources = <OnlineSource>[
    SaavnSource(), YouTubeMusicSource(), SoundCloudSource(ytdlp), ArchiveSource(), MusifySource(),
    KhinsiderSource(), BandcampSource(), AudiusSource(), MailRuSource(),
  ];
  library ??= await _library(tester);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        Provider<List<OnlineSource>>.value(value: sources),
        ChangeNotifierProvider<LibraryService>.value(value: library),
      ],
      child: RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(brightness: Brightness.dark, colorSchemeSeed: settings.accent),
          home: Scaffold(body: Builder(builder: (context) => TextButton(
            onPressed: () => showDialog<void>(context: context, barrierDismissible: false, builder: (_) => SetupDialog(phone: phone)),
            child: const Text('open'),
          ))),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return settings;
}

void main() {
  testWidgets('on iPhone no folder outside Arion’s own can be added', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _open(tester, phone: true);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    final add = find.ancestor(of: find.text('Add music folder'), matching: find.byType(ListTile));
    expect(tester.widget<ListTile>(add).enabled, defaultTargetPlatform != TargetPlatform.iOS);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.android}));

  testWidgets('skipping the setup keeps every default', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = await _open(tester, phone: true);
    await tester.tap(find.text('Mail.ru'));
    await tester.pump();
    await tester.tap(find.text('Skip setup'));
    await tester.pumpAndSettle();
    expect(find.byType(SetupDialog), findsNothing);
    expect(settings.setupPending, isFalse);
    expect(settings.sourceEnabled('mailru'), isTrue);
    expect(settings.podcasts, isTrue);
  });

  testWidgets('the back button goes back a question', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _open(tester, phone: true);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 6'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Welcome to Arion'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SetupDialog), findsOneWidget);
  });

  testWidgets('finishing the setup saves the answers', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = await _open(tester, phone: true);
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.text('Mail.ru'));
    await tap(find.text('Next'));
    expect(find.text('Add music folder'), findsOneWidget);
    await tap(find.text('Next'));
    await tap(find.text('No, just music'));
    await tap(find.text('Next'));
    await tap(find.text('Not really'));
    await tap(find.text('Next'));
    await tap(find.text('No, don’t keep it'));
    await tap(find.text('Next'));
    await tap(find.text('Light'));
    await tap(find.text('Download on Wi-Fi only'));
    // Nothing is saved before the end.
    expect(settings.podcasts, isTrue);
    await tap(find.text('Next'));
    expect(find.text('You’re all set :)'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('Skip setup'), findsNothing);
    expect(find.text('Import a playlist'), findsOneWidget);
    expect(find.text('Import from a backup'), findsOneWidget);
    await tap(find.text('Start listening'));
    expect(find.byType(SetupDialog), findsNothing);
    expect(settings.setupPending, isFalse);
    expect(settings.sourceEnabled('mailru'), isFalse);
    expect(settings.sourceEnabled('saavn'), isTrue);
    expect(settings.podcasts, isFalse);
    expect(settings.barPages(wide: false), isNot(contains('radio')));
    expect(settings.barPages(wide: true), isNot(contains('radio')));
    expect(settings.recordHistory, isFalse);
    expect(settings.smartPlaylists, isFalse);
    expect(settings.themeMode, ThemeMode.light);
    expect(settings.wifiOnlyDownloads, isTrue);
  });

  testWidgets('importing a playlist leaves the setup for the import page', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = await _open(tester, phone: true);
    for (var step = 0; step < 6; step++) {
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(find.text('Import a playlist'));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    await tester.tap(find.text('Import a playlist'));
    // The page itself needs the player; that it was opened is what matters here.
    Route<void>? top;
    navigator.popUntil((route) {
      top = route as Route<void>;
      return true;
    });
    expect(top, isA<MaterialPageRoute<void>>());
    expect(((top! as MaterialPageRoute<void>).builder(navigator.context)), isA<PlaylistImportPage>());
    await tester.pumpWidget(const SizedBox());
    expect(find.byType(SetupDialog), findsNothing);
    expect(settings.setupPending, isFalse);
  });

  testWidgets('a changed music folder list is saved and scanned', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final library = await _library(tester);
    final settings = await _open(tester, phone: false, library: library);
    final folder = settings.libraryFolders.single;
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove folder'));
    await tester.pumpAndSettle();
    expect(settings.libraryFolders, [folder]); // not before the end
    for (var step = 1; step < 6; step++) {
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
    }
    expect(settings.libraryFolders, isEmpty);
    expect(library.scanned, [settings.downloadFolder]);
  });
}
