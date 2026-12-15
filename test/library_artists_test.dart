import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('the Artists list names each artist of a credit once, however it is written', () async {
    final dir = Directory.systemTemp.createTempSync('arion-credits');
    addTearDown(() => dir.deleteSync(recursive: true));
    final credits = ['XXXTENTACION & Trippie Redd', 'XXXTentacion', 'Trippie Redd feat. Ski Mask', 'Tyler, The Creator', 'Florence + the Machine', 'Simon & Garfunkel x Paul'];
    final songs = [
      for (final (i, a) in credits.indexed)
        Track(id: '$i', title: 'Song $i', artist: a, uri: 'https://example.com/$i', origin: TrackOrigin.saavn),
    ];
    File(p.join(dir.path, 'library.json')).writeAsStringSync(jsonEncode({
      'tracks': {for (final s in songs) s.id: s.toJson()},
      'liked': {for (final s in songs) s.id: 1},
    }));
    final library = LibraryService(await UserLibrary.load(directory: dir));
    final names = {for (final a in library.artists) a.name.toLowerCase(): a.tracks.length};
    expect(names['xxxtentacion'], 2);
    expect(names['trippie redd'], 2);
    expect(names['ski mask'], 1);
    expect(names.containsKey('xxxtentacion & trippie redd'), isFalse);
    expect(names.containsKey('tyler'), isFalse);
  });
}
