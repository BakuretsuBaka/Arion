import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;

/// The phone's own "play on" picker: speaker, headphones, Bluetooth, and
/// AirPlay on iPhone.
/// False when nothing could be opened.
Future<bool> showAudioOutputs() async {
  try {
    return await const MethodChannel('arion/output').invokeMethod<bool>('show') ?? false;
  } on PlatformException catch (e) {
    debugPrint('Could not show the audio outputs: ${e.code}');
    return false;
  } on MissingPluginException {
    return false;
  }
}

enum OutputKind { bluetooth, wired, airplay, car, other }

/// What the phone plays on, null for its own speaker or when it doesn't say.
/// [name] is empty when the device has none.
class AudioOutput extends ValueNotifier<({OutputKind kind, String name})?> {
  AudioOutput._() : super(null) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') _take(call.arguments);
    });
    // A change while the app sleeps may never be told.
    AppLifecycleListener(onResume: refresh);
    refresh();
  }

  static final instance = AudioOutput._();
  static const _channel = MethodChannel('arion/output');

  Future<void> refresh() async {
    try {
      _take(await _channel.invokeMethod<Object?>('current'));
    } on PlatformException catch (e) {
      debugPrint('Could not read the audio output: ${e.code}');
    } on MissingPluginException {
      // Not on this platform.
    }
  }

  void _take(Object? output) => value = switch (output) {
        {'kind': final String kind, 'name': final String name} => (
            kind: OutputKind.values.asNameMap()[kind] ?? OutputKind.other,
            name: name.trim(),
          ),
        _ => null,
      };
}
