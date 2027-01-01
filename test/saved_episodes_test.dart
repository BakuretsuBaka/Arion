import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/podcast_library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/saved_episodes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Player extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  @override
  Track? get current => null;
  @override
  bool get playing => false;
  @override
  bool get offlineMode => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('saved episodes survive a restart and a backup, and stay out of Songs', () async {
    final dir = Directory.systemTemp.createTempSync('arion-episodes');
    final other = Directory.systemTemp.createTempSync('arion-episodes-2');
    addTearDown(() {
      dir.deleteSync(recursive: true);
      other.deleteSync(recursive: true);
    });
    final episode = Track(
      id: 'pod:abc',
      title: 'Episode',
      artist: 'Show',
      album: 'Show',
      origin: TrackOrigin.podcast,
      uri: 'https://example.com/e.mp3',
      albumId: 'https://example.com/feed',
    );
    final user = await UserLibrary.load(directory: dir);
    final wanted = <String>[];
    user.onWantOffline = (tracks) => wanted.addAll(tracks.map((t) => t.id));
    user.toggleSavedEpisode(episode);
    expect(user.isEpisodeSaved(episode), isTrue);
    expect(wanted, isEmpty, reason: 'nothing downloads until the switch is on');
    user.setOffline(user.savedEpisodes, true);
    expect(wanted, ['pod:abc']);
    expect(user.playlists, isEmpty);
    expect(LibraryService(user).tracks, isEmpty);
    await user.flush();

    final again = await UserLibrary.load(directory: dir);
    expect(again.isEpisodeSaved(episode), isTrue);
    expect(again.isOffline(again.savedEpisodes), isTrue);
    expect(again.stored('pod:abc')?.albumId, 'https://example.com/feed');

    final restored = await UserLibrary.load(directory: other);
    await restored.importData(await again.exportData());
    expect(restored.isEpisodeSaved(episode), isTrue);

    again.toggleSavedEpisode(episode);
    expect(again.isEpisodeSaved(episode), isFalse);
    await again.flush();
    await restored.flush();
  });

  testWidgets('Your Episodes lists them, with a download button and a way out', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-episodes-page');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final podcasts = (await tester.runAsync(() => PodcastLibrary.load(dir)))!;
    user.toggleSavedEpisode(Track(
      id: 'pod:abc',
      title: 'First episode',
      artist: 'The Show',
      album: 'The Show',
      origin: TrackOrigin.podcast,
      uri: 'https://example.com/e.mp3',
    ));
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: podcasts),
        ChangeNotifierProvider<PlayerService>.value(value: _Player()),
        Provider<DownloadService?>.value(value: null),
      ],
      child: const MaterialApp(home: SavedEpisodesPage()),
    ));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('First episode'), findsOneWidget);
    expect(find.byTooltip('Remove from Your Episodes'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove from Your Episodes'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('First episode'), findsNothing);
    expect(find.text('Save episodes to listen to them later, also without internet.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}
