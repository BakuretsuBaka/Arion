import 'package:flutter/foundation.dart';

/// The app's one offline-mode switch (Settings → Offline mode).
///
/// Each service that behaves differently offline registers with [bind]: it
/// is told the current value straight away and again on every change, so a
/// service can't be set up with one value and then miss the next change.
class OfflineMode extends ValueNotifier<bool> {
  OfflineMode(super.value);

  void bind(void Function(bool offline) apply) {
    apply(value);
    addListener(() => apply(value));
  }
}
