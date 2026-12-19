import 'dart:typed_data';

import 'package:arion/core/track.dart';
import 'package:arion/ui/playlist_actions.dart';
import 'package:arion/ui/widgets/artwork.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Track song(String name, String album, {bool art = true}) => Track(
        id: 'local:$name',
        title: name,
        artist: 'Band',
        album: album,
        origin: TrackOrigin.local,
        uri: '/$name.mp3',
        artBytes: art ? Uint8List.fromList(const [1, 2, 3]) : null,
      );

  Future<int> covers(WidgetTester tester, List<Track> tracks) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: TracksCover(tracks: tracks, size: 180))));
    return tester.widgetList(find.byType(Artwork)).length;
  }

  testWidgets('four different albums make a grid, fewer make one picture, none an icon', (tester) async {
    expect(await covers(tester, [for (final a in ['A', 'B', 'C', 'D', 'E']) song('s$a', a)]), 4);
    // One album is one picture, not four copies; songs without a cover are passed over.
    expect(await covers(tester, [song('a', 'A'), song('b', 'A'), song('c', 'B', art: false), song('d', 'C'), song('e', 'D')]), 1);
    expect(await covers(tester, [song('a', 'A', art: false)]), 1);
  });
}
