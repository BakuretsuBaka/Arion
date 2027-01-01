import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:screen_retriever/screen_retriever.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

/// Desktop only: reopens the window at the size, place and maximized state
/// it had last time.
class WindowState with WindowListener {
  WindowState._(this._prefs);
  final SharedPreferences _prefs;
  Timer? _save;

  static const _boundsKey = 'window_bounds';
  static const _maximizedKey = 'window_maximized';
  static const _firstSize = Size(1280, 800);

  /// True while the small mini-player window is shown (its size isn't saved).
  static bool suspended = false;

  static bool get supported => Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  static Future<void> restore(SharedPreferences prefs) async {
    if (!supported) return;
    try {
      await windowManager.ensureInitialized();
      await windowManager.setMinimumSize(const Size(380, 520));
      final saved = prefs.getStringList(_boundsKey)?.map(double.tryParse).toList();
      if (saved != null && saved.length == 4 && saved.every((v) => v != null)) {
        final r = Rect.fromLTWH(saved[0]!, saved[1]!, saved[2]!, saved[3]!);
        if (await _onAScreen(r)) {
          await windowManager.setBounds(r);
        } else {
          // That monitor isn't connected any more: keep the size, center it.
          await windowManager.setSize(r.size);
          await windowManager.center();
        }
      } else {
        await windowManager.setSize(_firstSize);
        await windowManager.center();
      }
      if (prefs.getBool(_maximizedKey) ?? false) await windowManager.maximize();
      windowManager.addListener(WindowState._(prefs));
    } catch (_) {
      // Never keep the app from starting over a window size.
    }
  }

  /// At least a 100px corner of the window must land on some display.
  static Future<bool> _onAScreen(Rect r) async {
    final displays = await screenRetriever.getAllDisplays();
    return displays.any((d) {
      final pos = d.visiblePosition ?? Offset.zero;
      final area = pos & (d.visibleSize ?? d.size);
      final overlap = area.intersect(r);
      return overlap.width >= 100 && overlap.height >= 100;
    });
  }

  void _scheduleSave() {
    if (suspended) return;
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 400), () async {
      if (suspended || await windowManager.isMaximized() || await windowManager.isFullScreen() || await windowManager.isMinimized()) {
        return;
      }
      final b = await windowManager.getBounds();
      await _prefs.setStringList(_boundsKey, [b.left, b.top, b.width, b.height].map((v) => '$v').toList());
    });
  }

  @override
  void onWindowResized() => _scheduleSave();

  @override
  void onWindowMoved() => _scheduleSave();

  // Linux only tells of each step.
  @override
  void onWindowResize() {
    if (Platform.isLinux) _scheduleSave();
  }

  @override
  void onWindowMove() {
    if (Platform.isLinux) _scheduleSave();
  }

  @override
  void onWindowMaximize() => _prefs.setBool(_maximizedKey, true);

  @override
  void onWindowUnmaximize() {
    if (!suspended) _prefs.setBool(_maximizedKey, false);
  }
}
