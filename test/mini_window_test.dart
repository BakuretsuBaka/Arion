
import 'package:arion/core/track.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/ui/mini_window.dart';
import 'package:arion/ui/widgets/artwork.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Player extends ChangeNotifier implements PlayerService {
  @override
  Track? get current => Track(id: 'a', title: 'A Made-up Song', artist: 'The Paper Kites Club', origin: TrackOrigin.local);
  @override
  bool get playing => true;
  @override
  String? get liveTitle => null;
  @override
  Duration get duration => const Duration(minutes: 3);
  @override
  final ValueNotifier<Duration> positionListenable = ValueNotifier(const Duration(seconds: 12));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // What is left of the window under its title bar.
  for (final height in [102.0, 122.0, 160.0]) {
    testWidgets('the cover is a whole square and the controls fit, $height high', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(360, height);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<PlayerService>.value(value: _Player()),
          ChangeNotifierProvider.value(value: SettingsService(await SharedPreferences.getInstance())),
        ],
        child: const MaterialApp(home: MiniWindow()),
      ));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      final cover = tester.getSize(find.byType(Artwork));
      expect(cover.width, cover.height);
      expect(cover.height, lessThanOrEqualTo(height));
      final play = tester.getRect(find.byType(IconButton).at(1));
      expect(play.bottom, lessThan(tester.getRect(find.byType(LinearProgressIndicator)).top));
    });
  }
}
