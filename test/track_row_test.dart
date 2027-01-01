
import 'package:arion/core/track.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/widgets/artist_links.dart';
import 'package:arion/ui/widgets/text_link.dart';
import 'package:arion/ui/widgets/track_table.dart';
import 'package:arion/ui/widgets/track_tile.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _P extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  @override
  Track? get current => null;
  @override
  bool get offlineMode => false;
  @override
  bool get playing => false;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _D extends ChangeNotifier implements DownloadService {
  @override
  DownloadJob? jobFor(Track t) => null;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _U extends ChangeNotifier implements UserLibrary {
  @override
  Track resolveForDisplay(Track t) => t;
  @override
  String? playableFileForDisplay(Track t) => null;
  @override
  bool isLiked(Track t) => false;
  @override
  bool blocks(Track t) => false;
  @override
  String? albumCoverPath(String id) => null;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  testWidgets('song rows keep space between covers without the table', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    tester.view.physicalSize = const Size(600, 300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<PlayerService>.value(value: _P()),
        ChangeNotifierProvider<DownloadService>.value(value: _D()),
        ChangeNotifierProvider<UserLibrary>.value(value: _U()),
      ],
      child: MaterialApp(
          theme: ThemeData(visualDensity: VisualDensity.compact, listTileTheme: const ListTileThemeData(minVerticalPadding: 6)),
          home: Scaffold(body: ListView(children: [
            for (var i = 0; i < 4; i++)
              TrackTile(track: Track(id: '$i', title: 'Song number $i', artist: 'Some artist', uri: 'https://example.com/$i', origin: TrackOrigin.saavn)),
          ])),
      ),
    ));
    await tester.pump();
    // 48 px covers need room around them, also without the table's columns.
    expect(tester.getSize(find.byType(ListTile).first).height, TrackColumns.rowHeight);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the album in a table row is a link of its own', (tester) async {
    tester.view.physicalSize = const Size(1200, 300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var played = 0;
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<PlayerService>.value(value: _P()),
        ChangeNotifierProvider<DownloadService>.value(value: _D()),
        ChangeNotifierProvider<UserLibrary>.value(value: _U()),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: TrackTile(
            track: Track(id: '1', title: 'Schwarz zu blau', artist: 'Peter Fox', album: 'Stadtaffe', uri: 'https://example.com/1', origin: TrackOrigin.saavn),
            columns: const TrackColumns(number: 1),
            onTap: () => played++,
          ),
        ),
      ),
    ));
    await tester.pump();
    final link = find.widgetWithText(TextLink, 'Stadtaffe');
    expect(tester.widget<TextLink>(link).onTap, isNotNull);
    // Only as wide as the words, so the rest of the cell still plays the song.
    expect(tester.getSize(link).width, lessThan(200));
    await tester.tapAt(tester.getTopRight(link) + const Offset(40, 8));
    expect(played, 1);
    // So is each artist under the title; beside the name, the row plays.
    final artist = find.byType(ArtistLinks);
    expect(tester.widget<ArtistLinks>(artist).onTap, isNotNull);
    expect(find.text(' • Saavn'), findsOneWidget);
  });
}
