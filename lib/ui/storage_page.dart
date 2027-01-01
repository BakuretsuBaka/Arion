import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../services/artwork_cache.dart';
import '../services/automatic_cover_backfill.dart';
import '../services/cover_backfill.dart';
import '../services/library.dart';
import '../services/lyrics.dart';
import '../services/hls.dart' show hlsCacheDirectory;
import '../services/settings.dart';
import '../services/user_library.dart';
import 'widgets/track_actions.dart' show toast;
import '../l10n/tr.dart';
import '../services/player.dart';
import 'widgets/mini_player.dart';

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
  CoverBackfill? _backfill;
  CoverBackfillProgress? _coverProgress;

  @override
  void dispose() {
    _backfill?.cancel();
    super.dispose();
  }

  Future<void> _addAlbumCovers() async {
    final library = context.read<LibraryService>();
    final user = context.read<UserLibrary>();
    final settings = context.read<SettingsService>();
    final operation = CoverBackfill(context.read<ArtworkCache>());
    final automatic = context.read<AutomaticCoverBackfill?>();
    final files = coverBackfillFiles(library, user).toList(growable: false);
    setState(() {
      _backfill = operation;
      _coverProgress = null;
    });
    Future<CoverBackfillProgress> run() => operation.run(
      files,
      onProgress: (progress) {
        if (mounted) setState(() => _coverProgress = progress);
      },
    );
    final result = await (automatic == null ? run() : automatic.duringManual(run));
    if (result.added > 0) {
      await library.scan([...settings.libraryFolders, settings.downloadFolder]);
    }
    if (!mounted) return;
    setState(() {
      _coverProgress = result;
      _backfill = null;
      if (result.added > 0) _parts = _measure();
    });
  }

  static Future<int> _dirSize(Directory d) async {
    if (!await d.exists()) return 0;
    var total = 0;
    try {
      await for (final e in d.list(recursive: true, followLinks: false)) {
        if (e is! File) continue;
        try {
          total += await e.length();
        } on FileSystemException {
          // Gone since it was listed: the rest still counts.
        }
      }
    } catch (e) {
      debugPrint('Could not measure a folder: $e');
    }
    return total;
  }

  Future<List<_Part>> _measure() async {
    final settings = context.read<SettingsService>();
    final lyrics = context.read<LyricsService>();
    final player = context.read<PlayerService>();
    final support = (await getApplicationSupportDirectory()).path;
    final tmp = await hlsCacheDirectory();
    return [
      _Part(tr('Downloads'), Icons.download_done_rounded, await _dirSize(Directory(settings.downloadFolder)), tr('Songs you saved for offline')),
      _Part(tr('Lyrics'), Icons.lyrics_outlined, await lyrics.cacheSize(), tr('Kept so they work offline'), clearable: true),
      _Part(tr('Temporary audio'), Icons.audiotrack_rounded, await _dirSize(tmp) + await player.loadedAheadSize(), tr('Songs loaded ahead and joined streams'), clearable: true),
      _Part(
          tr('Pictures'),
          Icons.image_outlined,
          await _dirSize(Directory(p.join(support, 'artist_images'))) +
              await _dirSize(Directory(p.join(support, 'playlist_covers'))) +
              await _dirSize(Directory(p.join(support, 'local_covers'))) +
              await _dirSize(Directory(p.join(support, 'song_covers'))) +
              await _dirSize(Directory(p.join(support, 'download_covers'))),
          tr('Artist photos and playlist covers')),
      _Part(
          tr('Game song lists'),
          Icons.sports_esports_rounded,
          await _dirSize(Directory(p.join(support, 'khinsider_songs'))) + await _dirSize(Directory(p.join(support, 'read_games'))),
          tr('For finding songs of game soundtracks by title')),
    ];
  }

  Future<void> _clearCache() async {
    final player = context.read<PlayerService>();
    await context.read<LyricsService>().clearCache();
    player.clearLoadedAhead();
    final d = await hlsCacheDirectory();
    var failed = false;
    try {
      if (await d.exists()) await d.delete(recursive: true);
    } on FileSystemException {
      // A song that is playing right now holds its file.
      failed = true;
    }
    if (!mounted) return;
    setState(() => _parts = _measure());
    toast(context, failed ? tr('Some audio is in use and was kept') : tr('Cache cleared'));
  }

  static String _fmt(int b) {
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    if (b < 1024 * 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
    return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final scanning = context.select<LibraryService, bool>(
      (library) => library.scanning,
    );
    final progress = _coverProgress;
    final colors = [scheme.primary, scheme.tertiary, scheme.secondary, scheme.outline, scheme.error];
    return Scaffold(
      bottomNavigationBar: const MiniPlayer(),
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
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Embed missing album covers')),
              subtitle: Text(
                tr(
                  'Adds artwork to downloaded and local audio files with no embedded image. Online lookup uses tagged artist and song title.',
                ),
              ),
            ),
            if (progress != null) ...[
              if (_backfill != null && progress.total > 0)
                LinearProgressIndicator(
                  value: progress.checked / progress.total,
                ),
              Text(
                tr('Checked {0}/{1} · Added {2} · Errors {3}', [
                  progress.checked,
                  progress.total,
                  progress.added,
                  progress.failed,
                ]),
              ),
            ],
            FilledButton.tonalIcon(
              onPressed:
                  _backfill?.cancel ?? (scanning ? null : _addAlbumCovers),
              icon: Icon(
                _backfill == null
                    ? Icons.image_search_rounded
                    : Icons.stop_rounded,
              ),
              label: Text(
                tr(
                  _backfill == null
                      ? 'Find and embed covers'
                      : 'Stop adding covers',
                ),
              ),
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
