import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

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
