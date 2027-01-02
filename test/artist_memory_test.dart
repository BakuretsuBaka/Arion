import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/artist_images.dart';
import 'package:arion/services/artist_memory.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/soundcloud.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/artist_page.dart';
import 'package:arion/ui/collection_page.dart';
import 'package:arion/ui/widgets/artwork.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

OnlineResult _page(String title, String id) => OnlineResult(title: title, subtitle: 'Artist', kind: ResultKind.artist, collectionId: id);

final BandMember _singer = (group: 'Current', name: 'Sam Singer', years: 'since 2010', picture: null, artist: _page('Sam Singer', 'artist/sam-singer-7'));

/// A Musify page of a made-up band, and what it says.
void _seen(ArtistMemory memory) => memory.note(
    'musify',
    _page('The Paper Kites Club', 'artist/paper-9'),
    const ['Glass Harbour', 'Northbound'],
    ArtistFacts(
        merch: 'https://shop.example.com',
        about: 'A made-up band.',
        counts: const {'musify': 100},
        links: const [(label: 'Website', url: 'https://www.paper.example/')],
        members: [_singer]));

class _NoPhotos extends ChangeNotifier implements ArtistImageService {
  @override
  String? cachedPathFor(String name) => null;
  @override
  String? pathFor(String name) => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Player extends ChangeNotifier implements PlayerService {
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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Other extends OnlineSource {
  _Other([this.song = 'Northbound (Remastered)']);
  final String song;
  @override
  String get id => 'audius';
  @override
  String get name => 'Audius';
  @override
  Future<ArtistPageData> artist(OnlineResult r) async => ArtistPageData([
        Track(id: 'x', title: song, artist: r.title, uri: 'https://example.com/x', origin: TrackOrigin.audius),
      ], const [], followers: 23, links: const [(label: 'Website', url: 'http://paper.example'), (label: 'Mastodon', url: 'https://m.example/paper')]);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SoundCloud extends SoundCloudSource {
  _SoundCloud() : super(YtDlp());

  int asked = 0;
  bool down = false;
  @override
  Future<int?> followers(String name) async {
    asked++;
    if (down) throw const SocketException('down');
    return 1000;
  }

  @override
  Future<List<OnlineResult>> related(String name) async => const [];
}

class _NoCount extends _Other {
  @override
  Future<ArtistPageData> artist(OnlineResult r) async =>
      ArtistPageData([Track(id: 'x', title: 'Northbound', artist: r.title, uri: 'https://example.com/x', origin: TrackOrigin.audius)], const []);
}

/// Has no count of its own, only maybe a line.
class _Plain extends _Other {
  _Plain([this.line]);
  final String? line;
  @override
  Future<ArtistPageData> artist(OnlineResult r) async => ArtistPageData(
      [Track(id: 'x', title: 'Northbound', artist: r.title, uri: 'https://example.com/x', origin: TrackOrigin.audius)], const [], subtitle: line);
}

class _Musify extends MusifySource {
  @override
  Future<ArtistPageData> artist(OnlineResult artist) async => ArtistPageData([], [], image: 'https://musify.example/large.jpg');
}

class _SomePhoto extends _NoPhotos {
  @override
  String? cachedPathFor(String name) => '/nowhere/small.jpg';
}

Future<void> _pump(WidgetTester tester, Widget home, {bool offline = false, bool combine = true, List<OnlineSource> sources = const [], List<String> off = const [], ArtistImageService? images}) async {
  SharedPreferences.setMockInitialValues({if (offline) 'offlineMode': true, if (!combine) 'combineFollowers': false, if (off.isNotEmpty) 'disabledSources': off});
  final settings = SettingsService(await SharedPreferences.getInstance());
  final dir = Directory.systemTemp.createTempSync('arion-artist-memory');
  addTearDown(() => dir.deleteSync(recursive: true));
  final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: settings),
      ChangeNotifierProvider.value(value: user),
      ChangeNotifierProvider.value(value: LibraryService(user)),
      ChangeNotifierProvider<ArtistImageService>.value(value: images ?? _NoPhotos()),
      ChangeNotifierProvider<PlayerService>.value(value: _Player()),
      ChangeNotifierProvider.value(value: DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()))),
      Provider<List<OnlineSource>>.value(value: sources),
    ],
    child: MaterialApp(home: home),
  ));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(find.byType(PopupMenuButton<VoidCallback>));
  await tester.pumpAndSettle();
}

