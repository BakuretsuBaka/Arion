import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/tr.dart';
import '../services/player.dart';
import '../services/settings.dart';
import '../services/user_library.dart';
import 'playlist_actions.dart';
import 'podcast_pages.dart' show EpisodeTile;
import 'widgets/track_actions.dart' show DownloadButton;
import 'widgets/mini_player.dart';
import 'widgets/open_once.dart';
import 'widgets/artwork.dart';

void openSavedEpisodes(BuildContext context) =>
    openOnce(Navigator.of(context), 'saved-episodes', (_) => const SavedEpisodesPage());

Widget _bookmark(BuildContext context, double size) {
  final scheme = Theme.of(context).colorScheme;
  // With a context of its own: it is also an item of a list.
  return Builder(
    builder: (context) => Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: coverCorners(context, size / 4)),
      child: Icon(Icons.bookmark_rounded, size: size / 2, color: scheme.onPrimaryContainer),
    ),
  );
}

/// The row that opens Your Episodes, like Liked Songs in the library.
class SavedEpisodesTile extends StatelessWidget {
  const SavedEpisodesTile({super.key, this.whenEmpty = true});

  /// Whether to show it before anything was saved.
  final bool whenEmpty;

  @override
  Widget build(BuildContext context) {
    if (!context.select<SettingsService, bool>((s) => s.podcasts)) return const SizedBox.shrink();
    final count = context.select<UserLibrary, int>((u) => u.yourEpisodes.length);
    if (count == 0 && !whenEmpty) return const SizedBox.shrink();
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: _bookmark(context, 48),
      title: Text(tr('Your Episodes'), style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(tr('Episodes: {0}', [count])),
      onTap: () => openSavedEpisodes(context),
    );
  }
}

/// The episodes you saved, newest first, with a switch to keep them on the
/// device, like Spotify's Your Episodes.
class SavedEpisodesPage extends StatelessWidget {
  const SavedEpisodesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final user = context.watch<UserLibrary>();
    final offline = context.select<SettingsService, bool>((s) => s.offlineMode);
    final list = user.savedEpisodes;
    final episodes = user.yourEpisodes;
    final on = user.isOffline(list);
    final (done, total) = user.offlineProgress(list, forDisplay: true);

    void play(int i) => context.read<PlayerService>().playQueue(episodes, start: i, shuffled: false, from: tr('Your Episodes'));

    return Scaffold(
      appBar: AppBar(),
      bottomNavigationBar: const MiniPlayer(),
      body: ListView.builder(
        padding: const EdgeInsets.only(bottom: 24),
        itemCount: episodes.length + 1,
        itemBuilder: (context, index) {
          if (index > 0) {
            final track = episodes[index - 1];
            return EpisodeTile.saved(
              key: ValueKey(track.id),
              track: track,
              onPlay: offline && user.playableFileForDisplay(track) == null ? null : () => play(index - 1),
            );
          }
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  _bookmark(context, 96),
                  const SizedBox(width: 20),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(tr('Your Episodes'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800)),
                        Text(tr('Episodes: {0}', [episodes.length])),
                      ],
                    ),
                  ),
                ]),
                const SizedBox(height: 12),
                if (episodes.isEmpty)
                  Text(
                    tr('Save episodes to listen to them later, also without internet.'),
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                  )
                else if (list.trackIds.isNotEmpty)
                  // For the saved ones; new episodes are downloaded anyway.
                  DownloadButton(on: on, done: done, total: total, onPressed: () => setPlaylistOffline(context, list, !on)),
              ],
            ),
          );
        },
      ),
    );
  }
}
