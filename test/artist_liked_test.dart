import 'dart:convert';
import 'dart:io';

import 'package:arion/core/play_context.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/artist_images.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/artist_page.dart';
import 'package:arion/ui/collection_page.dart';
import 'package:arion/ui/widgets/artist_links.dart';
import 'package:arion/ui/widgets/artwork.dart';
import 'package:arion/ui/widgets/cover_image.dart';
import 'package:arion/ui/widgets/track_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingPlayer extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  @override
  Track? get current => null;
  @override
  bool get offlineMode => false;
  @override
  bool get shuffle => false;
  @override
  bool get shuffleSetting => false;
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

class _NoPhotos extends ChangeNotifier implements ArtistImageService {
  @override
  String? cachedPathFor(String name) => null;
  @override
  String? pathFor(String name) => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Photo extends ChangeNotifier implements ArtistImageService {
  _Photo(this.path);
  final String path;
  @override
  String? cachedPathFor(String name) => path;
  @override
  String? pathFor(String name) => path;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Sends a stand-in picture, as a source does for an artist it has no photo of.
class _StandIn extends _Source {
  @override
  Future<ArtistPageData> artist(OnlineResult r) async => ArtistPageData(const [], const [], image: 'https://example.com/no-photo.png');
}

class _Source extends OnlineSource {
  @override
  String get id => 'test';

  @override
  String get name => 'Saavn';
  @override
  Future<ArtistPageData> artist(OnlineResult r) async => ArtistPageData(const [], const []);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('a credit matches any one of its artists', () {
    expect(credits('Same Artist, Other', 'same artist'), isTrue);
    expect(credits('Tyler, The Creator', 'Tyler, The Creator'), isTrue);
    expect(credits('Same Artist Band', 'Same Artist'), isFalse);
  });

  testWidgets('an artist page uses their cached photo before a source’s own picture', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-artist-photo');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => _library(dir)))!;
    final photo = File(p.join(dir.path, 'photo.png'))..writeAsBytesSync(img.encodePng(img.Image(width: 4, height: 4)));
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider.value(value: LibraryService(user)),
          ChangeNotifierProvider<ArtistImageService>.value(value: _Photo(photo.path)),
          ChangeNotifierProvider<PlayerService>.value(value: _RecordingPlayer()),
          ChangeNotifierProvider.value(value: DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()))),
          Provider<List<OnlineSource>>.value(value: const []),
        ],
        child: MaterialApp(home: ArtistPage(artist: OnlineResult(title: 'Same Artist', subtitle: '', kind: ResultKind.artist), source: _StandIn())),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final shown = [for (final w in tester.widgetList<Image>(find.byType(Image))) w.image];
    expect(shown.any((i) => i is CoverImage<FileImage> && (i.source as FileImage).file.path == photo.path), isTrue);
    expect(shown.any((i) => i.toString().contains('no-photo.png')), isFalse);
  });

  testWidgets('the You liked picture stays round under the app’s compact theme', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-round-liked');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => _library(dir)))!;
    final photo = File(p.join(dir.path, 'photo.png'))..writeAsBytesSync(img.encodePng(img.Image(width: 64, height: 36)));
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider.value(value: LibraryService(user)),
          ChangeNotifierProvider<ArtistImageService>.value(value: _Photo(photo.path)),
          ChangeNotifierProvider<PlayerService>.value(value: _RecordingPlayer()),
          ChangeNotifierProvider.value(value: DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()))),
          Provider<List<OnlineSource>>.value(value: const []),
        ],
        child: MaterialApp(
          // As in the app: denser tiles with less padding.
          theme: ThemeData(useMaterial3: true, visualDensity: VisualDensity.compact, listTileTheme: const ListTileThemeData(minVerticalPadding: 6)),
          home: ArtistPage(artist: OnlineResult(title: 'Same Artist', subtitle: '', kind: ResultKind.artist), source: _Source()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final sizes = [for (final e in find.byType(ClipOval).evaluate()) tester.getSize(find.byWidget(e.widget))];
    expect(sizes, isNotEmpty);
    for (final size in sizes) {
      expect(size.width, size.height);
    }
  });

  testWidgets('an artist page shows how many of their songs you liked', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-you-liked');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => _library(dir)))!;
    final library = LibraryService(user);

    Future<void> show(String name) => tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider.value(value: library),
          ChangeNotifierProvider<ArtistImageService>.value(value: _NoPhotos()),
          ChangeNotifierProvider<PlayerService>.value(value: _RecordingPlayer()),
          ChangeNotifierProvider.value(value: DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()))),
          Provider<List<OnlineSource>>.value(value: const []),
        ],
        child: MaterialApp(
          key: ValueKey(name),
          home: ArtistPage(artist: OnlineResult(title: name, subtitle: '', kind: ResultKind.artist), source: _Source()),
        ),
      ),
    );

    await show('Same Artist');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('2 songs • Same Artist'), findsOneWidget);
    await tester.tap(find.text('You liked'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(TrackTile), findsNWidgets(2));

    await show('Nobody');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('You liked'), findsNothing);
  });

  testWidgets('your songs by an artist supply a missing portrait and link to their profile', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-library-artist');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => _library(dir)))!;
    final library = LibraryService(user);
    final tracks = library.liked.take(2).toList();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider.value(value: library),
          ChangeNotifierProvider<ArtistImageService>.value(value: _NoPhotos()),
          ChangeNotifierProvider<PlayerService>.value(value: _RecordingPlayer()),
          ChangeNotifierProvider.value(value: DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()))),
          Provider<List<OnlineSource>>.value(value: const []),
        ],
        child: MaterialApp(home: CollectionPage(title: 'Same Artist', subtitle: '2 songs', tracks: tracks, artistName: 'Same Artist')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final header = find.descendant(of: find.byType(ArtistArtwork), matching: find.byType(Image));
    expect(header, findsNothing);
    final picture = img.encodePng(img.Image(width: 4, height: 4));
    final songId = tracks.last.id;
    await tester.runAsync(() => user.setCover(songId, picture));
    await tester.pump();
    String headerFile() {
      final image = tester.widget<Image>(header).image as CoverImage<FileImage>;
      return (image.source as FileImage).file.path;
    }
    expect(headerFile(), user.coverPath(songId));
    expect(tracks.last.artPath, isNull);

    final artistId = artistCoverKey('Same Artist');
    await tester.runAsync(() => user.setCover(artistId, picture));
    await tester.pump();
    expect(headerFile(), user.coverPath(artistId));

    await tester.tap(find.text('Artist profile'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    // No source knows them here, so it says so instead of reopening this page.
    expect(find.text('No artist page found'), findsOneWidget);
  });
}
