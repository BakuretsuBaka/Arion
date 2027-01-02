import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/track.dart';
import '../../core/track_query.dart';
import '../../services/year_lookup.dart';
import '../../services/genre_lookup.dart';
import '../../l10n/tr.dart';
import 'findable.dart';

enum PlaylistTrackOrder { original, title, artist, album, added, duration }

/// View controls leave the saved playlist and its track order alone.
class PlaylistTrackView {
  const PlaylistTrackView({
    this.query = '',
    this.order = PlaylistTrackOrder.original,
    this.downloadedOnly = false,
    this.descending = false,
  });

  final bool descending;
  final String query;
  final PlaylistTrackOrder order;
  final bool downloadedOnly;

  bool get filtered => query.trim().isNotEmpty || downloadedOnly;
  /// Whether [other] lists the same songs in the same order.
  bool sameAs(PlaylistTrackView other) =>
      query.trim() == other.query.trim() &&
      order == other.order &&
      downloadedOnly == other.downloadedOnly &&
      descending == other.descending;

  bool get canReorder => !filtered && order == PlaylistTrackOrder.original;

  PlaylistTrackView copyWith({
    String? query,
    PlaylistTrackOrder? order,
    bool? downloadedOnly,
    bool? descending,
  }) => PlaylistTrackView(
    query: query ?? this.query,
    order: order ?? this.order,
    downloadedOnly: downloadedOnly ?? this.downloadedOnly,
    descending: descending ?? this.descending,
  );

  /// What clicking a column header does, like Spotify: sort, reverse, then
  /// back to the list's own order. The title column goes on to the artist.
  PlaylistTrackView clicked(PlaylistTrackOrder column) {
    PlaylistTrackView sorted(PlaylistTrackOrder o, [bool down = false]) => copyWith(order: o, descending: down);
    final onColumn = order == column || (column == PlaylistTrackOrder.title && order == PlaylistTrackOrder.artist);
    if (column == PlaylistTrackOrder.original) return sorted(column);
    if (!onColumn) return sorted(column);
    if (!descending) return sorted(order, true);
    return sorted(column == PlaylistTrackOrder.title && order == PlaylistTrackOrder.title ? PlaylistTrackOrder.artist : PlaylistTrackOrder.original);
  }

  List<Track> apply(
    List<Track> tracks, {
    required bool Function(Track) onDevice,
    DateTime? Function(Track)? addedAt,
  }) {
    if (canReorder) return tracks;
    if (query.toLowerCase().contains('year:')) YearLookup.shared?.want(tracks);
    if (query.toLowerCase().contains('genre:')) GenreLookup.shared?.want(tracks);
    final found = trackMatcher(query, genresOf: GenreLookup.genresOf, yearOf: YearLookup.yearFor);
    bool matches(Track t) => (!downloadedOnly || onDevice(t)) && found(t);

    final hits = [
      for (final pair in tracks.indexed)
        if (matches(pair.$2)) pair,
    ];
    if (order == PlaylistTrackOrder.original) {
      return [for (final (_, track) in hits) track];
    }
    // Songs without the value count as smallest, so they gather at one end.
    Comparable<Object> field(Track t) => switch (order) {
      PlaylistTrackOrder.artist => t.artist.toLowerCase(),
      PlaylistTrackOrder.album => t.album == 'Unknown album' ? '' : t.shownAlbum.toLowerCase(),
      PlaylistTrackOrder.added => addedAt?.call(t)?.millisecondsSinceEpoch ?? 0,
      PlaylistTrackOrder.duration => t.duration?.inMilliseconds ?? 0,
      _ => t.title.toLowerCase(),
    } as Comparable<Object>;
    final keyed = [
      for (final (index, track) in hits)
        (index, track, field(track)),
    ];
    keyed.sort((a, b) {
      final comparison = a.$3.compareTo(b.$3);
      if (comparison == 0) return a.$1.compareTo(b.$1);
      return descending ? -comparison : comparison;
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
    this.compact = false,
    this.inline = false,
    this.isAlbum = false, this.isArtist = false,
    this.dates = true,
  });

  /// What the list can be sorted by: an album page has no album order of its
  /// own to offer twice, and some lists have no dates.
  final bool isAlbum;

  /// An artist’s page: its list is no playlist.
  final bool isArtist;
  final bool dates;

  /// Part of the action row, so without room of its own around it.
  final bool inline;

  /// On wide windows: right-aligned, the search folded into a magnifier.
  final bool compact;
  final PlaylistTrackView view;
  final ValueChanged<PlaylistTrackView> onChanged;
  final bool likedSongs;

  @override
  State<PlaylistTrackTools> createState() => _PlaylistTrackToolsState();
}

class _PlaylistTrackToolsState extends State<PlaylistTrackTools> {
  late final _search = TextEditingController(text: widget.view.query);
  final _focus = FocusNode();

