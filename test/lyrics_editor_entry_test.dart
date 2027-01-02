import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/archive_account.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/lyrics_editor.dart';
import 'package:arion/ui/widgets/track_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
}

class _MissingLyrics extends LyricsService {
  final edited = <Track>[];

  @override
  Future<({Lyrics? lyrics, String? words})> forEditing(Track track) async {
    edited.add(track);
    return (lyrics: null, words: null);
  }
}

void main() {
  testWidgets('Now Playing menu opens the opt-in editor for a song without lyrics', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-lyrics-entry');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs)..lyricsEnabled = true;
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    final player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
    final lyrics = _MissingLyrics()..offline = true;
    final file = File('${dir.path}/song.mp3')..writeAsBytesSync([1, 2, 3]);
    final song = Track(id: 'local:${file.path}', title: 'Untitled recording', artist: 'Test artist',
      origin: TrackOrigin.local, path: file.path, uri: file.path);

    late BuildContext context;
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider(create: (_) => LibraryService(user)),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<LyricsService>.value(value: lyrics),
        ChangeNotifierProvider<ArchiveAccount?>(create: (_) => ArchiveAccount(prefs)),
        ChangeNotifierProvider(create: (_) => DownloadService(resolver)),
        Provider<List<OnlineSource>>.value(value: const []),
      ],
      child: MaterialApp(home: Scaffold(body: Builder(builder: (c) {
        context = c;
        return const SizedBox();
      }))),
    ));

    Future<void> open({bool nowPlaying = true}) async {
      showTrackActions(context, song, nowPlaying: nowPlaying);
      await tester.pumpAndSettle();
    }

    Future<void> close() async {
      Navigator.of(context, rootNavigator: true).pop();
      await tester.pumpAndSettle();
    }

    settings.lyricsEditor = false;
    await open();
    expect(find.text('Edit lyrics'), findsNothing);
    await close();
    settings.lyricsEditor = true;
    settings.lyricsEnabled = false;
    await open();
    expect(find.text('Edit lyrics'), findsNothing);
    await close();
    settings.lyricsEnabled = true;
    await open(nowPlaying: false);
    expect(find.text('Edit lyrics'), findsNothing);
    await close();

    expect(lyrics.cached(song), isNull);
    await open();
    expect(find.text('Edit lyrics'), findsOneWidget);
    await tester.ensureVisible(find.text('Edit lyrics'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit lyrics'));
    await tester.pumpAndSettle();
    expect(find.byType(LyricsEditorPage), findsOneWidget);
    expect(lyrics.edited.single.id, song.id);
    expect(find.text('Enter or paste lyrics'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
    player.dispose();
    lyrics.dispose();
    settings.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
