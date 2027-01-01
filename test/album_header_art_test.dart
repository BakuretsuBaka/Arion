import 'dart:async';
import 'dart:io';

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
import 'package:arion/sources/source.dart';
import 'package:arion/ui/collection_page.dart';
import 'package:arion/ui/widgets/track_actions.dart';
import 'package:arion/ui/widgets/artwork.dart';
import 'package:arion/ui/widgets/editable_cover.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Player extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  final queued = <String>[];
  @override
  void addAllToQueue(List<Track> tracks, {bool next = false}) => queued.addAll(tracks.map((t) => t.title));
  @override
  Track? get current => null;
  @override
  bool get shuffle => false;
  @override
  bool get shuffleSetting => false;
  @override
  bool get offlineMode => false;
  @override
  bool canPlay(Track track) => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('an album opened with no picture shows its songs’ cover', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = Directory.systemTemp.createTempSync('arion_header');
    final cover = File('${dir.path}/cover.png')..writeAsBytesSync(img.encodePng(img.Image(width: 4, height: 4)));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final library = LibraryService(user);
    final player = _Player();
    final downloads = DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()));
    Widget page(Widget home) => MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: downloads),
        Provider<List<OnlineSource>>.value(value: const []),
        ChangeNotifierProvider<PlayerService>(create: (_) => player),
      ],
      child: MaterialApp(home: home),
    );
    // As a Home tile opens an album of your own files: tracks, no picture.
    await tester.pumpWidget(page(CollectionPage(title: 'Tape', subtitle: 'x', isAlbum: true, tracks: [
      Track(id: 'local:/a.mp3', title: 'a', artist: 'x', album: 'Tape', origin: TrackOrigin.local, uri: '/a.mp3', artPath: cover.path),
    ])));
    final header = tester.widget<Artwork>(find.descendant(of: find.byType(EditableCover), matching: find.byType(Artwork)));
    expect(header.file, cover.path);
    expect(tester.widget<EditableCover>(find.byType(EditableCover)).onEdit, isNull);

    // Beside the heart there is only ⋯, which holds the rest.
    expect(find.byIcon(Icons.favorite_border_rounded), findsWidgets);
    for (final icon in [Icons.queue_music_rounded, Icons.edit_outlined, Icons.playlist_add_rounded]) {
      expect(find.byIcon(icon), findsNothing);
    }
    await tester.tap(find.byTooltip('More options for Tape'));
    await tester.pumpAndSettle();
    for (final label in ['Add to queue', 'Add all to playlist', 'Edit album']) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text('Add to queue'));
    await tester.pumpAndSettle();
    expect(player.queued, ['a']);
    expect(find.text('Edit album'), findsNothing);

    // The album as its source lists it isn't yours to edit.
    await tester.pumpWidget(page(CollectionPage(
      key: UniqueKey(),
      title: 'Tape',
      subtitle: 'x',
      isAlbum: true,
      loader: () async => [Track(id: 'saavn:a', title: 'a', artist: 'x', album: 'Tape', origin: TrackOrigin.saavn, uri: 'https://a.invalid/a')],
    )));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byTooltip('More options for Tape'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Add to queue'), findsOneWidget);
    expect(find.text('Edit album'), findsNothing);

    // While the rest of an album is on its way, neither the heart nor the
    // download button saves the one song that is there.
    final rest = Completer<List<Track>>();
    Track song(String id) => Track(id: 'saavn:$id', title: id, artist: 'x', album: 'Tape', origin: TrackOrigin.saavn, uri: 'https://a.invalid/$id');
    await tester.pumpWidget(page(CollectionPage(
      key: UniqueKey(), title: 'Tape', subtitle: 'x', isAlbum: true, tracks: [song('a')], loader: () => rest.future)));
    await tester.pump(const Duration(milliseconds: 500));
    DownloadButton button() => tester.widget<DownloadButton>(find.byType(DownloadButton));
    expect(button().onPressed, isNull);
    rest.complete([song('a'), song('b')]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(button().onPressed, isNotNull);
    await tester.pumpWidget(const SizedBox());
    library.dispose();
  });
}
