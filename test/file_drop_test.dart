import 'package:arion/services/user_library.dart';
import 'package:arion/ui/widgets/file_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('files land on the playlist or Liked Songs under the pointer, not on a covered page', (tester) async {
    final road = Playlist(id: 'road', name: 'Road', created: DateTime(2026));
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (c) {
        context = c;
        return Scaffold(
          body: Column(children: [
            FileDrop.liked(child: const ListTile(title: Text('Liked'))),
            FileDrop.playlist(road, child: const ListTile(title: Text('Road'))),
            const ListTile(title: Text('Elsewhere')),
          ]),
        );
      }),
    ));
    final liked = tester.getCenter(find.text('Liked')), playlist = tester.getCenter(find.text('Road'));
    expect(FileDrop.at(context, liked), isNotNull);
    expect(FileDrop.at(context, liked)!.playlist, isNull);
    expect(FileDrop.at(context, playlist)!.playlist, same(road));
    expect(FileDrop.at(context, tester.getCenter(find.text('Elsewhere'))), isNull);
    // Highlighted while hovered, and not after.
    bool highlighted() => tester.widgetList<DecoratedBox>(find.byType(DecoratedBox)).any((b) => b.decoration is BoxDecoration && (b.decoration as BoxDecoration).border != null);
    FileDrop.at(context, playlist, highlight: true);
    await tester.pump();
    expect(highlighted(), isTrue);
    FileDrop.leave();
    await tester.pump();
    expect(highlighted(), isFalse);

    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    expect(FileDrop.at(context, playlist), isNull);
  });
}
