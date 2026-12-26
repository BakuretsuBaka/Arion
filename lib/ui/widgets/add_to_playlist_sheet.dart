import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/track.dart';
import '../../l10n/tr.dart';
import '../../services/user_library.dart';
import '../playlist_actions.dart' show PlaylistCover;
import 'track_actions.dart' show askName;

/// What was ticked and unticked, and a playlist made while choosing.
typedef PlaylistChoice = ({List<Playlist> add, List<Playlist> remove, String? created});

/// Spotify's "Save in": your playlists with their pictures, a search, and a
/// tick for each that has the songs. Nothing changes until Done, apart from
/// making a new playlist.
class AddToPlaylistSheet extends StatefulWidget {
  const AddToPlaylistSheet({super.key, required this.tracks, this.popup = false});

  /// Beside the mouse on a computer, smaller than the sheet from the bottom.
  final bool popup;

  final List<Track> tracks;

  @override
  State<AddToPlaylistSheet> createState() => _AddToPlaylistSheetState();
}

class _AddToPlaylistSheetState extends State<AddToPlaylistSheet> {
  /// Ticked when it opened: the playlists that already have every song.
  late final Set<Playlist> _had = () {
    final user = context.read<UserLibrary>();
    final ids = [for (final t in widget.tracks) user.hostCopy(t.id)?.id ?? t.id];
    return {
      for (final pl in user.orderedPlaylists)
        if (ids.isNotEmpty && ids.every(pl.trackIds.toSet().contains)) pl,
    };
  }();
  late final Set<Playlist> _picked = {..._had};
  String _query = '';
  String? _created;

  Future<void> _create() async {
    final user = context.read<UserLibrary>();
    final name = await askName(context);
    if (name == null || name.trim().isEmpty || !mounted) return;
    final made = user.createPlaylist(name, tracks: widget.tracks);
    setState(() {
      _had.add(made);
      _picked.add(made);
      _created = made.name;
    });
  }

  void _toggle(Playlist pl) => setState(() => _picked.contains(pl) ? _picked.remove(pl) : _picked.add(pl));

  void _done() => Navigator.pop<PlaylistChoice>(context, (
    add: [..._picked.difference(_had)],
    remove: [..._had.difference(_picked)],
    created: _created,
  ));

  @override
  Widget build(BuildContext context) {
    final user = context.watch<UserLibrary>();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final wanted = _query.trim().toLowerCase();
    final shown = [
      for (final pl in user.orderedPlaylists)
        if (pl.name.toLowerCase().contains(wanted)) pl,
    ];
    final media = MediaQuery.of(context);
    return Padding(
      // Above the keyboard while searching.
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: SafeArea(
        child: SizedBox(
          // The same height whatever the search finds, so it doesn't jump.
          height: widget.popup ? 420 : (media.size.height - media.viewInsets.bottom) * 0.8,
          child: Column(children: [
            Padding(
              padding: EdgeInsets.fromLTRB(20, widget.popup ? 12 : 0, 12, 12),
              child: Row(children: [
                Expanded(child: Text(tr('Add to playlist'), style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700))),
                TextButton.icon(onPressed: _create, icon: const Icon(Icons.add_rounded), label: Text(tr('New playlist'))),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                onChanged: (v) => setState(() => _query = v),
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: scheme.surfaceContainerHighest,
                  hintText: tr('Find a playlist'),
                  prefixIcon: const Icon(Icons.search_rounded),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                ),
              ),
            ),
            Expanded(
              child: shown.isEmpty
                  ? Center(child: Text(wanted.isEmpty ? tr('No playlists yet') : tr('No playlists found'), style: TextStyle(color: scheme.onSurfaceVariant)))
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 8),
                      itemCount: shown.length,
                      itemBuilder: (context, i) {
                        final pl = shown[i];
                        final on = _picked.contains(pl);
                        return Semantics(
                          checked: on,
                          child: InkWell(
                            onTap: () => _toggle(pl),
                            child: Padding(
                              padding: EdgeInsets.symmetric(horizontal: 16, vertical: widget.popup ? 6 : 8),
                              child: Row(children: [
                                PlaylistCover(playlist: pl, size: widget.popup ? 40 : 56, radius: 6),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    Text(pl.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium),
                                    const SizedBox(height: 2),
                                    Row(children: [
                                      if (user.isOffline(pl)) ...[
                                        Icon(Icons.download_for_offline_rounded, size: 16, color: scheme.primary),
                                        const SizedBox(width: 4),
                                      ],
                                      Text(songCountText(pl.trackIds.length), style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                                    ]),
                                  ]),
                                ),
                                const SizedBox(width: 12),
                                Icon(
                                  on ? Icons.check_circle_rounded : Icons.add_circle_outline_rounded,
                                  size: 28,
                                  color: on ? scheme.primary : scheme.onSurfaceVariant,
                                ),
                              ]),
                            ),
                          ),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(160, 48), shape: const StadiumBorder()),
                onPressed: _done,
                child: Text(tr('Done')),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
