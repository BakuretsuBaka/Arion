import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import '../services/desktop_window.dart';
import '../services/player.dart';
import 'widgets/artwork.dart';
import 'widgets/playback_position.dart';
import '../l10n/tr.dart';

/// The small always-on-top player: cover, title, controls.
class MiniWindow extends StatelessWidget {
  const MiniWindow({super.key});

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerService>();
    final (_, playing, liveTitle, hasDuration) = context.select(
      (PlayerService p) => (identityHashCode(p.current), p.playing, p.liveTitle, p.duration > Duration.zero),
    );
    final t = player.current;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: DragToMoveArea(
        child: Row(children: [
          Artwork(
              track: t,
              bytes: t?.artBytes,
              url: t?.artUrl,
              size: 130,
              radius: 0,
              icon: (t?.isRadio ?? false) ? Icons.radio_rounded : Icons.music_note_rounded,
              name: (t?.isRadio ?? false) ? t!.title : null),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                Text(t?.title ?? tr('Nothing playing'),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(t == null ? '' : (t.isRadio ? (liveTitle ?? tr('Live')) : t.artist),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                const SizedBox(height: 6),
                Row(children: [
                  IconButton(visualDensity: VisualDensity.compact, onPressed: player.previous, icon: const Icon(Icons.skip_previous_rounded)),
                  IconButton.filled(
                    onPressed: t == null ? null : player.toggle,
                    icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                  ),
                  IconButton(visualDensity: VisualDensity.compact, onPressed: player.next, icon: const Icon(Icons.skip_next_rounded)),
                  const Spacer(),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: DesktopWindow.exitMini,
                    icon: const Icon(Icons.open_in_full_rounded, size: 18),
                  ),
                ]),
                if (t != null && !t.isRadio && hasDuration)
                  const PlaybackProgressBar(height: 3),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}
