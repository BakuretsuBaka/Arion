import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/listening_history.dart';
import '../services/settings.dart';
import '../services/user_library.dart';
import 'collection_page.dart';

class SmartPlaylist {
  const SmartPlaylist(this.key, this.name, this.tracks, this.icon, this.colors);

  /// Stays the same in every language; its download is stored under this.
  final String key;
  final String name;
  final List<Track> tracks;
  final IconData icon;
  final List<Color> colors;

  LinearGradient get gradient => LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: colors);
}

/// The lists Arion makes by itself; empty ones aren't shown.
List<SmartPlaylist> smartPlaylists(UserLibrary user, ListeningHistory history, SettingsService settings, [DateTime? now]) {
  if (!settings.smartPlaylists) return const [];
  return [
    for (final list in [
      if (settings.recordHistory) ...[
        SmartPlaylist('onRepeat', tr('On Repeat'), history.onRepeat(now), Icons.repeat_rounded, const [Color(0xFFD9473F), Color(0xFFF59E6B)]),
        SmartPlaylist('repeatRewind', tr('Repeat Rewind'), history.repeatRewind(now), Icons.fast_rewind_rounded, const [Color(0xFF1F6F78), Color(0xFF6BCBB8)]),
      ],
    ])
      if (list.tracks.isNotEmpty) list,
  ];
}

class SmartPlaylistTiles extends StatelessWidget {
  const SmartPlaylistTiles({super.key, this.query = ''});
  final String query;

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsService>();
    if (!settings.smartPlaylists) return const SizedBox.shrink();
    final user = context.watch<UserLibrary>();
    final lists = smartPlaylists(user, context.watch<ListeningHistory>(), settings);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final list in lists)
          if (query.isEmpty || list.name.toLowerCase().contains(query))
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              leading: Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(gradient: list.gradient, borderRadius: BorderRadius.circular(12)),
                child: Icon(list.icon, color: Colors.white),
              ),
              title: Text(list.name, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(tr('Playlist • {0}', [songCountText(list.tracks.length)])),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => CollectionPage(
                    title: list.name,
                    subtitle: tr('Made by Arion'),
                    tracks: [for (final t in list.tracks) user.resolveForDisplay(t)],
                    icon: list.icon,
                    gradient: list.gradient,
                    mixKey: list.key,
                    generated: true,
                  ),
                ),
              ),
            ),
      ],
    );
  }
}
