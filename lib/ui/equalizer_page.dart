import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../core/eq_headroom.dart';
import 'package:provider/provider.dart';

import '../services/settings.dart';
import '../services/player.dart';
import '../l10n/tr.dart';
import 'widgets/mini_player.dart';

const _bands = ['60 Hz', '230 Hz', '910 Hz', '3.6 kHz', '14 kHz'];

const _presets = <String, List<int>>{
  'Flat': [0, 0, 0, 0, 0],
  'Bass boost': [6, 4, 0, 0, 0],
  'Treble boost': [0, 0, 0, 3, 6],
  'Vocal': [-2, 0, 4, 3, 0],
  'Rock': [4, 2, -2, 2, 4],
  'Electronic': [5, 2, 0, 2, 5],
  'Speech clarity': [-6, -3, -1, 0, -3],
  'Soft treble': [0, 0, -1, -3, -5],
  'Acoustic': [3, 1, 1, 2, 2],
};

class EqualizerPage extends StatelessWidget {
  const EqualizerPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<SettingsService>();
    final gains = s.eqGains;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      bottomNavigationBar: const MiniPlayer(),
      appBar: AppBar(title: Text(tr('Equalizer'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SwitchListTile(title: Text(tr('Equalizer')), value: s.eqOn, onChanged: (v) => s.eqOn = v),
        if (context.select<PlayerService?, bool>((p) => p?.audioEffectsBypassed ?? false))
          ListTile(title: Text(tr('Audio effects couldn’t start. Playback continued without them.'))),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final e in _presets.entries)
            ChoiceChip(
              label: Text(tr(e.key)),
              selected: listEquals(gains, e.value),
              onSelected: (_) {
                s.eqGains = e.value;
                s.eqOn = e.key != 'Flat';
              },
            ),
        ]),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          icon: const Icon(Icons.volume_down_rounded),
          label: Text(tr('Remove EQ boosts')),
          onPressed: gains.any((gain) => gain > 0)
              ? () {
                  final before = gains;
                  s.eqGains = removeEqBoosts(gains);
                  ScaffoldMessenger.of(context)
                    ..hideCurrentSnackBar()
                    ..showSnackBar(SnackBar(
                      content: Text(tr('EQ boosts removed')),
                      behavior: SnackBarBehavior.floating,
                      // With a button it would otherwise stay until pressed.
                      persist: false,
                      action: SnackBarAction(label: tr('Undo'), onPressed: () => s.eqGains = before),
                    ));
                }
              : null,
        ),
        const SizedBox(height: 12),
        Opacity(
          opacity: s.eqOn ? 1 : 0.5,
          child: SizedBox(
            height: 260,
            child: Row(children: [
              for (var i = 0; i < 5; i++)
                Expanded(
                  child: Column(children: [
                    Text('${gains[i] > 0 ? '+' : ''}${gains[i]} dB', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                    Expanded(
                      child: RotatedBox(
                        quarterTurns: 3,
                        child: Slider(
                          min: -12,
                          max: 12,
                          divisions: 24,
                          value: gains[i].toDouble(),
                          onChanged: (v) {
                            final g = [...gains]..[i] = v.round();
                            s.eqGains = g;
                            s.eqOn = true;
                          },
                        ),
                      ),
                    ),
                    Text(_bands[i], style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                  ]),
                ),
            ]),
          ),
        ),
      ]),
    );
  }
}