void main() {
  test('what a fallback told is kept as its own source’s, never over that page’s', () {
    final memory = ArtistMemory(null);
    final page = _page('The Paper Kites Club', 'u1');
    const songs = ['Northbound'];
    memory.note('audius', page, songs, const ArtistFacts(counts: {'audius': 2}));
    memory.noteFallback('soundcloud', 'audius', page, songs, ArtistFacts(about: 'Told by SoundCloud.', fans: [_page('A Friend', 'f1')]));
    final own = memory.carried('The Paper Kites Club', songs);
    expect([own.about, own.aboutFrom, own.fansFrom, own.fans.single.title], ['Told by SoundCloud.', 'soundcloud', 'soundcloud', 'A Friend']);
    // Its real page, seen later, says its own.
    memory.note('soundcloud', _page('The Paper Kites Club', 's1'), songs, const ArtistFacts(about: 'Their own words.'));
    memory.noteFallback('soundcloud', 'audius', page, songs, const ArtistFacts(about: 'Old answer.'));
    expect(memory.carried('The Paper Kites Club', songs).about, 'Their own words.');
    expect(memory.carried('The Paper Kites Club', songs).fans.single.title, 'A Friend');
  });

  tearDown(() => ArtistMemory.shared = null);

  test('pages are one artist only with a song or release in common', () {
    final memory = ArtistMemory(null);
    _seen(memory);
    final same = memory.carried('The Paper Kites Club', ['northbound (Live)'], source: 'audius', page: _page('The Paper Kites Club', 'u1'));
    expect(same.merch, 'https://shop.example.com');
    expect(same.members.single.name, 'Sam Singer');
    expect(same.aboutFrom, 'musify');
    // Another of the same name, and a title anyone might have.
    for (final titles in [<String>['Something Else'], <String>['Intro'], <String>[]]) {
      expect(memory.carried('The Paper Kites Club', titles, source: 'audius', page: _page('The Paper Kites Club', 'u2')).merch, isNull);
    }
    expect(memory.carried('Somebody Else', ['Northbound']).merch, isNull);
  });

  test('the sources’ order decides, a page’s own source is left out and links appear once', () {
    final memory = ArtistMemory(null);
    _seen(memory);
    memory.note('bandcamp', _page('The Paper Kites Club', 'b'), ['Northbound'],
        const ArtistFacts(merch: 'https://bandcamp.example/merch', counts: {'bandcamp': 5}, links: [(label: 'Website', url: 'http://paper.example')]));
    final titles = ['Northbound'];
    expect(memory.carried('The Paper Kites Club', titles, order: ['musify', 'bandcamp']).merch, 'https://shop.example.com');
    final carried = memory.carried('The Paper Kites Club', titles, order: ['bandcamp', 'musify']);
    expect(carried.merch, 'https://bandcamp.example/merch');
    expect(carried.links, hasLength(1));
    expect(carried.counts, {'musify': 100, 'bandcamp': 5});
    expect(memory.carried('The Paper Kites Club', titles, source: 'bandcamp').merch, 'https://shop.example.com');
  });

  test('a member’s own page leads back to the band', () {
    final memory = ArtistMemory(null);
    _seen(memory);
    final member = memory.carried('Sam Singer', ['A Solo Song'], source: 'musify', page: _page('Sam Singer', 'artist/sam-singer-7'));
    expect(member.memberOf.single.page.title, 'The Paper Kites Club');
    expect(member.memberOf.single.source, 'musify');
    // Not anyone who merely has the name.
    expect(memory.carried('Sam Singer', ['A Solo Song'], source: 'audius', page: _page('Sam Singer', 'u')).memberOf, isEmpty);
  });

  test('a page that loads less keeps what it said before', () {
    final memory = ArtistMemory(null);
    _seen(memory);
    memory.note('musify', _page('The Paper Kites Club', 'artist/paper-9'), ['Northbound'], const ArtistFacts(counts: {'deezer': 7}));
    final carried = memory.carried('The Paper Kites Club', ['Northbound']);
    expect(carried.merch, 'https://shop.example.com');
    expect(carried.counts, {'musify': 100, 'deezer': 7});
  });

  test('a backup carries it to another device, where what is there stays', () {
    final memory = ArtistMemory(null);
    _seen(memory);
    final backup = jsonDecode(jsonEncode(memory.toBackup()));
    final other = ArtistMemory(null)
      ..note('musify', _page('The Paper Kites Club', 'artist/paper-9'), ['Glass Harbour'], const ArtistFacts(merch: 'https://newer.example.com'));
    other.merge(backup);
    other.merge(backup);
    expect(other.toBackup(), hasLength(1));
    expect(other.carried('The Paper Kites Club', ['Glass Harbour']).merch, 'https://newer.example.com');
    final fresh = ArtistMemory(null)..merge(backup);
    expect(fresh.carried('The Paper Kites Club', ['Northbound']).members.single.artist!.collectionId, 'artist/sam-singer-7');
    ArtistMemory(null).merge('nonsense');
  });

  test('a backup fills what wasn’t loaded here, and what was stays', () {
    final memory = ArtistMemory(null);
    _seen(memory);
    final other = ArtistMemory(null)
      ..note('musify', _page('The Paper Kites Club', 'artist/paper-9'), ['Northbound'], const ArtistFacts(counts: {'musify': 250}));
    other.merge(jsonDecode(jsonEncode(memory.toBackup())));
    final carried = other.carried('The Paper Kites Club', ['Northbound']);
    expect(carried.members.single.name, 'Sam Singer');
    expect(carried.about, 'A made-up band.');
    expect(carried.counts, {'musify': 250});
  });

  test('switched off, nothing is shown', () {
    final memory = ArtistMemory(null);
    _seen(memory);
    memory.enabled = false;
    expect(memory.carried('The Paper Kites Club', ['Northbound']).merch, isNull);
  });

  test('counts written short are read as numbers', () {
    expect(ArtistMemory.parseCount('1.23M'), 1230000);
    expect(ArtistMemory.parseCount('163K'), 163000);
    expect(ArtistMemory.parseCount('12,345'), 12345);
    expect(ArtistMemory.parseCount('many'), isNull);
    expect(ArtistMemory.parseCount(null), isNull);
  });

  testWidgets('another source’s page shows the band and adds the followers up', (tester) async {
    final memory = ArtistMemory.shared = ArtistMemory(null);
    _seen(memory);
    await _pump(tester, ArtistPage(artist: _page('The Paper Kites Club', 'u1'), source: _Other()));
    expect(find.textContaining('123 followers'), findsOneWidget);
    await _openMenu(tester);
    expect(find.text('Band members'), findsOneWidget);
    expect(find.text('Merch'), findsOneWidget);
    // The page's own links, and the same address from Musify only once.
    expect(find.text('Website'), findsOneWidget);
    expect(find.text('Mastodon'), findsOneWidget);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.windows]) {
    testWidgets('listeners and followers, whichever there are: ${platform.name}', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      final phone = platform == TargetPlatform.iOS;
      const name = 'The Paper Kites Club';
      Future<List<String>> lines(ArtistFacts? seen, OnlineSource source) async {
        final memory = ArtistMemory.shared = ArtistMemory(null);
        if (seen != null) memory.note('musify', _page(name, 'artist/paper-9'), const ['Northbound'], seen);
        await _pump(tester, ArtistPage(key: UniqueKey(), artist: _page(name, 'u1'), source: source));
        return [
          for (final text in tester.widgetList<Text>(find.descendant(of: find.byType(ArtistPage), matching: find.byType(Text))))
            if (text.data case final data? when data.contains('listeners') || data.contains('followers') || data.contains('Artist') || data.isEmpty) data,
        ];
      }

      try {
        const monthly = ArtistFacts(monthly: '1.2K');
        expect(await lines(monthly, _Other()), phone ? ['1.2K monthly listeners', '23 followers'] : ['1.2K monthly listeners • 23 followers']);
        expect(await lines(monthly, _Plain()), ['1.2K monthly listeners']);
        expect(await lines(null, _Other()), ['23 followers']);
        // Nothing known: no empty row stays, and it doesn't say "Artist".
        expect(await lines(null, _Plain()), isEmpty);
        // A source's own line only without its "Artist".
        expect(await lines(null, _Plain('Artist • 5 followers')), ['5 followers']);
        expect(await lines(null, _Plain('Artist')), isEmpty);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('with adding up switched off, a page shows its own count', (tester) async {
    final memory = ArtistMemory.shared = ArtistMemory(null);
    _seen(memory);
    await _pump(tester, ArtistPage(artist: _page('The Paper Kites Club', 'u1'), source: _Other()), combine: false);
    expect(find.textContaining('23 followers'), findsOneWidget);
    expect(find.textContaining('123 followers'), findsNothing);
  });

  testWidgets('a namesake with no song in common gets none of it', (tester) async {
    final memory = ArtistMemory.shared = ArtistMemory(null);
    _seen(memory);
    await _pump(tester, ArtistPage(artist: _page('The Paper Kites Club', 'u1'), source: _Other('Unrelated')));
    expect(find.textContaining('23 followers'), findsOneWidget);
    expect(find.textContaining('123 followers'), findsNothing);
    await _openMenu(tester);
    expect(find.text('Band members'), findsNothing);
    expect(find.text('Merch'), findsNothing);
  });

  for (final offline in [false, true]) {
    testWidgets('your own artist page shows it, offline: $offline', (tester) async {
      final memory = ArtistMemory.shared = ArtistMemory(null);
      _seen(memory);
      final songs = [Track(id: 'a', title: 'Northbound', artist: 'The Paper Kites Club', uri: 'https://example.com/a', origin: TrackOrigin.saavn)];
      await _pump(tester, CollectionPage(title: 'The Paper Kites Club', subtitle: '', tracks: songs, artistName: 'The Paper Kites Club'), offline: offline);
      expect(find.text('100 followers'), findsOneWidget);
      // Their similar artists open online pages: not offered offline.
      expect(find.text('Fans also like'), findsNothing);
      // The songs' own actions wait in the menu, and the list is no playlist.
      expect(find.byIcon(Icons.queue_music_rounded), findsNothing);
      expect(find.byTooltip('Find in songs'), findsOneWidget);
      await _openMenu(tester);
      // (Offline, a song that isn't downloaded can't be queued.)
      expect(find.text('Add to queue'), offline ? findsNothing : findsOneWidget);
      expect(find.text('Add all to playlist'), findsOneWidget);
      expect(find.text('About'), findsOneWidget);
      expect(find.text('Merch'), findsOneWidget);
      await tester.tap(find.text('Band members'));
      await tester.pumpAndSettle();
      expect(find.text('Sam Singer'), findsOneWidget);
      // No online page opens from here while offline.
      expect(find.byIcon(Icons.chevron_right_rounded), offline ? findsNothing : findsOneWidget);
    });
  }

  testWidgets('your own artist page shows remembered similar artists', (tester) async {
    final memory = ArtistMemory.shared = ArtistMemory(null);
    memory.note('audius', _page('The Paper Kites Club', 'u1'), ['Northbound'],
        ArtistFacts(fans: [_page('The Glass Harbours', 'u2')], monthly: '1.2K'));
    final songs = [Track(id: 'a', title: 'Northbound', artist: 'The Paper Kites Club', uri: 'https://example.com/a', origin: TrackOrigin.saavn)];
    await _pump(tester, CollectionPage(title: 'The Paper Kites Club', subtitle: '', tracks: songs, artistName: 'The Paper Kites Club'), sources: [_Other()]);
    // Further down, below the songs.
    await tester.scrollUntilVisible(find.text('The Glass Harbours'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Fans also like'), findsOneWidget);
    expect(find.text('The Glass Harbours'), findsOneWidget);
    expect(find.textContaining('1.2K monthly listeners'), findsOneWidget);
  });

  testWidgets('a Musify artist keeps Musify’s picture though a photo was looked up', (tester) async {
    final images = _SomePhoto();
    await _pump(tester, ArtistPage(artist: _page('Glass Harbours', '/en/artist/x-1'), source: _Musify()), images: images);
    final shown = tester.widgetList<Artwork>(find.byType(Artwork)).map((a) => a.url);
    expect(shown, contains('https://musify.example/large.jpg'));
  });

  for (final combine in [true, false]) {
    testWidgets('numbers looked up in full are kept, not asked again (adding up: $combine)', (tester) async {
      ArtistMemory.shared = ArtistMemory(null);
      final soundcloud = _SoundCloud()..down = true;
      // A page with no count of its own, so it is looked up either way.
      Future<void> visit() async {
        await tester.pumpWidget(const SizedBox());
        await _pump(tester, ArtistPage(artist: _page('The Paper Kites Club', 'u1'), source: _NoCount()), combine: combine, sources: [soundcloud], off: ['saavn', 'youtube']);
        await tester.pump(const Duration(seconds: 1));
      }

      // Not answered: not kept.
      await visit();
      soundcloud.down = false;
      await visit();
      expect(soundcloud.asked, 2);
      expect(find.textContaining('1,000 followers'), findsOneWidget);
      await visit();
      expect(soundcloud.asked, 2);
      expect(find.textContaining('1,000 followers'), findsOneWidget);
    });
  }

  test('kept numbers travel in backups, and miss a source switched on since', () {
    final page = _page('The Paper Kites Club', 'u1');
    final memory = ArtistMemory(null)
      ..keepTally('audius', page, ['Northbound'], const ArtistTally(asked: {'combined', 'deezer'}, counts: {'deezer': 7}, monthly: '1.2K'));
    final other = ArtistMemory(null)..merge(jsonDecode(jsonEncode(memory.toBackup())));
    final kept = other.tally('audius', page, ['Northbound'], {'combined', 'deezer'})!;
    expect([kept.counts, kept.monthly], [{'deezer': 7}, '1.2K']);
    expect(other.tally('audius', page, ['Northbound'], {'combined', 'deezer', 'soundcloud'}), isNull);
  });

  test('a backup gives numbers to an artist already known here', () {
    final page = _page('The Paper Kites Club', 'u1');
    final there = ArtistMemory(null)..keepTally('audius', page, ['Northbound'], const ArtistTally(asked: {'combined'}, counts: {'audius': 123}));
    final here = ArtistMemory(null)..note('audius', page, ['Northbound'], const ArtistFacts(counts: {'audius': 1}));
    here.merge(jsonDecode(jsonEncode(there.toBackup())));
    expect(here.tally('audius', page, ['Northbound'], {'combined'})?.counts, {'audius': 123});
  });

  testWidgets('one count: a page’s own isn’t handed to a page without', (tester) async {
    ArtistMemory.shared = ArtistMemory(null);
    final soundcloud = _SoundCloud();
    Future<void> visit(OnlineSource source) async {
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, ArtistPage(artist: _page('The Paper Kites Club', 'u1'), source: source), combine: false, sources: [soundcloud], off: ['saavn', 'youtube']);
      await tester.pump(const Duration(seconds: 1));
    }

    await visit(_Other());
    expect(find.textContaining('23 followers'), findsOneWidget);
    await visit(_NoCount());
    expect(find.textContaining('1,000 followers'), findsOneWidget);
    await visit(_Other());
    expect(find.textContaining('23 followers'), findsOneWidget);
    await visit(_NoCount());
    expect(soundcloud.asked, 1);
    expect(find.textContaining('1,000 followers'), findsOneWidget);
  });
}
