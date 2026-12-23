import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android's own "play on" picker: phone speaker, headphones, Bluetooth.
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
