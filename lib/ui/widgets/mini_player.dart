import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/player.dart';
import '../now_playing.dart';
import 'artwork.dart';

class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final t = player.current;
    if (t == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final total = player.duration.inMilliseconds;
    final progress = total == 0 ? 0.0 : (player.position.inMilliseconds / total).clamp(0.0, 1.0);
    return Material(
      color: scheme.surfaceContainer,
      child: InkWell(
        onTap: () => Navigator.of(context).push(NowPlayingPage.route()),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LinearProgressIndicator(value: progress, minHeight: 2, backgroundColor: Colors.transparent),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              child: Row(
                children: [
                  Hero(tag: 'artwork', child: Artwork(bytes: t.artBytes, url: t.artUrl, size: 44, radius: 10)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                        Text(t.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
                      ],
                    ),
                  ),
                  IconButton(onPressed: player.previous, icon: const Icon(Icons.skip_previous_rounded)),
                  player.buffering && !player.playing
                      ? const Padding(
                          padding: EdgeInsets.all(12),
                          child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
                        )
                      : IconButton(
                          onPressed: player.toggle,
                          icon: Icon(player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 30),
                        ),
                  IconButton(onPressed: player.next, icon: const Icon(Icons.skip_next_rounded)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
