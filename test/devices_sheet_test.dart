import 'dart:async';

import 'package:arion/core/track.dart';
import 'package:arion/services/device_sync.dart';
import 'package:arion/services/player.dart';
import 'package:arion/ui/devices_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _Sync extends ChangeNotifier implements DeviceSyncService {
  @override
  final devices = [PairedDevice('a', 'Desk computer', 'k', 'h', 1), PairedDevice('b', 'Old phone', 'k', 'h', 2)];
  final pressed = <String>[];
  @override
  Null get playingElsewhere => null;
  @override
  Future<RemoteState?> remoteState(PairedDevice peer) async => peer.id == 'b'
      ? null
      : RemoteState('s', {'title': 'A made-up song', 'artist': 'Nobody', 'playing': true, 'positionMs': 61000, 'durationMs': 200000, 'volume': 60});
  @override
  Future<bool> control(PairedDevice peer, String action, [num? value, String? only]) async {
    pressed.add('${peer.id} $action');
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Player extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  @override
  Track? get current => null;
  @override
  bool get playing => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// One device, whose answers the test holds back.
class _Slow extends _Sync {
  _Slow() {
    devices.removeLast();
  }
  final asked = <Completer<RemoteState?>>[];
  @override
  Future<RemoteState?> remoteState(PairedDevice peer) => (asked..add(Completer())).last.future;
  @override
  Future<String?> playThere(PairedDevice peer) async => 'It didn’t work';
}

class _Playing extends _Player {
  @override
  Track get current => Track(id: 'saavn:1', title: 'Mine', artist: 'A', origin: TrackOrigin.saavn);
}

RemoteState _state(bool playing) => RemoteState('s', {'title': 'Song', 'playing': playing, 'positionMs': 1, 'durationMs': 200000});

Future<void> _open(WidgetTester tester, DeviceSyncService sync, PlayerService player) async {
  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<DeviceSyncService?>.value(value: sync),
      ChangeNotifierProvider<DeviceSyncService>.value(value: sync),
      ChangeNotifierProvider<PlayerService>.value(value: player),
    ],
    child: MaterialApp(theme: ThemeData(splashFactory: NoSplash.splashFactory), home: const Scaffold(body: Center(child: DevicesButton()))),
  ));
  await tester.tap(find.byType(DevicesButton));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> answer(WidgetTester tester, Completer<RemoteState?> asked, {required bool playing}) async {
  asked.complete(_state(playing));
  await tester.pump();
  await tester.pump();
}

void main() {
  testWidgets('on a phone, what went wrong can be read in the sheet', (tester) async {
    tester.view
      ..physicalSize = const Size(390, 844)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sync = _Slow();
    await _open(tester, sync, _Playing());
    await answer(tester, sync.asked.single, playing: true);
    await tester.tap(find.text('Play there'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('It didn’t work').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('an answer from before a button was pressed doesn’t undo it', (tester) async {
    final sync = _Slow();
    await _open(tester, sync, _Player());
    await answer(tester, sync.asked.single, playing: true);
    // Asked just before the press, answered after it.
    await tester.pump(const Duration(seconds: 1));
    expect(sync.asked, hasLength(2));
    await tester.tap(find.byTooltip('Pause'));
    await tester.pump();
    expect(sync.asked, hasLength(3), reason: 'asked anew at once');
    await answer(tester, sync.asked[2], playing: false);
    expect(find.byTooltip('Play'), findsOneWidget);
    await answer(tester, sync.asked[1], playing: true);
    expect(find.byTooltip('Play'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });


  testWidgets('a paired device shows what it plays and takes the buttons', (tester) async {
    final sync = _Sync();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<DeviceSyncService?>.value(value: sync),
        ChangeNotifierProvider<DeviceSyncService>.value(value: sync),
        ChangeNotifierProvider<PlayerService>.value(value: _Player()),
      ],
      child: const MaterialApp(home: Scaffold(body: Center(child: DevicesButton()))),
    ));
    await tester.tap(find.byTooltip('Devices'));
    await tester.pumpAndSettle();
    expect(find.text('A made-up song · Nobody'), findsOneWidget);
    expect(find.textContaining('Arion has to be open on it'), findsOneWidget);
    expect(find.text('Play here'), findsOneWidget);
    expect(find.text('Play there'), findsNothing, reason: 'nothing on here');
    await tester.tap(find.byTooltip('Pause'));
    await tester.tap(find.byTooltip('Next'));
    await tester.pumpAndSettle();
    expect(sync.pressed, ['a pause', 'a next']);
    // Closed, it stops asking.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
  });

  testWidgets('shuffle, repeat and the heart are there when the other device tells of them', (tester) async {
    final sync = _Slow();
    await _open(tester, sync, _Player());
    await answer(tester, sync.asked.single, playing: true);
    expect(find.byTooltip('Shuffle'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    sync.asked.last.complete(RemoteState('s', {'title': 'Song', 'playing': true, 'shuffle': 2, 'repeat': 1, 'liked': true}));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byTooltip('Shuffle'));
    await tester.pump();
    await tester.tap(find.byTooltip('Repeat'));
    await tester.pump();
    await tester.tap(find.byTooltip('Remove from Liked Songs'));
    await tester.pumpAndSettle();
    expect(sync.pressed, ['a shuffle', 'a repeat']);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(sync.pressed.last, 'a like');
    await tester.pumpWidget(const SizedBox());
  });
}
