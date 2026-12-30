import 'package:arion/ui/widgets/play_pause_icon.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the circle is only for a song that takes a while, and nothing moves for it', (tester) async {
    Future<void> show({bool playing = false, bool loading = false}) => tester.pumpWidget(
          MaterialApp(home: Center(child: PlayPauseIcon(playing: playing, loading: loading))),
        );
    final pause = find.byIcon(Icons.pause_rounded), circle = find.byType(CircularProgressIndicator);
    await show(playing: true);
    final size = tester.getSize(find.byType(PlayPauseIcon));
    // A quick skip: still pause.
    await show(loading: true);
    expect(pause, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 200));
    await show(playing: true);
    await tester.pump(const Duration(seconds: 1));
    expect(pause, findsOneWidget);
    expect(circle, findsNothing);
    // A slow one.
    await show(loading: true);
    await tester.pump(const Duration(milliseconds: 500));
    expect(circle, findsOneWidget);
    expect(tester.getSize(find.byType(PlayPauseIcon)), size);
    await show();
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    // Already loading when it comes on screen.
    await tester.pumpWidget(const SizedBox());
    await show(loading: true);
    expect(circle, findsOneWidget);
  });
}
