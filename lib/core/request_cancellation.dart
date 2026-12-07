import 'dart:async';

/// Carries a search's cancellation signal through source and transport calls.
class RequestCancellation {
  static final _key = Object();
  static RequestCancellation? get current =>
      Zone.current[_key] as RequestCancellation?;

  final _cancelled = Completer<void>();
  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get signal => _cancelled.future;

  Future<T> run<T>(Future<T> Function() work) =>
      runZoned(work, zoneValues: {_key: this});

  void cancel() {
    if (!isCancelled) _cancelled.complete();
  }
}
