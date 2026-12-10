import 'package:arion/ui/widgets/reload.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('only the page on screen reloads', (tester) async {
    final done = <String>[];
    Widget page(String name) => Reloadable(onReload: () => done.add(name), child: Text(name));
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      home: Column(children: [page('shown'), TickerMode(enabled: false, child: page('hidden tab'))]),
    ));
    expect(reloadPage(), isTrue);
    expect(done, ['shown']);
    navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => page('on top')));
    await tester.pumpAndSettle();
    done.clear();
    reloadPage();
    expect(done, ['on top']);
  });
}
