import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/radio_browser.dart';
import 'package:arion/ui/search_request.dart';
import 'package:arion/ui/tabs/radio_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Radio extends RadioBrowser {
  var asked = 0;
  @override
  Future<List<RadioCountry>> countries() async {
    if (asked++ == 0) throw Exception('no network');
    return const [];
  }

  @override
  Future<List<Track>> search(String query, {int limit = 50}) async => const [];

  @override
  Future<List<Track>> popular(String countryCode, {int limit = 50}) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('country names that failed are asked for again when you come back to Radio', (tester) async {
    SharedPreferences.setMockInitialValues({'offlineMode': true});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final radio = _Radio();
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('arion_radio_names')))!;
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    Widget page({required bool shown}) => MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            Provider<RadioBrowser>.value(value: radio),
            ChangeNotifierProvider.value(value: user),
          ],
          child: MaterialApp(home: Scaffold(body: TickerMode(enabled: shown, child: const RadioTab()))),
        );
    await tester.pumpWidget(page(shown: true));
    await tester.pump();
    expect(radio.asked, 1);
    await tester.pumpWidget(page(shown: false));
    await tester.pumpWidget(page(shown: true));
    await tester.pump();
    expect(radio.asked, 2);
  });

  testWidgets('tapped again in the bar, a station search is closed', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('arion_radio_again')))!;
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final requests = SearchRequests();
    addTearDown(requests.dispose);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        Provider<RadioBrowser>.value(value: _Radio()),
        ChangeNotifierProvider.value(value: user),
        Provider.value(value: requests),
      ],
      child: const MaterialApp(home: Scaffold(body: RadioTab())),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), 'jazz fm');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('No stations found for “jazz fm”.'), findsOneWidget);
    requests.restart('search');
    await tester.pumpAndSettle();
    expect(find.text('No stations found for “jazz fm”.'), findsOneWidget);
    requests.restart('radio');
    await tester.pumpAndSettle();
    expect(find.text('Genres'), findsOneWidget);
    expect(tester.widget<EditableText>(find.byType(EditableText)).controller.text, '');
  });
}
