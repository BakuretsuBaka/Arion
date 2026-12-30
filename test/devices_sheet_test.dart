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
  Null get current => null;
  @override
  bool get playing => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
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
}
