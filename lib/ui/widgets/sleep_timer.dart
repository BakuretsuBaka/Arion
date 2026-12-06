import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/player.dart';
import '../../l10n/tr.dart';

/// "Stop playing after…" — a list of times, or the end of the current song.
Future<void> showSleepTimer(BuildContext context) {
  final player = context.read<PlayerService>();
  final radio = player.current?.isRadio ?? false;
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) {
      Widget option(String label, {Duration? after, bool endOfSong = false}) => ListTile(
            title: Text(tr(label)),
            onTap: () {
              player.setSleepTimer(after, endOfSong: endOfSong);
              Navigator.pop(ctx);
            },
          );
      return SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(tr('Sleep timer'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ),
          option('5 minutes', after: const Duration(minutes: 5)),
          option('15 minutes', after: const Duration(minutes: 15)),
          option('30 minutes', after: const Duration(minutes: 30)),
          option('45 minutes', after: const Duration(minutes: 45)),
          option('1 hour', after: const Duration(hours: 1)),
          if (!radio) option('End of this song', endOfSong: true),
          if (player.sleepActive) option('Turn off timer'),
        ]),
      );
    },
  );
}
