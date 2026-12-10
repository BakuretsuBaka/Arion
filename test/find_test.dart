import 'package:arion/ui/widgets/findable.dart';
import 'package:arion/ui/widgets/playlist_track_tools.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('⌘F goes to the search box of the page on screen', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      home: Scaffold(body: PlaylistTrackTools(view: const PlaylistTrackView(), compact: true, onChanged: (_) {})),
    ));
    expect(find.byType(TextField), findsNothing);
    expect(findOnPage(), isTrue);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus, isTrue);

    // A page without a box of its own leaves the shortcut to Search.
    navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    expect(findOnPage(), isFalse);
  });
}
