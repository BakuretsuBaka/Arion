import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../l10n/tr.dart';
import 'app_shutdown.dart';
import 'player.dart';
import 'window_state.dart';

/// Desktop only: the tray icon and the small always-on-top mini player.
class DesktopWindow {
  /// Whether the mini player is shown instead of the app.
  static final mini = ValueNotifier<bool>(false);

  static Rect? _before;
  static bool _wasMaximized = false;
  static TrayIcon? tray; // kept alive

  static Future<void> enterMini() async {
    if (!WindowState.supported || mini.value) return;
    try {
      _before = await windowManager.getBounds();
      WindowState.suspended = true;
      _wasMaximized = await windowManager.isMaximized();
      if (_wasMaximized) await windowManager.unmaximize();
      await windowManager.setMinimumSize(const Size(300, 130));
      await windowManager.setSize(const Size(360, 150));
      await windowManager.setAlwaysOnTop(true);
      await _resizable(false);
      mini.value = true;
    } catch (_) {
      WindowState.suspended = false;
    }
  }

  static Future<void> exitMini() async {
    if (!mini.value) return;
    mini.value = false;
    try {
      await windowManager.setAlwaysOnTop(false);
      await _resizable(true);
      await windowManager.setMinimumSize(const Size(380, 520));
      if (_before != null) await windowManager.setBounds(_before!);
      if (_wasMaximized) await windowManager.maximize();
    } catch (e) {
      debugPrint('Could not restore the window: $e');
    }
    WindowState.suspended = false;
  }

  /// The mini player is one size: no dragging its edges, no zoom button.
  static Future<void> _resizable(bool on) async {
    try {
      await windowManager.setResizable(on);
      // Linux has no such switch.
      if (!Platform.isLinux) await windowManager.setMaximizable(on);
    } catch (e) {
      debugPrint('Could not change whether the window resizes: $e');
    }
  }

  static Future<void> show() async {
    try {
      await windowManager.show();
      await windowManager.focus();
    } catch (e) {
      debugPrint('Could not show the window: $e');
    }
  }

  static _HideOnClose? _onClose;
  static const _mac = MethodChannel('arion/openfile');

  /// Whether closing the window hides it and the music goes on. Call after
  /// [startTray]: without a tray there'd be no way back (the Mac has its Dock).
  static Future<void> keepPlayingWhenClosed(bool keep) async {
    if (!WindowState.supported) return;
    final on = keep && (tray != null || Platform.isMacOS);
    try {
      if (_onClose == null) windowManager.addListener(_onClose = _HideOnClose());
      // Otherwise the Mac quits once its last window is gone from the screen.
      if (Platform.isMacOS) await _mac.invokeMethod('keepRunning', on);
      await windowManager.setPreventClose(on);
    } catch (e) {
      debugPrint('Could not change what closing the window does: $e');
    }
  }

  static void Function()? _relabel;

  /// The tray menu in the app's language, after it changed.
  static void relabelTray() => _relabel?.call();

  /// A tray icon with Show / Play-Pause / Next / Previous / Mini player / Quit.
  /// Without a tray (some Linux desktops) the app just works as before.
  static Future<void> startTray(PlayerService player) async {
    if (!WindowState.supported) return;
    try {
      final data = await rootBundle.load('assets/tray_icon.png');
      final file = File(p.join(Directory.systemTemp.path, 'arion_tray_icon.png'));
      await file.writeAsBytes(data.buffer.asUint8List());
      final tray = TrayIcon.create();
      if (tray == null) return;
      DesktopWindow.tray = tray;
      tray.icon = Image.fromFile(file.path);
      if (Platform.isMacOS) tray.isIconTemplate = true;
      tray.setTooltip('Arion');

      final labels = <(MenuItem, String)>[];
      MenuItem item(String label, void Function() onTap) {
        final i = MenuItem.createWithLabelAndType(tr(label), MenuItemType.normal)!;
        labels.add((i, label));
        i.addListener((e) {
          if (e is MenuItemClickedEvent) onTap();
        });
        return i;
      }

      final playPause = item('Play', () => player.playing ? player.pause() : player.play());
      final menu = Menu.create()!
        ..addItem(item('Show Arion', show))
        ..addSeparator()
        ..addItem(playPause)
        ..addItem(item('Next', player.next))
        ..addItem(item('Previous', player.previous))
        ..addSeparator()
        ..addItem(item('Mini player', enterMini))
        ..addSeparator()
        ..addItem(item('Quit', AppShutdown.quit));
      tray.setContextMenu(menu);
      tray.setContextMenuTrigger(ContextMenuTrigger.rightClicked);
      tray.addListener((e) {
        if (e is TrayIconClickedEvent) show();
      });
      tray.setVisible(true);
      void relabel() {
        for (final (entry, label) in labels) {
          final t = tr(entry == playPause && player.playing ? 'Pause' : label);
          if (entry.label != t) entry.label = t;
        }
      }

      _relabel = relabel;
      player.addListener(relabel);
    } catch (e) {
      // ignore: avoid_print
      print('Tray icon unavailable: $e');
    }
  }
}

class _HideOnClose with WindowListener {
  @override
  void onWindowClose() async {
    if (await windowManager.isPreventClose()) await windowManager.hide();
  }
}
