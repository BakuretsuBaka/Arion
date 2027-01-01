import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/artist_images.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/blocked_artists_page.dart';
import 'package:arion/ui/tabs/albums_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoPlayer extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  @override
  Future<void> blocksChanged() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _NoPhotos extends ChangeNotifier implements ArtistImageService {
  @override
  String? cachedPathFor(String name) => null;
  @override
  String? pathFor(String name) => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  test('following an artist is kept, not tied to case, and goes into a backup', () async {
    final dir = await Directory.systemTemp.createTemp('arion_follow');
    addTearDown(() => dir.delete(recursive: true));
    final user = await UserLibrary.load(directory: dir);
    expect(user.isFollowing('Some Band'), isFalse);
    var told = 0;
    user.addListener(() => told++);
    user.follow('Some Band');
    user.follow('some band ');
    expect(told, 1);
    expect(user.isFollowing('SOME BAND'), isTrue);
    expect(user.followedArtists, ['Some Band']);
    user.follow('Another');

    final json = jsonEncode(await user.exportData());
    final back = await UserLibrary.load(directory: await Directory.systemTemp.createTemp('arion_follow2'));
    await back.importData(jsonDecode(json) as Map<String, dynamic>);
    expect(back.followedArtists, ['Another', 'Some Band']);

    // A backup can say anything: only names count.
    final odd = await UserLibrary.load(directory: await Directory.systemTemp.createTemp('arion_follow3'));
    await odd.importData({
      'followedArtists': {'a': 'Real', 'b': 7, 'c': '   ', 'd': 'x' * 500},
    });
    expect(odd.followedArtists, ['Real']);

    user.unfollow('some BAND');
    expect(user.isFollowing('Some Band'), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final again = await UserLibrary.load(directory: dir);
    expect(again.followedArtists, ['Another']);
    for (final u in [user, back, odd, again]) {
      u.dispose();
    }
  });

  testWidgets('blocked artists are listed and can be allowed again', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion_blocked');
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    user.setBlocked('Loud Band', true);
    expect(user.blocksCredit('Someone & Loud Band'), isTrue);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<UserLibrary>.value(value: user),
        ChangeNotifierProvider<PlayerService>.value(value: _NoPlayer()),
        ChangeNotifierProvider<ArtistImageService>.value(value: _NoPhotos()),
      ],
      child: const MaterialApp(home: BlockedArtistsPage()),
    ));
    await tester.tap(find.text('Allow'));
    await tester.pump();
    expect(user.isBlocked('Loud Band'), isFalse);
    expect(find.textContaining('No artist is blocked'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
  });

  testWidgets('the Artists list can show only the artists you follow', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = Directory.systemTemp.createTempSync('arion_follow_tab');
    addTearDown(() => dir.deleteSync(recursive: true));
    Track song(String id, String artist) =>
        Track(id: id, title: 'Song $id', artist: artist, origin: TrackOrigin.saavn, uri: 'https://x.invalid/$id');
    final songs = [song('1', 'Alpha'), song('2', 'Beta'), song('3', 'Gamma')];
    File(p.join(dir.path, 'library.json')).writeAsStringSync(jsonEncode({
      'tracks': {for (final s in songs) s.id: s.toJson()},
      'liked': {for (final s in songs) s.id: 1},
    }));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final library = LibraryService(user);
    user.follow('beta');

    Future<void> show() => tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SettingsService>.value(value: settings),
          ChangeNotifierProvider<UserLibrary>.value(value: user),
          ChangeNotifierProvider<PlayerService>.value(value: _NoPlayer()),
          ChangeNotifierProvider<ArtistImageService>.value(value: _NoPhotos()),
          ChangeNotifierProvider<LibraryService>.value(value: library),
        ],
        child: MaterialApp(home: Scaffold(body: AlbumsTab(onGoOnline: () {}, artists: true))),
      ),
    );

    await show();
    expect(find.text('Alpha'), findsWidgets);
    expect(find.text('Beta'), findsWidgets);
    settings.artistsFollowedOnly = true;
    await show();
    expect(find.text('Alpha'), findsNothing);
    expect(find.text('Beta'), findsWidgets);
    // One without a song here is listed all the same, among the others too.
    user.follow('Zeta');
    await tester.pump();
    expect(find.text('Zeta'), findsWidgets);
    expect(find.text('Following'), findsOneWidget);
    settings.artistsFollowedOnly = false;
    await tester.pump();
    expect(find.text('Zeta'), findsWidgets);
    settings.artistsFollowedOnly = true;
    user.unfollow('Zeta');
    user.unfollow('Beta');
    await tester.pump();
    expect(find.textContaining('No followed artists yet'), findsOneWidget);
    // Lets the delayed save of the follows run.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
  });
}
