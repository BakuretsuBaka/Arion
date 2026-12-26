import 'package:arion/sources/source.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:arion/ui/widgets/browse_categories.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Source extends YouTubeMusicSource {
  var fail = false;

  @override
  Future<List<DiscoverShelf>> categories() async {
    if (fail) throw StateError('down');
    return [
      DiscoverShelf('Genres', [OnlineResult(title: 'Jazz', subtitle: '', kind: ResultKind.collection, collectionType: 'category', collectionId: 'p')], this),
    ];
  }
}

void main() {
  testWidgets('moods and genres show as chips; without them, what was there before', (tester) async {
    final source = _Source();
    Widget page(Key key) => MaterialApp(home: Scaffold(body: BrowseCategories(key: key, source: source, fallback: const Text('recent'))));
    await tester.pumpWidget(page(const ValueKey(1)));
    await tester.pumpAndSettle();
    expect(find.text('Genres'), findsOneWidget);
    expect(find.widgetWithText(InkWell, 'Jazz'), findsOneWidget);
    // Ink paints on the page behind, and showed through other tabs.
    expect(find.byType(Ink), findsNothing);
    source.fail = true;
    await tester.pumpWidget(page(const ValueKey(2)));
    await tester.pumpAndSettle();
    expect(find.text('recent'), findsOneWidget);
  });
}
