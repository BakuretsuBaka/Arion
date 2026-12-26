import 'package:arion/ui/widgets/copyable.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('⌘C copies the link of the page on top, and none from a page without one', (tester) async {
    final copied = <String>[];
    final key = GlobalKey<NavigatorState>();
    Widget page(String? name) => Copyable(onCopy: () => name == null ? null : () => copied.add(name), child: const Scaffold());
    await tester.pumpWidget(MaterialApp(navigatorKey: key, home: const Scaffold()));
    expect(copyPageLink(), isFalse);

    key.currentState!.push(MaterialPageRoute<void>(builder: (_) => page('album')));
    await tester.pumpAndSettle();
    expect(copyPageLink(), isTrue);

    // A page over it without a link: the one underneath isn't the one you're on.
    key.currentState!.push(MaterialPageRoute<void>(builder: (_) => page(null)));
    await tester.pumpAndSettle();
    expect(copyPageLink(), isFalse);
    expect(copied, ['album']);
  });
}
