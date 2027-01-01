import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/tr.dart';
import '../services/player.dart';
import '../services/user_library.dart';
import 'widgets/artwork.dart';
import 'widgets/mini_player.dart';
import 'widgets/track_actions.dart';

/// The artists you chose not to hear, to allow them again.
class BlockedArtistsPage extends StatelessWidget {
  const BlockedArtistsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final names = context.select((UserLibrary u) => u.blockedArtists.join('\n'));
    final artists = names.isEmpty ? const <String>[] : names.split('\n');
    return Scaffold(
      appBar: AppBar(title: Text(tr('Blocked artists'))),
      bottomNavigationBar: const MiniPlayer(),
      body: artists.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  tr('No artist is blocked. “Don’t play this artist” is in the ⋯ menu of an artist’s page.'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ),
            )
          : ListView(children: [
              for (final name in artists)
                ListTile(
                  key: ValueKey(name),
                  leading: ArtistArtwork(name: name, size: 44),
                  title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: TextButton(
                    onPressed: () {
                      context.read<UserLibrary>().setBlocked(name, false);
                      context.read<PlayerService>().blocksChanged();
                      toast(context, tr('{0} can be played again', [name]));
                    },
                    child: Text(tr('Allow')),
                  ),
                  onTap: () => openArtistNamed(context, name),
                ),
            ]),
    );
  }
}
