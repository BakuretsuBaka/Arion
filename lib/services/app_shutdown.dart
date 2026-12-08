import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Saves that must finish before Arion quits.
///
/// `exit()` ends the process immediately, so a like made a moment ago, the
/// playback position or a cache index still waiting on its save timer would
/// be lost. Services that save in the background register a flush here, and
/// every place that quits the app calls [quit] instead of `exit(0)`.
class AppShutdown {
  AppShutdown._();

  static final _flushes = <Future<void> Function()>[];

  static void register(Future<void> Function() flush) => _flushes.add(flush);

  /// Runs every registered flush; gives up waiting after [limit] so a stuck
  /// disk can't stop the app from quitting.
  static Future<void> flushAll({Duration limit = const Duration(seconds: 3)}) async {
    await Future.wait([
      for (final flush in _flushes)
        Future(flush).catchError((Object e) => debugPrint('Could not save before quitting: $e')),
    ]).timeout(limit, onTimeout: () => const []);
  }

  static Future<Never> quit([int code = 0]) async {
    await flushAll();
    exit(code);
  }
}
