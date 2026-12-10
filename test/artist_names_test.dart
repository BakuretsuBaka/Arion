import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/artist_names.dart';
import 'package:arion/ui/widgets/artist_links.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
}
