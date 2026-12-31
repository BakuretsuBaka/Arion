import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/player.dart';
import '../../l10n/tr.dart';
import 'pointer_popup.dart';
import 'track_actions.dart' show showPointerMenu;

/// "Stop playing after…" — a list of times, or the end of the current song.
Future<void> showSleepTimer(BuildContext context) {
  final player = context.read<PlayerService>();
  final radio = player.current?.isRadio ?? false;
  final times = <(String, Duration?, bool)>[
    ('5 minutes', const Duration(minutes: 5), false),
    ('15 minutes', const Duration(minutes: 15), false),
    ('30 minutes', const Duration(minutes: 30), false),
    ('45 minutes', const Duration(minutes: 45), false),
    ('1 hour', const Duration(hours: 1), false),
    if (!radio) ('End of this song', null, true),
    if (player.sleepActive) ('Turn off timer', null, false),
  ];
  if (desktopMenus) {
    return showPointerMenu(context, pointerSpot(context), [
      for (final (label, after, endOfSong) in times)
        (
          label == 'Turn off timer' ? Icons.timer_off_outlined : Icons.bedtime_outlined,
          tr(label),
          () => player.setSleepTimer(after, endOfSong: endOfSong),
        ),
    ]);
  }
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    // With "Turn off timer" the list is taller than a sheet is by default.
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) {
      Widget option(String label, {Duration? after, bool endOfSong = false}) => ListTile(
            title: Text(tr(label)),
            onTap: () {
              player.setSleepTimer(after, endOfSong: endOfSong);
              Navigator.pop(ctx);
            },
          );
      return SafeArea(
        child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(tr('Sleep timer'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ),
          for (final (label, after, endOfSong) in times) option(label, after: after, endOfSong: endOfSong),
        ])),
      );
    },
  );
}
