import 'package:arion/core/track.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/waveform.dart';
import 'package:arion/ui/widgets/playback_position.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _Playhead extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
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

  testWidgets('a waveform that arrives after the bar is shown can be clicked anywhere on it', (tester) async {
    final player = _Seeking();
    final waves = _LateWaves();
    final settings = _WaveSettings();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<SettingsService>.value(value: settings),
        ChangeNotifierProvider<WaveformService>.value(value: waves),
      ],
      child: const MaterialApp(home: Scaffold(body: Column(children: [PlaybackSeekBar()]))),
    ));
    waves.arrive();
    await tester.pump();
    final box = tester.getRect(find.byType(Slider));
    expect(box.height, 48);
    await tester.tapAt(Offset(box.center.dx, box.bottom - 3));
    await tester.pump();
    expect(player.asked, isNotNull);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('the seek bar stays where you let go until the player gets there', (tester) async {
    final player = _Seeking();
    await tester.pumpWidget(ChangeNotifierProvider<PlayerService>.value(
      value: player,
      child: const MaterialApp(home: Scaffold(body: PlaybackSeekBar())),
    ));
    double shown() => tester.widget<Slider>(find.byType(Slider)).value;
    await tester.drag(find.byType(Slider), const Offset(200, 0));
    await tester.pump();
    final target = player.asked!.inMilliseconds.toDouble();
    expect(shown(), closeTo(target, 1));
    // Still reporting the old place.
    player.positionListenable.value = const Duration(seconds: 1);
    await tester.pump();
    expect(shown(), closeTo(target, 1));
    player.positionListenable.value = player.asked!;
    await tester.pump();
    player.positionListenable.value = player.asked! + const Duration(seconds: 20);
    await tester.pump();
    expect(shown(), closeTo(target + 20000, 1));
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('a held place is let go when another song starts or another seek is made', (tester) async {
    final player = _Seeking();
    await tester.pumpWidget(ChangeNotifierProvider<PlayerService>.value(
      value: player,
      child: const MaterialApp(home: Scaffold(body: PlaybackSeekBar())),
    ));
    double shown() => tester.widget<Slider>(find.byType(Slider)).value;
    for (final (i, change) in [() => player.turn++, () => player.seekRevision += 2].indexed) {
      await tester.drag(find.byType(Slider), const Offset(200, 0));
      await tester.pump();
      change();
      player.positionListenable.value = Duration(seconds: 2 + i);
      await tester.pump();
      expect(shown(), 2000 + i * 1000);
    }
    await tester.pump(const Duration(seconds: 4));
  });
}

class _LateWaves extends ChangeNotifier implements WaveformService {
  Uint8List? _bars;
  void arrive() {
    _bars = Uint8List.fromList(List.generate(200, (i) => i));
    notifyListeners();
  }

  @override
  Uint8List? of(String id) => _bars;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _WaveSettings extends ChangeNotifier implements SettingsService {
  @override
  bool get waveformSeekBar => true;
  @override
  bool get waveformPlayerOnly => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoFiles extends ChangeNotifier implements UserLibrary {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Seeking extends _Playhead {
  @override
  UserLibrary get user => _files;
  final _files = _NoFiles();
  Track? song;
  Duration? asked;
  @override
  int turn = 0;
  @override
  int seekRevision = 0;
  @override
  Duration get duration => const Duration(minutes: 3);
  @override
  Track? get current => song ??= Track(id: 'a', title: 'A', artist: 'B', album: 'C', origin: TrackOrigin.local);
  @override
  Track? get firstUpNext => null;
  @override
  Future<void> seek(Duration d) async => asked = d;
}

