import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import '../services/desktop_window.dart';
import '../services/player.dart';
import 'widgets/artwork.dart';
import 'widgets/playback_position.dart';
import '../l10n/tr.dart';
import 'widgets/skip_icon.dart';

/// The small always-on-top player: cover, title, controls.
class MiniWindow extends StatelessWidget {
  const MiniWindow({super.key});

  static Widget _inset(Widget child) => Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: child);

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
        // The cover is a square as tall as the window, whatever height its
        // title bar leaves: never cut off.
        child: LayoutBuilder(builder: (context, box) => Row(children: [
          Artwork(
              track: t,
              bytes: t?.artBytes,
              url: t?.artUrl,
              size: math.min(box.maxHeight, box.maxWidth * 0.4),
              radius: 0,
              icon: (t?.isRadio ?? false) ? Icons.radio_rounded : Icons.music_note_rounded,
              name: (t?.isRadio ?? false) ? t!.title : null),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              // Title bars differ in height: under a tall one, all of it shrinks.
              child: LayoutBuilder(builder: (context, room) => FittedBox(fit: BoxFit.scaleDown, child: SizedBox(width: room.maxWidth, child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _inset(Text(t?.title ?? tr('Nothing playing'),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700))),
                _inset(Text(t == null ? '' : (t.isRadio ? (liveTitle ?? tr('Live')) : t.artist),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant))),
                const SizedBox(height: 4),
                Row(children: [
                  if (t?.isPodcast ?? false)
                    IconButton(visualDensity: VisualDensity.compact, tooltip: tr('Back 15 seconds'), onPressed: () => player.skipBy(-PlayerService.episodeSkip), icon: const SkipIcon(seconds: 15, forward: false))
                  else IconButton(visualDensity: VisualDensity.compact, onPressed: player.previous, icon: const Icon(Icons.skip_previous_rounded)),
                  IconButton.filled(
                    // Round at any density.
                    style: IconButton.styleFrom(fixedSize: const Size.square(36), minimumSize: const Size.square(36), padding: EdgeInsets.zero, visualDensity: VisualDensity.standard),
                    onPressed: t == null ? null : player.toggle,
                    icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                  ),
                  if (t?.isPodcast ?? false)
                    IconButton(visualDensity: VisualDensity.compact, tooltip: tr('Forward 15 seconds'), onPressed: () => player.skipBy(PlayerService.episodeSkip), icon: const SkipIcon(seconds: 15))
                  else IconButton(visualDensity: VisualDensity.compact, onPressed: player.next, icon: const Icon(Icons.skip_next_rounded)),
                  const Spacer(),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: DesktopWindow.exitMini,
                    icon: const Icon(Icons.open_in_full_rounded, size: 18),
                  ),
                ]),
                if (t != null && !t.isRadio && hasDuration) ...[
                  // Its own drag, so moving along the song doesn't move the window.
                  GestureDetector(
                    onPanStart: (_) {},
                    child: const SizedBox(height: 28, child: PlaybackSeekBar(compact: true, bottomBar: true, times: false)),
                  ),
                ],
              ])))),
            ),
          ),
        ])),
      ),
    );
  }
}
