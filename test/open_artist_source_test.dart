import 'package:arion/core/track.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/sources/bandcamp.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/artist_page.dart';
import 'package:arion/ui/widgets/track_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

OnlineResult _artist(String name, String page) =>
    OnlineResult(title: name, subtitle: 'Artist', kind: ResultKind.artist, collectionId: page, pageUrl: page);

class _Bandcamp extends BandcampSource {
  _Bandcamp({this.account, this.found = const [], this.down = false});
  final String? account;
  final List<OnlineResult> found;
  final bool down;
  final read = <String>[];

  @override
  Future<OnlineResult?> artistAt(String page) async {
    read.add(page);
    if (down) throw Exception('unreachable');
    return account == null ? null : _artist(account!, page);
  }

  @override
  Future<List<OnlineResult>> searchArtists(String query) async => down ? throw Exception('unreachable') : found;
}

class _Other extends OnlineSource {
  @override
  String get id => 'saavn';
  @override
  String get name => 'JioSaavn';
  @override
  String get description => '';
  @override
  IconData get icon => Icons.music_note;
  @override
  Future<List<OnlineResult>> search(String query) async => const [];
  @override
  Future<List<OnlineResult>> searchArtists(String query) async => [_artist('Sault', 'saavn-page')];
}

class _Library extends ChangeNotifier implements LibraryService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// What was opened, without building the page itself.
class _Opened extends NavigatorObserver {
  Route<dynamic>? last;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => last = route;
}

const _song = 'https://saultglobal.bandcamp.com/track/no-limit';

void main() {
  final track = Track(id: 'bandcamp:1', title: 'No Limit', artist: 'SAULT', origin: TrackOrigin.bandcamp, uri: 'bandcamp:$_song', pageUrl: _song);
  final namesake = _artist('Sault', 'https://sault.bandcamp.com/music');

  Future<ArtistPage> open(WidgetTester tester, _Bandcamp bandcamp) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final opened = _Opened();
    late BuildContext context;
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<List<OnlineSource>>.value(value: [_Other(), bandcamp]),
        ChangeNotifierProvider<LibraryService>(create: (_) => _Library()),
        ChangeNotifierProvider<SettingsService>.value(value: settings),
      ],
      child: MaterialApp(
        navigatorObservers: [opened],
        home: Builder(builder: (c) {
          context = c;
          return const SizedBox();
        }),
      ),
    ));
    await openArtistOf(context, track, named: 'SAULT');
    return (opened.last! as MaterialPageRoute).builder(context) as ArtistPage;
  }

  testWidgets('a Bandcamp song opens the account it is on, not a namesake', (tester) async {
    final bandcamp = _Bandcamp(account: 'SAULT', found: [namesake]);
    final page = await open(tester, bandcamp);
    expect(page.source.id, 'bandcamp');
    expect(page.artist.collectionId, 'https://saultglobal.bandcamp.com/music');
    expect(bandcamp.read, ['https://saultglobal.bandcamp.com/music']);
  });

  testWidgets('a label’s song has its artist searched for on Bandcamp', (tester) async {
    final page = await open(tester, _Bandcamp(account: 'Some Label', found: [namesake]));
    expect((page.source.id, page.artist), ('bandcamp', namesake));
  });

  testWidgets('another source is used when Bandcamp can’t be reached', (tester) async {
    expect((await open(tester, _Bandcamp(down: true))).source.id, 'saavn');
  });

  testWidgets('another source is used when Bandcamp lacks them', (tester) async {
    expect((await open(tester, _Bandcamp(account: 'Some Label'))).source.id, 'saavn');
  });

  test('artists found on Bandcamp link their releases', () {
    final found = BandcampSource.parseArtists([
      {'type': 'b', 'name': 'SAULT', 'item_url_root': 'https://saultglobal.bandcamp.com', 'img': 'https://f4.bcbits.com/img/1_23.jpg'},
      {'type': 'b', 'name': 'SAULT', 'item_url_root': 'https://music.example.com', 'img': null},
    ]);
    final one = found.single;
    expect((one.title, one.kind, one.collectionId, one.artUrl),
        ('SAULT', ResultKind.artist, 'https://saultglobal.bandcamp.com/music', 'https://f4.bcbits.com/img/1_23.jpg'));
  });
}
