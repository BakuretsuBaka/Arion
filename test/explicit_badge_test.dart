import 'package:arion/core/external_track.dart';
import 'package:arion/ui/widgets/explicit_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the badge is an E', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ExplicitBadge())));
    expect(find.text('E'), findsOneWidget);
  });

  test('a shared song keeps its explicit mark, only when it is exactly true', () {
    Map<String, Object?> song(Object? explicit) => {
      'id': 'yt:abc',
      'origin': 'youtube',
      'title': 'x',
      'uri': 'ytdlp:https://music.youtube.com/watch?v=abc',
      'explicit': explicit,
    };
    expect(trackFromExternalJson(song(true))?.explicit, isTrue);
    expect(trackFromExternalJson(song('yes'))?.explicit, isFalse);
    expect(trackFromExternalJson(song(null))?.explicit, isFalse);
  });
}
