import 'dart:convert';

import 'package:arion/ui/widgets/artwork.dart';
import 'package:arion/ui/widgets/cover_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Two different pictures, a pixel each.
final _small = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC');
final _large = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC');

void main() {
  testWidgets('the growing cover is never blank while the large one loads', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    // The mini player's picture is decoded already, as after showing it.
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => precacheImage(CoverImage(MemoryImage(_small), 128), tester.element(find.byType(SizedBox))));
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      home: Scaffold(body: Hero(tag: 'artwork', child: Artwork(bytes: _small, size: 42))),
    ));
    await tester.pump();

    bool painted() => tester.widgetList<RawImage>(find.byType(RawImage)).any((i) => i.image != null);
    expect(painted(), isTrue);

    navigator.currentState!.push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(body: Hero(tag: 'artwork', flightShuttleBuilder: coverFlight, child: Artwork(bytes: _large, size: 300))),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(painted(), isTrue);
  });
}
