import 'package:arion/ui/widgets/portrait_phones.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('phones are locked upright, tablets are not', (tester) async {
    final asked = <List<Object?>>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') asked.add(call.arguments as List<Object?>);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Future<void> show(Size size) async {
      tester.view.physicalSize = size;
      await tester.pumpWidget(const MaterialApp(home: PortraitPhones(enabled: true, child: SizedBox())));
      await tester.pump();
    }

    await show(const Size(400, 850));
    expect(asked.last, ['DeviceOrientation.portraitUp']);
    await show(const Size(800, 1200));
    expect(asked.last, isEmpty);
  });
}
