import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/song_tags.dart';
import '../../core/track.dart';
import '../../l10n/tr.dart';
import '../../services/settings.dart';
import '../../sources/source.dart';
import '../../sources/youtube_music.dart';
import 'result_cards.dart';
import 'tag_chips.dart';

/// Under an album, after its release details: its tags, and YouTube Music's
/// other versions of it.
class AlbumExtras extends StatefulWidget {
  const AlbumExtras({super.key, required this.tracks});
  final List<Track> tracks;

  @override
  State<AlbumExtras> createState() => _AlbumExtrasState();
}

class _AlbumExtrasState extends State<AlbumExtras> {
  YouTubeMusicSource? _youtube;
  String? _album;
  Future<List<OnlineResult>>? _versions;

  void _ask() {
    final first = widget.tracks.firstOrNull;
    final album = first?.origin == TrackOrigin.youtube && (first?.albumId?.startsWith('MPRE') ?? false) ? first!.albumId : null;
    if (album == _album) return;
    _album = album;
    _youtube = context.read<List<OnlineSource>?>()?.whereType<YouTubeMusicSource>().firstOrNull;
    _versions = album == null ? null : _youtube?.otherVersions(album);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ask();
  }

  @override
  void didUpdateWidget(AlbumExtras old) {
    super.didUpdateWidget(old);
    _ask();
  }

  @override
  Widget build(BuildContext context) {
    final showTags = context.watch<SettingsService?>()?.tagChips ?? false;
    final tags = showTags ? SongTags.of([for (final t in widget.tracks) t.id]) : const <String>[];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (tags.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(20, 16, 20, 0), child: TagChips(tags: tags)),
      if (_versions != null)
        FutureBuilder<List<OnlineResult>>(
          future: _versions,
          builder: (context, snapshot) {
            final found = snapshot.data ?? const <OnlineResult>[];
            if (found.isEmpty) return const SizedBox.shrink();
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
                child: Text(tr('Other versions'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              ),
              CardRow(children: [for (final r in found) CollectionCard(result: r, source: _youtube!, showSource: false)]),
            ]);
          },
        ),
    ]);
  }
}
