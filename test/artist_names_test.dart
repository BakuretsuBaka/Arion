import 'dart:convert';
import 'dart:io';

import 'package:arion/l10n/tr.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/artist_names.dart';
import 'package:arion/ui/widgets/artist_links.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  collaborationTests();
  test('a name with "&" stays whole when the catalog knows it', () async {
    final dir = Directory.systemTemp.createTempSync('arion_names');
    final file = File('${dir.path}/names.json');
    final asked = <String>[];
    Future<String> get(Uri uri) async {
      final q = uri.queryParameters['q']!;
      asked.add(q);
      return jsonEncode({
        'data': [
          if (q == 'Angus & Julia Stone') {'name': 'Angus & Julia Stone', 'nb_fan': 446445, 'nb_album': 29},
          // Listed as an artist, but only a pairing.
          if (q == 'Lady Gaga & Bradley Cooper') {'name': q, 'nb_fan': 12631, 'nb_album': 0},
        ],
      });
    }

    List<String> names(String credit) => [for (final p in creditParts(credit)) if (p.isName) p.text];
    final lookup = ArtistNames(file, get: get, spacing: Duration.zero);
    expect(names('Angus & Julia Stone'), ['Angus', 'Julia Stone']);
    lookup.check('Angus & Julia Stone, Zedd');
    lookup.check('Lady Gaga & Bradley Cooper');
    await lookup.idle;
    expect(names('Angus & Julia Stone, Zedd'), ['Angus & Julia Stone', 'Zedd']);
    expect(Track.primaryArtist('Angus & Julia Stone, Zedd'), 'Angus & Julia Stone');
    expect(names('Lady Gaga & Bradley Cooper'), ['Lady Gaga', 'Bradley Cooper']);

    // Remembered: nothing is asked again.
    final count = asked.length;
    Track.wholeArtistNames.remove('angus & julia stone');
    final again = ArtistNames(file, get: get, spacing: Duration.zero);
    await again.load();
    again.check('Angus & Julia Stone, Zedd');
    again.check('Lady Gaga & Bradley Cooper');
    await again.idle;
    expect(names('Angus & Julia Stone'), ['Angus & Julia Stone']);
    expect(asked.length, count);
  });

  test('a name a source listed as one is remembered too', () async {
    final file = File('${Directory.systemTemp.createTempSync('arion_names').path}/names.json');
    Future<String> get(Uri uri) async => throw StateError('nothing to ask');
    final lookup = ArtistNames(file, get: get, spacing: Duration.zero);
    Track.learnArtists(['Mel & Kim', 'Zedd']);
    lookup.check('Mel & Kim');
    await lookup.idle;
    Track.wholeArtistNames.remove('mel & kim');
    await ArtistNames(file, get: get).load();
    expect(Track.primaryArtist('Mel & Kim'), 'Mel & Kim');
  });

  test('"x" and "×" join two artists, unless the X ends a name', () {
    List<String> names(String credit) => [for (final p in creditParts(credit)) if (p.isName) p.text];
    expect(names('Zillakami × 6ix9ine'), ['Zillakami', '6ix9ine']);
    expect(names('Zillakami x SosMula'), ['Zillakami', 'SosMula']);
    expect(Track.primaryArtist('Zillakami × 6ix9ine'), 'Zillakami');
    expect(names('Lil Nas X & Cardi B'), ['Lil Nas X', 'Cardi B']);
    expect(names('Lil Nas X'), ['Lil Nas X']);
    expect(names('6ix9ine'), ['6ix9ine']);
  });

  test('followers are the best known artist’s of that name', () async {
    var asked = 0;
    final lookup = ArtistNames(File('${Directory.systemTemp.createTempSync('arion_fans').path}/n.json'), get: (_) async {
      asked++;
      return '{"data": [{"name": "Zillakami", "nb_fan": 12}, {"name": "ZillaKami", "nb_fan": 45210}, {"name": "Other", "nb_fan": 999999}]}';
    });
    expect(await lookup.followers('ZillaKami'), 45210);
    expect(await lookup.followers('zillakami'), 45210);
    expect(asked, 1);
    expect(await lookup.followers('Nobody'), isNull);
    expect(followerCountText(45210), '45,210 followers');
    expect(followerCountText(1), '1 follower');
  });
}

void collaborationTests() {
  List<String> names(String credit) => [for (final p in creditParts(credit)) if (p.isName) p.text];

  test('"& The …" joins until the catalog says the pair is no one act', () async {
    final file = File('${Directory.systemTemp.createTempSync('arion_names').path}/names.json');
    Future<String> get(Uri uri) async {
      final q = uri.queryParameters['q']!;
      return jsonEncode({
        'data': [if (q == 'Florence & The Machine') {'name': q, 'nb_fan': 900000, 'nb_album': 20}],
      });
    }

    addTearDown(() {
      Track.wholeArtistNames.remove('florence & the machine');
      Track.notWholeArtistNames.clear();
    });
    final lookup = ArtistNames(file, get: get, spacing: Duration.zero);
    var told = 0;
    lookup.addListener(() => told++);
    // Not asked yet: joined, as before.
    expect(names('Drake & The Weeknd'), ['Drake & The Weeknd']);
    lookup.check('Drake & The Weeknd');
    lookup.check('Florence & The Machine, Zedd');
    lookup.check('Post Malone & The Weeknd & Swae Lee');
    await lookup.idle;
    expect(told, greaterThan(0));
    expect(names('Drake & The Weeknd'), ['Drake', 'The Weeknd']);
    expect(names('Post Malone & The Weeknd & Swae Lee'), ['Post Malone', 'The Weeknd', 'Swae Lee']);
    expect(names('Florence & The Machine, Zedd'), ['Florence & The Machine', 'Zedd']);
    expect(names('The Weeknd & Drake'), ['The Weeknd', 'Drake']);

    // Remembered for the next launch.
    Track.notWholeArtistNames.clear();
    await ArtistNames(file, get: get).load();
    expect(names('Drake & The Weeknd'), ['Drake', 'The Weeknd']);
  });

  test('a refusal is no count of nobody', () async {
    var refused = true;
    final lookup = ArtistNames(File('${Directory.systemTemp.createTempSync('arion-names').path}/names.json'),
        get: (_) async => refused ? '{"error":{"code":4,"message":"Quota limit exceeded"}}' : '{"data":[{"name":"ZillaKami","nb_fan":5}]}');
    await expectLater(lookup.followers('ZillaKami'), throwsFormatException);
    refused = false;
    expect(await lookup.followers('ZillaKami'), 5);
  });
}
