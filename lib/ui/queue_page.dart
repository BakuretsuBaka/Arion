import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/player.dart';
import 'widgets/track_tile.dart';

class QueuePage extends StatelessWidget {
  const QueuePage({super.key});

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final q = player.queue;
    return Scaffold(
      appBar: AppBar(title: Text('Queue • ${q.length} songs'), centerTitle: true),
      body: ListView.builder(
        itemCount: q.length,
        itemBuilder: (context, i) => TrackTile(
          track: q[i],
          onTap: () => player.jumpTo(i),
          trailing: i == player.index
              ? const Padding(padding: EdgeInsets.all(12), child: Icon(Icons.graphic_eq_rounded))
              : IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => player.removeAt(i)),
        ),
      ),
    );
  }
}
