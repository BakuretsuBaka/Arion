import 'package:arion/services/player.dart';
import 'package:arion/ui/widgets/playback_position.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _Playhead extends ChangeNotifier implements PlayerService {
  @override
  final ValueNotifier<Duration> positionListenable = ValueNotifier(
    Duration.zero,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
    'only visible position projections rebuild when their value changes',
    (tester) async {
      final player = _Playhead();
      final visible = ValueNotifier(true);
      int libraryBuilds = 0;
      int positionBuilds = 0;

      await tester.pumpWidget(
        ChangeNotifierProvider<PlayerService>.value(
          value: player,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Builder(
              builder: (context) {
                context.watch<PlayerService>();
                libraryBuilds++;
                return ValueListenableBuilder<bool>(
                  valueListenable: visible,
                  child: PlaybackPosition<int>(
                    project: (position) => position.inSeconds,
                    builder: (_, seconds) {
                      positionBuilds++;
                      return Text('$seconds');
                    },
                  ),
                  builder: (_, enabled, child) =>
                      TickerMode(enabled: enabled, child: child!),
                );
              },
            ),
          ),
        ),
      );
      player.positionListenable.value = const Duration(milliseconds: 600);
      await tester.pump();
      expect(positionBuilds, 1);
      player.positionListenable.value = const Duration(milliseconds: 1200);
      await tester.pump();
      expect(find.text('1'), findsOneWidget);
      expect(libraryBuilds, 1);
      expect(positionBuilds, 2);

      visible.value = false;
      await tester.pump();
      final beforeHidden = positionBuilds;
      player.positionListenable.value = const Duration(seconds: 9);
      await tester.pump();
      expect(positionBuilds, beforeHidden);

      visible.value = true;
      await tester.pump();
      expect(find.text('9'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      visible.dispose();
      player.positionListenable.dispose();
      player.dispose();
    },
  );
}
