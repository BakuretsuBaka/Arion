import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/archive_account.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/song_code.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/collection_page.dart';
import 'package:arion/ui/upload_dialog.dart';
import 'package:arion/ui/widgets/track_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
}

void main() {
  for (final (catbox, archive) in [(true, true), (false, true), (true, false)]) {
    testWidgets('copying the link of a file asks where to upload it: catbox $catbox, archive.org $archive', (tester) async {
      final dir = Directory.systemTemp.createTempSync('arion-share-upload');
      addTearDown(() => dir.deleteSync(recursive: true));
      SharedPreferences.setMockInitialValues({
        'archive.cookieUser': 'someone', 'archive.cookieSig': 'made-up', 'archive.s3Access': 'a', 'archive.s3Secret': 'b',
        'archiveUploads': archive,
      });
      final prefs = await SharedPreferences.getInstance();
      final settings = SettingsService(prefs)..localLinkHours = catbox ? -1 : 0;
      final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
      final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
      final player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
      final file = File('${dir.path}/song.mp3')..writeAsBytesSync([1, 2, 3]);
      final song = Track(id: 'local:${file.path}', title: 'Paper Lanterns', artist: 'The Night Ferries', origin: TrackOrigin.local, path: file.path, uri: file.path);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      late BuildContext context;
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider(create: (_) => LibraryService(user)),
          ChangeNotifierProvider<PlayerService>.value(value: player),
          ChangeNotifierProvider<ArchiveAccount?>(create: (_) => ArchiveAccount(prefs)),
          ChangeNotifierProvider(create: (_) => DownloadService(resolver)),
          Provider<List<OnlineSource>>.value(value: const []),
        ],
        child: MaterialApp(home: Scaffold(body: Builder(builder: (c) {
          context = c;
          return const SizedBox();
        }))),
      ));

      Future<void> choose() async {
        showTrackActions(context, song);
        await tester.pumpAndSettle();
        // One way to a link, wherever it goes.
        expect(find.text('Upload to archive.org'), findsNothing);
        // The menu comes up first, then it scrolls.
        await tester.fling(find.text(song.title).last, const Offset(0, -200), 2000);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Copy song link'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Copy song link'));
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pumpAndSettle();
      }

      await choose();
      final dialog = tester.widget<UploadDialog>(find.byType(UploadDialog));
      expect(dialog.catboxText != null, catbox);
      expect(dialog.draft != null, archive);
      expect(find.byType(SegmentedButton<bool>), catbox && archive ? findsOneWidget : findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(copied, isNull);

      // With a link there is nothing to upload, wherever it is.
      const link = 'https://files.catbox.moe/abc.mp3';
      user.noteUpload(song.id, link, expires: null, size: 3);
      await choose();
      expect(find.byType(UploadDialog), findsNothing);
      expect(copied, link);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
      player.dispose();
    });
  }

  testWidgets('an album of your own files is shared like any other, once it has a page', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-share-album');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({
      'archive.cookieUser': 'someone', 'archive.cookieSig': 'made-up', 'archive.s3Access': 'a', 'archive.s3Secret': 'b',
    });
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    final player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
    final songs = [
      for (final name in ['One', 'Two'])
        if (File('${dir.path}/$name.mp3') case final file)
          Track(id: 'local:${(file..writeAsBytesSync([1, 2, 3])).path}', title: name, artist: 'The Night Ferries', album: 'Harbour', origin: TrackOrigin.local, path: file.path, uri: file.path),
    ];
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    // Copies from the album's menu; whether there was a way to.
    Future<bool> copy() async {
      await tester.pumpWidget(MultiProvider(
        key: UniqueKey(),
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider(create: (_) => LibraryService(user)),
          ChangeNotifierProvider<PlayerService>.value(value: player),
          ChangeNotifierProvider<ArchiveAccount?>(create: (_) => ArchiveAccount(prefs)),
          ChangeNotifierProvider(create: (_) => DownloadService(resolver)),
          Provider<List<OnlineSource>>.value(value: const []),
        ],
        child: MaterialApp(home: CollectionPage(title: 'Harbour', subtitle: 'The Night Ferries', isAlbum: true, tracks: songs)),
      ));
      await tester.tap(find.byTooltip('More options for Harbour'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Upload to archive.org'), findsNothing);
      if (find.text('Copy link').evaluate().isEmpty) return false;
      await tester.tap(find.text('Copy link'));
      await tester.pump(const Duration(milliseconds: 500));
      // Each file is looked at in turn.
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 200));
      }
      return true;
    }

    expect(await copy(), isFalse, reason: 'uploads are off');
    settings.archiveUploads = true;
    expect(await copy(), isTrue);
    expect(find.text('Upload this album to archive.org?'), findsOneWidget);
    expect(copied, isNull);

    for (final song in songs) {
      user.noteUpload(song.id, 'https://archive.org/download/harbour/${song.title}.mp3', expires: null, size: 3);
    }
    expect(await copy(), isTrue);
    expect(find.byType(UploadDialog), findsNothing);
    expect(copied, 'https://archive.org/details/harbour');
    settings.shareArionLinks = true;
    expect(await copy(), isTrue);
    expect(copied, startsWith(SongCode.prefix));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
    player.dispose();
  });
}
