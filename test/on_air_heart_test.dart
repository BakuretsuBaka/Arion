import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/widgets/live_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Source extends OnlineSource {
  @override
  String get id => 'saavn';
  @override
  String get name => 'Saavn';
  @override
  String get description => '';
  @override
  IconData get icon => Icons.music_note;
  @override
  Future<List<OnlineResult>> search(String query) async => [
    OnlineResult(title: 'A Song', subtitle: 'Some Band', kind: ResultKind.track,
        track: Track(id: 'saavn:1', title: 'A Song', artist: 'Some Band', origin: TrackOrigin.saavn, uri: 'https://example.com/a.mp3')),
  ];
}

void main() {
  testWidgets('a song liked off the radio stays red in another or a reopened player', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final dir = await tester.runAsync(() => Directory.systemTemp.createTemp('arion_onair'));
    addTearDown(() => dir!.delete(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir!)))!;
    final settings = SettingsService(await SharedPreferences.getInstance());

    Widget players(int count, [int key = 0]) => MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: settings),
        Provider<List<OnlineSource>>.value(value: [_Source()]),
      ],
      child: MaterialApp(theme: ThemeData(splashFactory: NoSplash.splashFactory), home: Scaffold(key: ValueKey(key), body: Column(children: [
        for (var i = 0; i < count; i++) const LiveStatus(title: 'Some Band - A Song'),
      ]))),
    );

    await tester.pumpWidget(players(2));
    await tester.tap(find.byIcon(Icons.favorite_border_rounded).first);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.favorite_rounded), findsNWidgets(2));
    // The message with its Undo button goes away by itself.
    expect(find.byType(SnackBar), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    await tester.pumpWidget(players(1, 1));
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.favorite_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
  });
}
