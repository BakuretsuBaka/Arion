import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../services/lyrics.dart';
import '../services/settings.dart';
import 'widgets/track_actions.dart' show toast;
import '../l10n/tr.dart';

/// What Arion keeps on this device, and how big each part is.
class StoragePage extends StatefulWidget {
  const StoragePage({super.key});

  @override
  State<StoragePage> createState() => _StoragePageState();
}

class _Part {
  _Part(this.label, this.icon, this.bytes, this.note, {this.clearable = false});
  final String label;
  final IconData icon;
  final int bytes;
  final String note;
  final bool clearable;
}

class _StoragePageState extends State<StoragePage> {
  late Future<List<_Part>> _parts = _measure();

  static Future<int> _dirSize(Directory d) async {
    if (!await d.exists()) return 0;
    var total = 0;
    try {
      await for (final e in d.list(recursive: true, followLinks: false)) {
        if (e is File) total += await e.length();
      }
    } catch (_) {}
    return total;
  }

  Future<List<_Part>> _measure() async {
    final settings = context.read<SettingsService>();
    final lyrics = context.read<LyricsService>();
    final support = (await getApplicationSupportDirectory()).path;
    final tmp = Directory(p.join((await getTemporaryDirectory()).path, 'arion_hls'));
    return [
      _Part(tr('Downloads'), Icons.download_done_rounded, await _dirSize(Directory(settings.downloadFolder)), tr('Songs you saved for offline')),
      _Part(tr('Lyrics'), Icons.lyrics_outlined, await lyrics.cacheSize(), tr('Kept so they work offline'), clearable: true),
      _Part(tr('Temporary audio'), Icons.audiotrack_rounded, await _dirSize(tmp), tr('Joined streams made for playback'), clearable: true),
      _Part(
          tr('Pictures'),
          Icons.image_outlined,
          await _dirSize(Directory(p.join(support, 'artist_images'))) + await _dirSize(Directory(p.join(support, 'playlist_covers'))),
          tr('Artist photos and playlist covers')),
    ];
  }

  Future<void> _clearCache() async {
    await context.read<LyricsService>().clearCache();
    final d = Directory(p.join((await getTemporaryDirectory()).path, 'arion_hls'));
    if (await d.exists()) await d.delete(recursive: true);
    if (!mounted) return;
    setState(() => _parts = _measure());
    toast(context, tr('Cache cleared'));
  }

  static String _fmt(int b) {
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    if (b < 1024 * 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
    return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = [scheme.primary, scheme.tertiary, scheme.secondary, scheme.outline];
    return Scaffold(
      appBar: AppBar(title: Text(tr('Storage'))),
      body: FutureBuilder<List<_Part>>(
        future: _parts,
        builder: (context, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final parts = snap.data!;
          final total = parts.fold<int>(0, (a, b) => a + b.bytes);
          return ListView(padding: const EdgeInsets.all(16), children: [
            Text(_fmt(total), style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w800)),
            Text(tr('used by Arion'), style: TextStyle(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                height: 12,
                child: Row(children: [
                  for (final (i, part) in parts.indexed)
                    if (part.bytes > 0) Expanded(flex: (part.bytes * 1000 ~/ (total == 0 ? 1 : total)).clamp(1, 1000), child: ColoredBox(color: colors[i])),
                  if (total == 0) Expanded(child: ColoredBox(color: scheme.surfaceContainerHighest)),
                ]),
              ),
            ),
            const SizedBox(height: 16),
            for (final (i, part) in parts.indexed)
              ListTile(
                leading: Icon(part.icon, color: colors[i]),
                title: Text(part.label),
                subtitle: Text(part.note),
                trailing: Text(_fmt(part.bytes), style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: _clearCache,
              icon: const Icon(Icons.cleaning_services_rounded),
              label: Text(tr('Clear cache (lyrics and temporary audio)')),
            ),
          ]);
        },
      ),
    );
  }
}
