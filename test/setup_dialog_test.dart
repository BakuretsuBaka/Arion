import 'package:arion/services/settings.dart';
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
import 'package:arion/ui/setup_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<SettingsService> _open(WidgetTester tester, {required bool phone, Key? boundary, SettingsService? existing}) async {
  final settings = existing ?? SettingsService(await SharedPreferences.getInstance())..setupPending = true;
  final ytdlp = YtDlp();
  final sources = <OnlineSource>[
    SaavnSource(), YouTubeMusicSource(), SoundCloudSource(ytdlp), ArchiveSource(), MusifySource(),
    KhinsiderSource(), BandcampSource(), AudiusSource(), MailRuSource(),
  ];
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        Provider<List<OnlineSource>>.value(value: sources),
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
    expect(find.text('You’re all set'), findsOneWidget);
    expect(find.text('Skip setup'), findsNothing);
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
}
