import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/collection_page.dart';
import 'package:arion/ui/widgets/artwork.dart';
import 'package:arion/ui/widgets/editable_cover.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Player extends ChangeNotifier implements PlayerService {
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
    // As a Home tile opens an album of your own files: tracks, no picture.
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: library),
        Provider<List<OnlineSource>>.value(value: const []),
        ChangeNotifierProvider<PlayerService>(create: (_) => _Player()),
      ],
      child: MaterialApp(home: CollectionPage(title: 'Tape', subtitle: 'x', isAlbum: true, tracks: [
        Track(id: 'local:/a.mp3', title: 'a', artist: 'x', album: 'Tape', origin: TrackOrigin.local, uri: '/a.mp3', artPath: cover.path),
      ])),
    ));
    final header = tester.widget<Artwork>(find.descendant(of: find.byType(EditableCover), matching: find.byType(Artwork)));
    expect(header.file, cover.path);
    expect(tester.widget<EditableCover>(find.byType(EditableCover)).onEdit, isNull);
    await tester.pumpWidget(const SizedBox());
    library.dispose();
  });
}
