import 'package:arion/services/audio_output.dart';
import 'package:arion/services/device_sync.dart';
import 'package:arion/ui/devices_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

const _channel = MethodChannel('arion/output');

void main() {
  testWidgets('the devices button shows what the sound goes to', (tester) async {
    Object? now = {'kind': 'bluetooth', 'name': 'Kitchen speaker'};
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async => call.method == 'current' ? now : true);
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    Future<void> change(Object? to) async {
      now = to;
      await messenger.handlePlatformMessage(
          _channel.name, _channel.codec.encodeMethodCall(MethodCall('changed', to)), (_) {});
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(Provider<DeviceSyncService?>.value(
      value: null,
      child: const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 200,
              child: Column(children: [
                Align(alignment: Alignment.centerLeft, child: OutputButton(named: true)),
                OutputButton(iconSize: 22),
              ]),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    // What was already connected when Arion started.
    expect(find.byIcon(Icons.bluetooth_audio_rounded), findsNWidgets(2));
    expect(find.text('Kitchen speaker'), findsOneWidget, reason: 'only the one in the big player is named');

    final named = tester.getCenter(find.byIcon(Icons.bluetooth_audio_rounded).first);
    await change(null);
    expect(find.byIcon(Icons.speaker_group_outlined), findsNWidgets(2));
    expect(tester.getCenter(find.byIcon(Icons.speaker_group_outlined).first), named, reason: 'the icon stays in place');

    await change({'kind': 'wired', 'name': ''});
    expect(find.text('Headphones'), findsOneWidget);
    await change({'kind': 'bluetooth', 'name': 'A very long name that somebody gave their headphones'});
    expect(tester.takeException(), isNull);

    // Changed while the app slept, and nobody said so.
    now = null;
    for (final state in [
      AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused,
      AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(AudioOutput.instance.value, isNull);
    expect(find.byIcon(Icons.speaker_group_outlined), findsNWidgets(2));
  });
}
