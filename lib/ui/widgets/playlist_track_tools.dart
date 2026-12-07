import 'package:flutter/material.dart';

import '../../core/track.dart';
import '../../l10n/tr.dart';

enum PlaylistTrackOrder { original, title, artist, album }

/// View controls leave the saved playlist and its track order alone.
class PlaylistTrackView {
  const PlaylistTrackView({
    this.query = '',
    this.order = PlaylistTrackOrder.original,
    this.downloadedOnly = false,
  });

  final String query;
  final PlaylistTrackOrder order;
  final bool downloadedOnly;

  bool get filtered => query.trim().isNotEmpty || downloadedOnly;
  bool get canReorder => !filtered && order == PlaylistTrackOrder.original;

  PlaylistTrackView copyWith({
    String? query,
    PlaylistTrackOrder? order,
    bool? downloadedOnly,
  }) => PlaylistTrackView(
    query: query ?? this.query,
    order: order ?? this.order,
    downloadedOnly: downloadedOnly ?? this.downloadedOnly,
  );

  List<Track> apply(
    List<Track> tracks, {
    required bool Function(Track) onDevice,
  }) {
    if (canReorder) return tracks;
    final words = query
        .toLowerCase()
        .trim()
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .toList();
    bool matches(Track t) {
      if (downloadedOnly && !onDevice(t)) return false;
      if (words.isEmpty) return true;
      final text = '${t.title} ${t.artist} ${t.album}'.toLowerCase();
      return words.every(text.contains);
    }

    final hits = [
      for (final pair in tracks.indexed)
        if (matches(pair.$2)) pair,
    ];
    if (order == PlaylistTrackOrder.original) {
      return [for (final (_, track) in hits) track];
    }
    String field(Track t) => switch (order) {
      PlaylistTrackOrder.artist => t.artist,
      PlaylistTrackOrder.album => t.album,
      _ => t.title,
    };
    final keyed = [
      for (final (index, track) in hits)
        (index, track, field(track).toLowerCase()),
    ];
    keyed.sort((a, b) {
      final comparison = a.$3.compareTo(b.$3);
      return comparison == 0 ? a.$1.compareTo(b.$1) : comparison;
    });
    return [for (final (_, track, _) in keyed) track];
  }
}

class PlaylistTrackTools extends StatefulWidget {
  const PlaylistTrackTools({
    super.key,
    required this.view,
    required this.onChanged,
    this.likedSongs = false,
  });

  final PlaylistTrackView view;
  final ValueChanged<PlaylistTrackView> onChanged;
  final bool likedSongs;

  @override
  State<PlaylistTrackTools> createState() => _PlaylistTrackToolsState();
}

class _PlaylistTrackToolsState extends State<PlaylistTrackTools> {
  late final _search = TextEditingController(text: widget.view.query);

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    final labels = {
      PlaylistTrackOrder.original: tr(
        widget.likedSongs ? 'Recently liked' : 'Playlist order',
      ),
      PlaylistTrackOrder.title: tr('Title'),
      PlaylistTrackOrder.artist: tr('Artist'),
      PlaylistTrackOrder.album: tr('Album'),
    };
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  onChanged: (value) =>
                      widget.onChanged(view.copyWith(query: value)),
                  onTapOutside: (_) => FocusScope.of(context).unfocus(),
                  decoration: InputDecoration(
                    isDense: true,
                    border: const OutlineInputBorder(),
                    hintText: tr(
                      widget.likedSongs
                          ? 'Find in Liked Songs'
                          : 'Find in playlist',
                    ),
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: view.query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: tr('Clear search'),
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () {
                              _search.clear();
                              widget.onChanged(view.copyWith(query: ''));
                            },
                          ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: tr(
                  view.downloadedOnly
                      ? 'Show all songs'
                      : 'Songs on this device only',
                ),
                isSelected: view.downloadedOnly,
                icon: const Icon(Icons.download_for_offline_outlined),
                selectedIcon: Icon(
                  Icons.download_done_rounded,
                  color: Theme.of(context).colorScheme.primary,
                ),
                onPressed: () => widget.onChanged(
                  view.copyWith(downloadedOnly: !view.downloadedOnly),
                ),
              ),
              PopupMenuButton<PlaylistTrackOrder>(
                tooltip: tr('Sort by {0}', [labels[view.order]]),
                icon: const Icon(Icons.sort_rounded),
                onSelected: (order) =>
                    widget.onChanged(view.copyWith(order: order)),
                itemBuilder: (_) => [
                  for (final entry in labels.entries)
                    CheckedPopupMenuItem(
                      value: entry.key,
                      checked: view.order == entry.key,
                      child: Text(entry.value),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
