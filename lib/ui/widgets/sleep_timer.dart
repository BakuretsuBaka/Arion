import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  void custom() => unawaited(_customSleepTimer(context, player));
  if (desktopMenus) {
    return showPointerMenu(context, pointerSpot(context), [
      for (final (label, after, endOfSong) in times)
        (
          label == 'Turn off timer' ? Icons.timer_off_outlined : Icons.bedtime_outlined,
          tr(label),
          () => player.setSleepTimer(after, endOfSong: endOfSong),
        ),
      (Icons.more_time_rounded, tr('Other time…'), custom),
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
          const SleepTimeLeft(),
          for (final (label, after, endOfSong) in times) option(label, after: after, endOfSong: endOfSong),
          ListTile(
            title: Text(tr('Other time…')),
            onTap: () {
              Navigator.pop(ctx);
              custom();
            },
          ),
        ])),
      );
    },
  );
}

Future<void> _customSleepTimer(BuildContext context, PlayerService player) async {
  final typed = TextEditingController();
  final minutes = await showDialog<int>(
    context: context,
    builder: (ctx) {
      void done() {
        final n = int.tryParse(typed.text);
        if (n != null && n > 0) Navigator.pop(ctx, n);
      }

      return AlertDialog(
        title: Text(tr('Sleep timer')),
        content: TextField(
          controller: typed,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
          decoration: InputDecoration(labelText: tr('Minutes')),
          onSubmitted: (_) => done(),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))),
          FilledButton(onPressed: done, child: Text(tr('Start'))),
        ],
      );
    },
  );
  if (minutes != null) player.setSleepTimer(Duration(minutes: minutes));
}

/// "12:34 left" while a sleep timer runs.
String? sleepTimeLeft(PlayerService player, [DateTime? now]) {
  if (player.sleepAfterSong) return tr('Stops after this song');
  final at = player.sleepAt;
  if (at == null) return null;
  final left = at.difference(now ?? DateTime.now());
  final s = left.isNegative ? 0 : left.inSeconds;
  String two(int n) => n.toString().padLeft(2, '0');
  final h = s ~/ 3600, m = s ~/ 60 % 60;
  return tr('{0} left', [h > 0 ? '$h:${two(m)}:${two(s % 60)}' : '$m:${two(s % 60)}']);
}

class SleepTimeLeft extends StatefulWidget {
  const SleepTimeLeft({super.key});

  @override
  State<SleepTimeLeft> createState() => _SleepTimeLeftState();
}

class _SleepTimeLeftState extends State<SleepTimeLeft> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    if (context.read<PlayerService>().sleepAt != null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => switch (sleepTimeLeft(context.read<PlayerService>())) {
        final text? => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(text, style: TextStyle(color: Theme.of(context).colorScheme.primary, fontFeatures: const [FontFeature.tabularFigures()])),
          ),
        null => const SizedBox.shrink(),
      };
}
