import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/player.dart';
import 'widgets/track_tile.dart';

/// Now playing + up next, with drag to reorder and remove.
class QueuePage extends StatelessWidget {
  const QueuePage({super.key});

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final current = player.current;
    final upNext = player.upNext;
    final start = player.index + 1;
    final text = Theme.of(context).textTheme;
    Widget heading(String s, {Widget? trailing}) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
          child: Row(children: [
            Text(s, style: text.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
            const Spacer(),
            ?trailing,
          ]),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('Queue'), centerTitle: true),
      body: CustomScrollView(slivers: [
        if (current != null) ...[
          SliverToBoxAdapter(child: heading('Now playing')),
          SliverToBoxAdapter(child: TrackTile(track: current, onTap: player.toggle, swipeToQueue: false)),
        ],
        SliverToBoxAdapter(
          child: heading(
            upNext.isEmpty ? 'Nothing up next' : 'Next up',
            trailing: upNext.isEmpty ? null : TextButton(onPressed: player.clearUpNext, child: const Text('Clear')),
          ),
        ),
        SliverReorderableList(
          itemCount: upNext.length,
          onReorder: (from, to) {
            if (to > from) to--;
            player.move(start + from, start + to);
          },
          itemBuilder: (context, i) => ReorderableDelayedDragStartListener(
            key: ValueKey('${upNext[i].id}#$i'),
            index: i,
            child: Material(
              type: MaterialType.transparency,
              child: TrackTile(
                track: upNext[i],
                swipeToQueue: false,
                onTap: () => player.jumpTo(start + i),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                    tooltip: 'Remove from queue',
                    icon: const Icon(Icons.remove_circle_outline_rounded),
                    onPressed: () => player.removeAt(start + i),
                  ),
                  ReorderableDragStartListener(
                    index: i,
                    child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle_rounded)),
                  ),
                ]),
              ),
            ),
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ]),
    );
  }
}
