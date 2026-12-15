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
    final credits = ['XXXTENTACION & Trippie Redd', 'XXXTentacion', 'Trippie Redd feat. Ski Mask', 'Tyler, The Creator', 'Florence + the Machine', 'Simon & Garfunkel', 'DJ Jazzy Jeff & The Fresh Prince', 'Earth, Wind & Fire', 'Florence & The Machine'];
    final songs = [
      for (final (i, a) in credits.indexed)
        Track(id: '$i', title: 'Song $i', artist: a, uri: 'https://example.com/$i', origin: TrackOrigin.saavn),
    ];
    File(p.join(dir.path, 'library.json')).writeAsStringSync(jsonEncode({
      'tracks': {for (final s in songs) s.id: s.toJson()},
      'liked': {for (final s in songs) s.id: 1},
    }));
    final library = LibraryService(await UserLibrary.load(directory: dir));
    // A duo found out later, as the background lookup does.
    final before = library.artists.length;
    Track.wholeArtistNames.add('xxxtentacion & trippie redd');
    addTearDown(() => Track.wholeArtistNames.remove('xxxtentacion & trippie redd'));
    var told = 0;
    library.addListener(() => told++);
    library.artistNamesChanged();
    expect(told, 1);
    expect(library.artists.length, isNot(before));
    Track.wholeArtistNames.remove('xxxtentacion & trippie redd');
    library.artistNamesChanged();
    final names = {for (final a in library.artists) a.name.toLowerCase(): a.tracks.length};
    expect(names['xxxtentacion'], 2);
    expect(names['trippie redd'], 2);
    expect(names['ski mask'], 1);
    expect(names.containsKey('xxxtentacion & trippie redd'), isFalse);
    expect(names.containsKey('tyler'), isFalse);
    // Names with "&" in them stay one artist.
    for (final whole in ['dj jazzy jeff & the fresh prince', 'simon & garfunkel', 'earth, wind & fire', 'florence & the machine', 'florence + the machine']) {
      expect(names[whole], 1, reason: whole);
    }
    expect(names.keys.where((n) => const ['dj jazzy jeff', 'simon', 'earth', 'wind', 'fire'].contains(n)), isEmpty);
  });
}