  /// Wide windows show only a magnifier until it is clicked, like Spotify.
  bool _open = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _search.text.isEmpty && _open) setState(() => _open = false);
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// The magnifier or ⌘F: shows the box and puts the cursor in it.
  void _find() {
    setState(() => _open = true);
    _focus.requestFocus();
    _search.selection = TextSelection(baseOffset: 0, extentOffset: _search.text.length);
  }

  void _clear() {
    _search.clear();
    widget.onChanged(widget.view.copyWith(query: ''));
  }

  Widget _field(BuildContext context, String hint) {
    final scheme = Theme.of(context).colorScheme;
    final shape = OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none);
    const iconBox = BoxConstraints(minWidth: 36, minHeight: 36);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          _clear();
          _focus.unfocus();
        },
      },
      child: TextField(
        controller: _search,
        focusNode: _focus,
        style: const TextStyle(fontSize: 14),
        textAlignVertical: TextAlignVertical.center,
        onChanged: (value) => widget.onChanged(widget.view.copyWith(query: value)),
        onTapOutside: (_) => _focus.unfocus(),
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: scheme.surfaceContainerHighest,
          border: shape,
          enabledBorder: shape,
          focusedBorder: shape,
          contentPadding: const EdgeInsets.symmetric(vertical: 8),
          hintText: hint,
          hintStyle: TextStyle(color: scheme.onSurfaceVariant, fontSize: 14),
          prefixIcon: const Icon(Icons.search_rounded, size: 18),
          prefixIconConstraints: iconBox,
          suffixIcon: widget.view.query.isEmpty
              ? null
              : IconButton(tooltip: tr('Clear search'), iconSize: 16, padding: EdgeInsets.zero, constraints: iconBox, icon: const Icon(Icons.close_rounded), onPressed: _clear),
          suffixIconConstraints: iconBox,
        ),
      ),
    );
  }
  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    final labels = {
      PlaylistTrackOrder.original: tr(
        widget.likedSongs ? 'Recently liked' : widget.isAlbum ? 'Album order' : widget.isArtist ? 'Default order' : 'Playlist order',
      ),
      PlaylistTrackOrder.title: tr('Title'),
      PlaylistTrackOrder.artist: tr('Artist'),
      if (!widget.isAlbum) PlaylistTrackOrder.album: tr('Album'),
      if (widget.dates) PlaylistTrackOrder.added: tr('Date added'),
      PlaylistTrackOrder.duration: tr('Duration'),
    };
    final compact = widget.compact;
    final hint = tr(widget.likedSongs ? 'Find in Liked Songs' : widget.isAlbum ? 'Find in album' : widget.isArtist ? 'Find in songs' : 'Find in playlist');
    return Findable(onFind: _find, child: Align(
      widthFactor: widget.inline ? 1 : null,
      heightFactor: widget.inline ? 1 : null,
      alignment: compact ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Padding(
          padding: widget.inline ? EdgeInsets.zero : const EdgeInsetsDirectional.fromSTEB(16, 4, 12, 8),
          child: Row(
            mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
            children: [
              if (!compact)
                Expanded(child: _field(context, hint))
              else if (_open || view.query.isNotEmpty)
                SizedBox(width: 260, child: _field(context, hint))
              else
                IconButton(
                  tooltip: hint,
                  icon: const Icon(Icons.search_rounded),
                  onPressed: _find,
                ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: tr(
                  view.downloadedOnly
                      ? 'Show all songs'
                      : 'Songs on this device only',
                ),
                isSelected: view.downloadedOnly,
                icon: const Icon(Icons.devices_rounded),
                selectedIcon: Icon(
                  Icons.devices_rounded,
                  color: Theme.of(context).colorScheme.primary,
                ),
                onPressed: () => widget.onChanged(
                  view.copyWith(downloadedOnly: !view.downloadedOnly),
                ),
              ),
              PopupMenuButton<PlaylistTrackOrder>(
                useRootNavigator: true,
                tooltip: tr('Sort by {0}', [labels[view.order]]),
                icon: const Icon(Icons.sort_rounded),
                onSelected: (order) =>
                    widget.onChanged(view.copyWith(order: order, descending: false)),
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
    ));
  }
}
