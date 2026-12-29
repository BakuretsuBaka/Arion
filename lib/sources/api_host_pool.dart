import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/request_cancellation.dart';

class SourceHttpException implements Exception {
  const SourceHttpException(this.uri, this.status, {this.deploymentError});

  final Uri uri;
  final int status;
  final String? deploymentError;

  bool get affectsHost =>
      status == 402 ||
      status == 408 ||
      status == 429 ||
      status >= 500 ||
      (deploymentError?.startsWith('DEPLOYMENT_') ?? false);

  @override
  String toString() => 'Exception: ${uri.host} returned HTTP $status';
}

/// Try compatible servers in priority order. A host-wide outage gets a short
/// cooldown, then the preferred host is eligible again automatically.
/// After [read]'s `enoughMisses` working hosts without the item, no more are
/// asked.
class ApiHostPool {
  ApiHostPool({DateTime Function()? now}) : _now = now ?? DateTime.now;

  static const cooldown = Duration(minutes: 1);
  final DateTime Function() _now;
  final _unavailable = <String, (DateTime, Object, StackTrace)>{};

  Future<T> read<T>(
    Iterable<String> hosts,
    Future<T> Function(String host) read, {
    required bool Function(T) usable,
    required Duration timeout,
    int? enoughMisses,
  }) async {
    final caller = RequestCancellation.current;
    (T,)? empty;
    (Object, StackTrace)? failure;
    var misses = 0;
    for (final host in hosts.toSet()) {
      if (misses == enoughMisses) break;
      if (caller?.isCancelled == true) throw http.RequestAbortedException();
      final previous = _unavailable[host];
      if (previous != null && _now().isBefore(previous.$1)) {
        failure ??= (previous.$2, previous.$3);
        continue;
      }
      final attempt = RequestCancellation();
      try {
        final result = await Future.any([
          attempt.run(() => read(host)).timeout(timeout),
          if (caller != null)
            caller.signal.then<T>((_) => throw http.RequestAbortedException()),
        ]);
        if (caller?.isCancelled == true) throw http.RequestAbortedException();
        if (identical(previous, _unavailable[host])) _unavailable.remove(host);
        if (usable(result)) return result;
        empty ??= (result,);
        misses++;
      } catch (error, trace) {
        if (caller?.isCancelled == true) rethrow;
        failure ??= (error, trace);
        if (error is SocketException && error.message == 'Offline mode') {
          rethrow;
        }
        // A missing item or a rejected query says nothing about other routes.
        if (error is! SourceHttpException || error.affectsHost) {
          _unavailable[host] = (_now().add(cooldown), error, trace);
        } else {
          misses++;
        }
      } finally {
        attempt.cancel();
      }
    }
    if (empty != null) return empty.$1;
    if (failure != null) Error.throwWithStackTrace(failure.$1, failure.$2);
    throw StateError('No API server configured');
  }
}
