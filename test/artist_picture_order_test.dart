import 'package:provider/provider.dart';
import 'package:arion/ui/widgets/artwork.dart';
import 'dart:convert';
import 'dart:io';

import 'package:arion/core/names.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/artist_images.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Source extends OnlineSource {
  _Source(this.id, this.asked, {this.picture = true});

  @override
  final String id;
  final List<String> asked;
  final bool picture;
  @override
  String get name => id;
  @override
  String get description => id;
  @override
  IconData get icon => Icons.music_note;
  @override
  Future<List<OnlineResult>> search(String query) async => const [];
  @override
  Future<List<OnlineResult>> searchArtists(String query) async {
    asked.add(id);
    return picture ? [OnlineResult(title: query, subtitle: '', kind: ResultKind.artist, artUrl: 'https://example.invalid/$id.jpg')] : const [];
  }
}

class _YouTube extends YouTubeMusicSource {
  _YouTube(this.asked);
  final List<String> asked;
  @override
  Future<String?> artistImage(String name) async {
    asked.add('youtube');
    return 'https://example.invalid/youtube.jpg';
  }
}

void main() {
  testWidgets('a saved photo is looked up again when one of your sources comes first', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-picture-old');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/old.jpg').writeAsBytesSync([1, 2, 3]);
    File('${dir.path}/index.json').writeAsStringSync(jsonEncode({
      'files': {normalizeName('Low Tide'): 'old.jpg', normalizeName('Gone'): 'missing.jpg'},
      'checked': <String, int>{},
    }));
    var asked = 0;
    final images = ArtistImageService(_YouTube([]), lookups: [
      (name) async {
        asked++;
        return null;
      },
    ]);
    images.yourSources = (_) => ['musify'];
    images.allSources = () => [_Source('musify', [])];
    await tester.runAsync(() => images.load(directory: dir));
    expect(images.cachedPathFor('Gone'), isNull);
    await tester.runAsync(() async {
      expect(images.pathFor('Low Tide'), endsWith('old.jpg'));
      expect(images.pathFor('Low Tide'), endsWith('old.jpg'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    // Once, and with nothing better the saved one stays.
    expect(asked, 1);
    expect(images.pathFor('Low Tide'), endsWith('old.jpg'));
    await tester.runAsync(images.flush);
  });

  test('the sources you have the artist’s songs from are asked first, most first', () async {
    final asked = <String>[];
    final images = ArtistImageService(_YouTube(asked));
    final musify = _Source('musify', asked), saavn = _Source('saavn', asked);
    images.allSources = images.sources = () => [saavn, musify];

    // None of theirs: as before.
    expect(await images.findUrl('Low Tide'), 'https://example.invalid/youtube.jpg');
    asked.clear();

    images.yourSources = (_) => ['musify', 'saavn'];
    expect(await images.findUrl('Low Tide'), 'https://example.invalid/musify.jpg');
    expect(asked, ['musify']);
    asked.clear();

    // Without one there, the next still answers, and nobody is asked twice.
    images.sources = () => [saavn];
    images.allSources = () => [saavn, _Source('musify', asked, picture: false)];
    images.yourSources = (_) => ['musify'];
    expect(await images.findUrl('Low Tide'), 'https://example.invalid/youtube.jpg');
    expect(asked, ['musify', 'youtube']);
  });

  testWidgets('your sources for an artist are counted from your songs', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-picture');
    addTearDown(() => dir.deleteSync(recursive: true));
    final songs = [
      for (final (i, origin) in [TrackOrigin.saavn, TrackOrigin.musify, TrackOrigin.musify].indexed)
        Track(id: '${origin.name}:$i', title: 'Song $i', artist: 'Low Tide', origin: origin, uri: 'https://example.invalid/$i'),
    ];
    File('${dir.path}/library.json').writeAsStringSync(jsonEncode({
      'tracks': {for (final t in songs) t.id: t.toJson()},
      'liked': {for (final t in songs) t.id: 1},
    }));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final library = LibraryService(user);
    addTearDown(library.dispose);
    expect(library.sourcesOf('low tide'), ['musify', 'saavn']);
    expect(library.sourcesOf('Somebody Else'), isEmpty);
  });

  testWidgets('an avatar with a saved photo has it looked up again, and a failure is not the last word', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-picture-avatar');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/old.jpg').writeAsBytesSync([1, 2, 3]);
    File('${dir.path}/index.json').writeAsStringSync(jsonEncode({
      'files': {normalizeName('Low Tide'): 'old.jpg'},
      'checked': <String, int>{},
    }));
    var asked = 0;
    final images = ArtistImageService(_YouTube([]), lookups: [
      (name) async {
        asked++;
        throw const SocketException('down');
      },
    ]);
    images.yourSources = (_) => ['musify'];
    images.allSources = () => [_Source('musify', [])];
    await tester.runAsync(() => images.load(directory: dir));
    await tester.pumpWidget(ChangeNotifierProvider<ArtistImageService>.value(
      value: images,
      child: const MaterialApp(home: ArtistArtwork(name: 'Low Tide', size: 40)),
    ));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    expect(asked, 1);
    await tester.runAsync(images.flush);
    expect((jsonDecode(File('${dir.path}/index.json').existsSync() ? File('${dir.path}/index.json').readAsStringSync() : '{}') as Map)['via'], anyOf(isNull, isEmpty));
    expect(images.cachedPathFor('Low Tide'), endsWith('old.jpg'));
  });
}
