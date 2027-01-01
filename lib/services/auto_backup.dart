import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'settings.dart';

/// Writes a backup into a folder you picked, at most once a day and only when
/// something changed. The last [keep] are kept; other files there are never
/// touched.
class AutoBackup extends ChangeNotifier {
  AutoBackup(this.settings, this.data, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  static const keep = 7;
  static final _own = RegExp(r'^arion-auto-backup-\d{4}-\d{2}-\d{2}(-[0-9a-f]{6})?\.json$');

  final SettingsService settings;

  /// What goes into a backup, without the time it was made.
  final Future<Map<String, dynamic>> Function() data;
  final DateTime Function() _now;
  Timer? _timer;
  Future<bool>? _running;

  /// The last attempt couldn't write the file.
  bool failed = false;

  void start() {
    _timer ??= Timer.periodic(const Duration(hours: 1), (_) => unawaited(run()));
    unawaited(run());
  }

  /// False only when a backup was due and couldn't be written.
  Future<bool> run({bool force = false}) {
    final before = _running;
    if (before != null && !force && _folder == settings.autoBackupFolder) return before;
    // One under way may be for the folder picked before, or not due.
    late final Future<bool> next;
    next = (before == null ? _run(force) : before.then((_) => _run(force))).whenComplete(() {
      if (identical(_running, next)) _running = null;
    });
    _folder = settings.autoBackupFolder;
    return _running = next;
  }

  /// The folder [_running] is for.
  String? _folder;

  Future<bool> _run(bool force) async {
    final folder = settings.autoBackupFolder;
    if (folder.isEmpty) return true;
    final now = _now();
    final since = now.millisecondsSinceEpoch - settings.autoBackupAt;
    if (!force && since >= 0 && since < const Duration(hours: 24).inMilliseconds) return true;
    try {
      final content = await data();
      final (hash, text) = await _encode(content, now.toIso8601String());
      if (force || hash != settings.autoBackupHash || _mine(folder).isEmpty) {
        String two(int n) => n.toString().padLeft(2, '0');
        final file = p.join(folder, 'arion-auto-backup-${now.year}-${two(now.month)}-${two(now.day)}-${settings.backupTag}.json');
        final part = File('$file.part');
        await part.writeAsString(text, flush: true);
        await part.rename(file);
        // Only this device's: the folder may be shared with another one.
        final all = _mine(folder);
        final old = all.take(all.length > keep ? all.length - keep : 0).toList();
        // All newer ones far smaller: the library may have been lost, and the
        // newest of these is the way back.
        if (old.isNotEmpty) {
          final sizes = [for (final f in all.skip(old.length)) await f.length()];
          final full = old.lastWhere((f) => f.lengthSync() > 2 * sizes.reduce(max), orElse: () => File(''));
          old.remove(full);
        }
        for (final f in old) {
          await f.delete();
        }
        if (folder != settings.autoBackupFolder) return true;
        settings.autoBackupHash = hash;
      }
      // Another folder has been picked meanwhile, which this says nothing about.
      if (folder != settings.autoBackupFolder) return true;
      settings.autoBackupAt = now.millisecondsSinceEpoch;
      _setFailed(false);
      return true;
    } catch (error) {
      debugPrint('Could not write the automatic backup: ${error is FileSystemException ? error.osError?.errorCode : error.runtimeType}');
      if (folder == settings.autoBackupFolder) _setFailed(true);
      return false;
    }
  }

  /// Off the UI thread: with a large library this takes a while.
  static Future<(String, String)> _encode(Map<String, dynamic> content, String at) => Isolate.run(() => (
    sha256.convert(utf8.encode(jsonEncode(content))).toString(),
    const JsonEncoder.withIndent(' ').convert({...content, 'exportedAt': at}),
  ));

  List<File> _mine(String folder) => [for (final f in _backups(folder)) if (p.basename(f.path).endsWith('-${settings.backupTag}.json')) f];

  /// Oldest first; the date is in the name.
  List<File> _backups(String folder) {
    final dir = Directory(folder);
    if (!dir.existsSync()) return [];
    return [
      for (final f in dir.listSync().whereType<File>())
        if (_own.hasMatch(p.basename(f.path))) f,
    ]..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
  }

  void _setFailed(bool value) {
    if (failed == value) return;
    failed = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
