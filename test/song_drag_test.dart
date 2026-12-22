import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/widgets/song_selection.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  testWidgets('a slipping click still taps; a drag drops the song on a playlist', (tester) async {
    // The library saves to disk, which needs real time.
    late UserLibrary user;
    late Playlist list;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('arion_drag');
      user = await UserLibrary.load(directory: dir);
      list = user.createPlaylist('Road trip');
    });
    final song = Track(id: 'saavn:a', title: 'A song', artist: 'Band', origin: TrackOrigin.saavn);
    var taps = 0;
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: user,
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Align(
              alignment: Alignment.topLeft,
              child: SongDrag(
                songs: [song],
                label: song.title,
                context: context,
                child: SizedBox(width: 300, height: 60, child: InkWell(onTap: () => taps++, child: const Text('row'))),
              ),
            ),
          ),
        ),
      ),
    ));

    final click = await tester.startGesture(const Offset(50, 30), kind: PointerDeviceKind.mouse);
    await click.moveBy(const Offset(3, 2));
    await click.up();
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(find.text('Road trip'), findsNothing);

    final drag = await tester.startGesture(const Offset(50, 30), kind: PointerDeviceKind.mouse);
    await drag.moveBy(const Offset(60, 20));
    await tester.pump();
    expect(find.text('Road trip'), findsOneWidget);
    await drag.moveTo(tester.getCenter(find.text('Road trip')));
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    expect(list.trackIds, ['saavn:a']);
    expect(find.text('Road trip'), findsNothing);
    expect(taps, 1);

    // A finger scrolls and swipes as before.
    final touch = await tester.startGesture(const Offset(50, 30));
    await touch.moveBy(const Offset(60, 20));
    await tester.pump();
    expect(find.text('Road trip'), findsNothing);
    await touch.up();

  });
}
