import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/playlist_actions.dart';
import 'package:arion/ui/playlist_import_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Track _song(String n, {String from = 'saavn', String artist = 'Band'}) =>
    Track(id: '$from:$n', title: n, artist: artist, origin: TrackOrigin.saavn, uri: 'https://a.invalid/$n');

class _Source extends OnlineSource {
  List<Track> songs = [];
  @override
  String get id => 'made-up';
  @override
  String get name => 'MadeUp';
  @override
  String get description => '';
  @override
  IconData get icon => Icons.public;
  @override
  Future<List<OnlineResult>> search(String query) async => const [];
  @override
  Future<List<Track>> expand(OnlineResult r) async => r.collectionId == '7' ? songs : const [];
}

class _Player extends ChangeNotifier implements PlayerService {
  @override
  Track? get current => null;
  @override
  bool get playing => false;
  @override
  bool get offlineMode => false;
  @override
  bool isOn(Object? context) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('new songs leave out those already there, also from another source', () {
    final mine = [_song('A'), _song('B', from: 'other')];
    final found = newSongs(mine, [_song('A'), _song('B'), _song('C'), _song('C', from: 'x'), _song('B', from: 'y', artist: 'Else')], {for (final t in mine) t.id});
    expect([for (final t in found) '${t.id} ${t.artist}'], ['saavn:C Band', 'y:B Else']);
  });

  test('another recording of the same name is new', () {
    Track song(String id, int seconds) => _song('A').copyWith(id: id, duration: Duration(seconds: seconds));
    final found = newSongs([song('saavn:1', 200)], [song('x:copy', 203), song('saavn:long', 320), song('y:long', 322)], {'saavn:1'});
    expect([for (final t in found) t.id], ['saavn:long']);
  });

  testWidgets('a saved online playlist offers what it has now', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion_new_songs');
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final library = LibraryService(user);
    addTearDown(library.dispose);
    final source = _Source()..songs = [_song('A'), _song('B'), _song('C')];
    final pl = user.createPlaylist('Mix', tracks: [_song('A')], savedFrom: 'MadeUp:7');
    final own = user.createPlaylist('Mine', tracks: [_song('A')]);
    late BuildContext page;
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider<PlayerService>.value(value: _Player()),
        Provider<List<OnlineSource>>.value(value: [source]),
      ],
      child: MaterialApp(home: Scaffold(body: Builder(builder: (context) {
        page = context;
        return const SizedBox.expand();
      }))),
    ));
    showPlaylistMenu(page, own).ignore();
    await tester.pumpAndSettle();
    expect(find.text('Check for new songs'), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    showPlaylistMenu(page, pl).ignore();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Check for new songs'));
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNWidgets(2));
    await tester.tap(find.widgetWithText(CheckboxListTile, 'B'));
    await tester.pump();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(pl.trackIds, ['saavn:A', 'saavn:C']);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
  });

  testWidgets('a dropped playlist file is read, and a song not found can be searched', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion_dropped_list');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/My_list.m3u')..writeAsStringSync('#EXTM3U\n#EXTINF:200,Nobody - Nowhere\n/gone/nowhere.mp3\n');
    expect(PlaylistImportPage.reads(file.path), isTrue);
    expect(PlaylistImportPage.reads('/a/b.pdf'), isFalse);
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    SharedPreferences.setMockInitialValues({'podcasts': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final library = LibraryService(user);
    addTearDown(library.dispose);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider<PlayerService>.value(value: _Player()),
        Provider<List<OnlineSource>>.value(value: [_Source()]),
      ],
      child: MaterialApp(home: PlaylistImportPage(file: file)),
    ));
    for (var i = 0; i < 20 && find.textContaining('Not found').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.textContaining('Not found'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Nowhere'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.widgetWithText(TextField, 'Nobody Nowhere'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
  });
}
