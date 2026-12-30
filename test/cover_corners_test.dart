import 'package:arion/services/settings.dart';
import 'package:arion/ui/widgets/artwork.dart';
import 'package:arion/ui/widgets/editable_cover.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('sharp corners are for covers, not for people', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(ChangeNotifierProvider<SettingsService>.value(
      value: settings,
      child: MaterialApp(
        home: Column(children: [
          const Artwork(size: 48, radius: 6),
          const Artwork(size: 48, radius: 24),
          EditableCover(onEdit: () {}, child: const SizedBox.square(dimension: 60)),
          EditableCover(onEdit: () {}, radius: 90, child: const SizedBox.square(dimension: 60)),
        ]),
      ),
    ));
    List<double> corners() => [
          for (final clip in tester.widgetList<ClipRRect>(find.byType(ClipRRect))) clip.borderRadius.resolve(TextDirection.ltr).topLeft.x,
        ];
    expect(corners(), [6, 24, 20, 90]);
    settings.squareCovers = true;
    await tester.pump();
    expect(corners(), [0, 24, 0, 90]);
    // It comes along in a backup.
    expect(settings.exportPortable()['squareCovers'], isTrue);
  });
}
