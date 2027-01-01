import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';

/// Whether a phone has any network, for the "No internet" line. A network
/// without internet behind it isn't noticed.
class NetworkStatus extends ChangeNotifier {
  NetworkStatus({
    Stream<List<ConnectivityResult>>? changes,
    Future<List<ConnectivityResult>> Function()? check,
    this.wait = const Duration(seconds: 3),
  }) : _check = check ?? Connectivity().checkConnectivity {
    _changes = (changes ?? Connectivity().onConnectivityChanged).listen(_take, onError: (Object _) {});
    // A change while the app sleeps may never be told.
    _resumed = AppLifecycleListener(onResume: refresh);
    refresh();
  }

  final Future<List<ConnectivityResult>> Function() _check;

  /// Going from Wi-Fi to mobile data has a moment without either.
  final Duration wait;

  late final StreamSubscription<List<ConnectivityResult>> _changes;
  late final AppLifecycleListener _resumed;
  Timer? _gone;
  bool _disposed = false;

  /// Counts what was heard of the network. An answer that took a while is
  /// dropped when something newer came in the meantime.
  int _heard = 0;

  bool _offline = false;
  bool get offline => _offline;

  /// Offline mode was switched on from the line, which then offers to switch
  /// it off again once there is a network.
  bool choseOfflineMode = false;

  /// "No internet" was closed: not said again until the network goes anew.
  bool _closed = false;
  bool get closed => _closed;

  /// Closes the line. The offer to leave Offline mode doesn't come back.
  void close() {
    _offline ? _closed = true : choseOfflineMode = false;
    notifyListeners();
  }

  Future<void> refresh() async {
    final asked = ++_heard;
    try {
      final results = await _check();
      if (asked == _heard) _take(results);
    } catch (_) {
      // Not known: nothing is said.
    }
  }

  static bool _none(List<ConnectivityResult> results) =>
      results.isNotEmpty && results.every((r) => r == ConnectivityResult.none);

  void _take(List<ConnectivityResult> results) {
    if (_disposed) return;
    _heard++;
    if (!_none(results)) {
      _gone?.cancel();
      _gone = null;
      _set(false);
    } else if (!_offline) {
      _gone ??= Timer(wait, () async {
        _gone = null;
        // Looked at again: the app may have slept in between.
        final asked = _heard;
        try {
          if (_none(await _check()) && asked == _heard) _set(true);
        } catch (_) {}
      });
    }
  }

  void _set(bool offline) {
    if (_disposed || _offline == offline) return;
    _offline = offline;
    _closed = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _gone?.cancel();
    _changes.cancel();
    _resumed.dispose();
    super.dispose();
  }
}

/// Whether the internet is there: one of these names can be looked up.
Future<bool> reachesInternet() async {
  Future<bool> known(String host) async {
    try {
      return (await InternetAddress.lookup(host).timeout(const Duration(seconds: 5))).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  return (await Future.wait([known('archive.org'), known('github.com'), known('music.youtube.com')])).contains(true);
}
