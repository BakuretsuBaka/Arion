import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/listening_history.dart';
import '../services/settings.dart';
import '../services/user_library.dart';
import 'collection_page.dart';
import 'widgets/artwork.dart';

class SmartPlaylist {
  const SmartPlaylist(this.key, this.name, this.tracks, this.art);

  /// Stays the same in every language; its download is stored under this.
  final String key;
  final String name;
  final List<Track> tracks;

  /// Its cover picture, without the title.
  final String art;
}

/// A smart list's cover: the picture, with the name written on it in the
/// app's language.
class SmartCover extends StatefulWidget {
  const SmartCover({super.key, required this.name, required this.art, required this.size, required this.radius});
  final String name;
  final String art;
  final double size;
  final double radius;

  @override
  State<SmartCover> createState() => _SmartCoverState();
}

class _SmartCoverState extends State<SmartCover> {
  /// Which try of loading the picture this is; a new one is a new image.
  int _attempt = 0;
  int _reported = -1;
  static const _tries = 4;

  /// The picture did not load (once seen to vanish until the app restarted):
  /// forget what the image cache holds for it and try again shortly.
  void _failed(Object error) {
    final attempt = _attempt;
    if (_reported == attempt) return;
    _reported = attempt;
    logError('Cover ${widget.art}', error);
    if (attempt >= _tries) return;
    Future<void>.delayed(Duration(seconds: 1 << attempt), () {
      if (!mounted || _attempt != attempt) return;
      PaintingBinding.instance.imageCache.clear();
      setState(() => _attempt++);
    });
  }

  @override
  Widget build(BuildContext context) {
    final (name, art, size, radius) = (widget.name, widget.art, widget.size, widget.radius);
    // In a list row the name takes more of the picture, to stay readable.
    final small = size < 100;
    return ClipRRect(
      borderRadius: coverCorners(context, radius),
      child: SizedBox.square(
        dimension: size,
        child: Stack(fit: StackFit.expand, children: [
          // Until (or unless) the picture is there, a gradient like it, so the cover is never blank.
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF0B6B4A), Color(0xFF0A1B4D)]),
            ),
          ),
          Image.asset(
            art,
            key: ValueKey(_attempt),
            fit: BoxFit.cover,
            cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).round(),
            errorBuilder: (context, error, stack) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _failed(error);
              });
              return const SizedBox.shrink();
            },
          ),
          Positioned(
            left: size * .075,
            right: size * .06,
            bottom: size * (small ? .05 : .11),
            height: size * (small ? .34 : .26),
            // A long word in another language gets smaller instead of cut.
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.bottomLeft,
              child: Text(
                name.replaceFirst(' ', '\n'),
                textScaler: TextScaler.noScaling,
                style: TextStyle(color: Colors.white, fontSize: size * (small ? .16 : .115), fontWeight: FontWeight.w800, height: 1.05),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// The lists Arion makes by itself; empty ones aren't shown.
List<SmartPlaylist> smartPlaylists(UserLibrary user, ListeningHistory history, SettingsService settings, [DateTime? now]) {
  if (!settings.smartPlaylists) return const [];
  final record = settings.recordHistory;
  // A downloaded list stays while it has nothing new to show (say, after the
  // history was cleared), so its download can still be switched off.
  List<Track> shown(String key, List<Track> made) {
    final mix = user.mix(key);
    if (made.isNotEmpty || mix == null || !user.isOffline(mix)) return made;
    return [for (final id in mix.trackIds) ?user.stored(id)];
  }

  return [
    for (final list in [
      SmartPlaylist('onRepeat', tr('On Repeat'), shown('onRepeat', record ? history.onRepeat(now) : const []), 'assets/on_repeat.jpg'),
      SmartPlaylist('repeatRewind', tr('Repeat Rewind'), shown('repeatRewind', record ? history.repeatRewind(now) : const []), 'assets/repeat_rewind.jpg'),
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
              leading: SmartCover(name: list.name, art: list.art, size: 48, radius: 6),
              title: Text(list.name, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(tr('Playlist • {0}', [songCountText(list.tracks.length)])),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => CollectionPage(
                    title: list.name,
                    subtitle: tr('Made by Arion'),
                    tracks: [for (final t in list.tracks) user.resolveForDisplay(t)],
                    cover: SmartCover(name: list.name, art: list.art, size: 180, radius: 8),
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
