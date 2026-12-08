import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../l10n/tr.dart';

/// A short, translated sentence for [error] that a listener can act on,
/// instead of "SocketException: OS Error: Connection reset by peer, errno = 54".
///
/// Errors this app raises itself with a readable message ([Exception]s made
/// with `Exception('…')`, [FormatException], [HttpException]) keep that
/// message without the type name in front.
String friendlyError(Object error) {
  if (error is SocketException) {
    if (error.message == 'Offline mode') return tr('Offline mode is on');
    return tr('No connection. Check your internet and try again.');
  }
  if (error is TimeoutException) return tr('The server took too long to answer. Try again.');
  if (error is HandshakeException || error is TlsException) return tr('A secure connection couldn’t be made.');
  if (error is FileSystemException) {
    final code = error.osError?.errorCode;
    // ENOSPC (28) on Linux/Android/macOS, ERROR_DISK_FULL (112) on Windows.
    if (code == 28 || code == 112) return tr('This device is out of storage space.');
    // EACCES/EPERM, ERROR_ACCESS_DENIED.
    if (code == 13 || code == 1 || code == 5) return tr('Arion isn’t allowed to use that folder.');
    return tr('A file couldn’t be read or written.');
  }
  var text = '$error';
  text = text.replaceFirst(_typePrefix, '');
  return text.isEmpty ? tr('Something went wrong.') : text;
}

final _typePrefix = RegExp(r'^\w*(Exception|Error): ');

/// For `catch` blocks that carry on without the failed step: notes what
/// failed in the debug log rather than hiding it.
void logError(String what, Object error) => debugPrint('$what: $error');
