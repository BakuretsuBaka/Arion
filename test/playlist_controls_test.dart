import 'dart:convert';
import 'dart:io';

import 'package:arion/core/play_context.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/ui/collection_page.dart';
import 'package:arion/ui/playlist_page.dart';
import 'package:arion/ui/widgets/playlist_track_tools.dart';
import 'package:arion/ui/widgets/track_table.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingPlayer extends ChangeNotifier implements PlayerService {
  @override
  Track? get current => null;
  @override
  bool get offlineMode => false;
  @override
  bool get shuffle => false;
  @override
  bool get shuffleSetting => false;
  @override
  bool get smartShuffleSetting => false;
  @override
  bool get smartShuffleAvailable => false;
  @override
  bool canPlay(Track track) => track.isPlayable;
  @override
  void toggleShuffle() {}

  List<String> played = [];
  int? startIndex;

  @override
  Future<void> playQueue(
    List<Track> tracks, {
    int? start,
    bool? shuffled,
    String? from,
    PlayContext? context,
    bool alone = false,
    Duration? startAt,
    bool preview = false,
  }) async {
    played = tracks.map((track) => track.id).toList();
    startIndex = start;
  }

  @override
  bool isOn(Object? context) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<UserLibrary> _library(Directory dir) async {
  final download = File(p.join(dir.path, 'download.mp3'))
    ..writeAsBytesSync([0]);
  final songs = [
    Track(
      id: 'a',
      title: 'Zebra',
      artist: 'Same Artist',
      uri: 'https://example.com/a',
      origin: TrackOrigin.saavn,
    ),
    Track(
      id: 'b',
      title: 'Apple',
      artist: 'Same Artist',
      uri: 'https://example.com/b',
      origin: TrackOrigin.saavn,
    ),
    Track(
      id: 'c',
      title: 'Orange',
      artist: 'Other Artist',
      uri: 'https://example.com/c',
      origin: TrackOrigin.saavn,
    ),
  ];
  File(p.join(dir.path, 'library.json')).writeAsStringSync(
    jsonEncode({
      'tracks': {for (final song in songs) song.id: song.toJson()},
      'liked': {'a': 3, 'b': 2, 'c': 1},
      'downloads': {'a': download.path},
      'playlists': [
        {
          'id': 'first',
          'name': 'First',
          'created': 1,
          'tracks': ['a', 'c', 'b'],
        },
        {'id': 'second', 'name': 'Second', 'created': 2, 'tracks': []},
      ],
    }),
  );
  return UserLibrary.load(directory: dir);
}

void main() {
  testWidgets('Liked Songs filters, sorts, and plays the displayed matches', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('arion-liked');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => _library(dir)))!;
    final library = LibraryService(user);
    final player = _RecordingPlayer();
    final downloads = DownloadService(
      StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()),
    );

    Future<void> show(Widget page) => tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider.value(value: library),
          ChangeNotifierProvider<PlayerService>.value(value: player),
          ChangeNotifierProvider.value(value: downloads),
        ],
        child: MaterialApp(home: page),
      ),
    );

    await show(
      CollectionPage(
        title: 'Liked Songs',
        subtitle: '',
        tracks: library.liked,
        isLikedSongs: true,
      ),
    );
    // The song list is added once the page has settled.
    await tester.pump();
    expect(find.text('Orange'), findsOneWidget);
    // The wide window starts with just a magnifier.
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.byTooltip('Find in Liked Songs'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'same artist');
    await tester.pumpAndSettle();
    expect(find.text('Orange'), findsNothing);
    // On a wide window the column headers sort too, besides the sort button.
    expect(find.byTooltip('Sort by Recently liked'), findsOneWidget);
    await tester.tap(find.text('Title'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Zebra'));
    expect(player.played, ['b', 'a']);
    expect(player.startIndex, 1);
    expect(user.likedIds, ['a', 'b', 'c']);

    await tester.tap(find.byTooltip('Songs on this device only'));
    await tester.pumpAndSettle();
    expect(find.text('Zebra'), findsOneWidget);
    expect(find.text('Apple'), findsNothing);

    await show(PlaylistPage(playlist: user.playlists.first));
    await tester.pump();
    expect(find.byType(SliverReorderableList), findsOneWidget);
    // The test window is wide enough for the table: its rows keep their height.
    expect(find.byType(TrackTableHeader), findsOneWidget);
    expect(tester.getSize(find.byType(ListTile).first).height, TrackColumns.rowHeight);
    await tester.tap(find.byTooltip('Find in playlist'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'other orange');
    await tester.pumpAndSettle();
    expect(find.byType(SliverReorderableList), findsNothing);
    expect(find.text('Orange'), findsOneWidget);
    await tester.tap(find.text('Orange'));
    expect(player.played, ['c']);
    expect(user.playlists.first.trackIds, ['a', 'c', 'b']);
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pumpAndSettle();
    expect(find.byType(SliverReorderableList), findsOneWidget);
  });

  test(
    'pinning puts a playlist first and survives saving and reopening',
    () async {
      final dir = await Directory.systemTemp.createTemp('arion-pins');
      addTearDown(() => dir.delete(recursive: true));
      final user = await _library(dir);
      expect(user.orderedPlaylists.map((playlist) => playlist.name), [
        'Second',
        'First',
      ]);
      user.setPlaylistPinned(user.playlists.first, true);
      expect(user.orderedPlaylists.map((playlist) => playlist.name), [
        'First',
        'Second',
      ]);
      // The library coalesces changes before writing its snapshot.
      final file = File(p.join(dir.path, 'library.json'));
      for (
        var attempt = 0;
        attempt < 30 && !(await file.readAsString()).contains('"pinned":true');
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final reopened = await UserLibrary.load(directory: dir);
      expect(reopened.orderedPlaylists.first.name, 'First');
      expect(reopened.orderedPlaylists.first.pinned, isTrue);
    },
  );

  test('column headers sort, reverse, then go back', () {
    var view = const PlaylistTrackView();
    String click(PlaylistTrackOrder column) {
      view = view.clicked(column);
      return '${view.order.name}${view.descending ? ' down' : ''}';
    }

    expect(
      [for (var i = 0; i < 5; i++) click(PlaylistTrackOrder.title)],
      ['title', 'title down', 'artist', 'artist down', 'original'],
    );
    expect(
      [for (var i = 0; i < 3; i++) click(PlaylistTrackOrder.added)],
      ['added', 'added down', 'original'],
    );
    expect(click(PlaylistTrackOrder.album), 'album');
    expect(click(PlaylistTrackOrder.original), 'original');
  });
}
