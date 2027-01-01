import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/track.dart' show formatDuration;
import '../l10n/tr.dart';
import '../services/audio_output.dart';
import '../services/device_sync.dart';
import '../services/player.dart';
import 'widgets/shuffle_icon.dart';
import 'widgets/track_actions.dart' show askUnlike, toastAnywhere;
import 'widgets/pointer_popup.dart';

/// Your paired devices, like Spotify's device list: what each is playing,
/// buttons to control it, and moving playback from one to another.
Future<void> showDevices(BuildContext context) => desktopMenus
    ? showAtPointer(context, width: 360, builder: (_) => const _DevicesSheet())
    : showModalBottomSheet(
        context: context,
        useRootNavigator: true,
        isScrollControlled: true,
        showDragHandle: true,
        useSafeArea: true,
        builder: (_) => const _DevicesSheet(),
      );

/// Opens [showDevices]; not there until a device is paired.
class DevicesButton extends StatelessWidget {
  const DevicesButton({super.key, this.iconSize});

  final double? iconSize;

  @override
  Widget build(BuildContext context) {
    if (!context.select((DeviceSyncService? s) => s?.devices.isNotEmpty ?? false)) return const SizedBox.shrink();
    final elsewhere = _playingElsewhere(context);
    return IconButton(
      tooltip: elsewhere == null ? tr('Devices') : '${tr('Devices')} · ${tr('Playing on {0}', [elsewhere])}',
      iconSize: iconSize,
      color: elsewhere == null ? null : Theme.of(context).colorScheme.primary,
      icon: const Icon(Icons.devices_rounded),
      onPressed: () => showDevices(context),
    );
  }
}

/// The name of a paired device with music on, while there is none on here.
String? _playingElsewhere(BuildContext context) {
  final name = context.select((DeviceSyncService? s) => s?.playingElsewhere?.name);
  return context.select((PlayerService? p) => p?.playing ?? false) ? null : name;
}

/// Where the sound comes out, on a phone: the system's list, or with a paired
/// device one that holds both, like Spotify's. Headphones and the like show as
/// what they are, with their name when [named]; so does a paired device that
/// plays while this one doesn't.
class OutputButton extends StatelessWidget {
  const OutputButton({super.key, this.iconSize, this.named = false});

  static bool get available => defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS;

  final double? iconSize;
  final bool named;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: AudioOutput.instance,
        builder: (context, output, _) {
          Future<void> open() async {
            if (context.read<DeviceSyncService?>()?.devices.isNotEmpty ?? false) return showDevices(context);
            if (!await showAudioOutputs()) toastAnywhere(tr('Couldn’t open the device list'));
          }

          final elsewhere = _playingElsewhere(context);
          final color = output == null && elsewhere == null ? null : Theme.of(context).colorScheme.primary;
          final name = elsewhere ?? _outputName(output);
          final icon = elsewhere == null ? _outputIcon(output) : Icons.devices_rounded;
          if (named && name != null) {
            return Tooltip(
              message: tr('Devices'),
              child: TextButton.icon(
                // The icon stays where it is without a name.
                style: TextButton.styleFrom(foregroundColor: color, padding: const EdgeInsets.symmetric(horizontal: 12), minimumSize: const Size(48, 48)),
                icon: Icon(icon, size: iconSize ?? 24),
                label: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                onPressed: open,
              ),
            );
          }
          return IconButton(
            tooltip: name == null ? tr('Devices') : '${tr('Devices')} · $name',
            iconSize: iconSize,
            color: color,
            icon: Icon(icon),
            onPressed: open,
          );
        },
      );
}

IconData _outputIcon(({OutputKind kind, String name})? output) => switch (output?.kind) {
      OutputKind.bluetooth => Icons.bluetooth_audio_rounded,
      OutputKind.wired => Icons.headphones_rounded,
      OutputKind.airplay => Icons.airplay_rounded,
      OutputKind.car => Icons.directions_car_rounded,
      OutputKind.other || null => Icons.speaker_group_outlined,
    };

String? _outputName(({OutputKind kind, String name})? output) => switch (output) {
      null => null,
      (kind: _, name: final name) when name.isNotEmpty => name,
      (kind: OutputKind.bluetooth, name: _) => 'Bluetooth',
      (kind: OutputKind.wired, name: _) => tr('Headphones'),
      _ => null,
    };

class _DevicesSheet extends StatefulWidget {
  const _DevicesSheet();

  @override
  State<_DevicesSheet> createState() => _DevicesSheetState();
}

class _DevicesSheetState extends State<_DevicesSheet> {
  /// By device; present once it was asked, null when it didn't answer.
  final _states = <String, RemoteState?>{};
  final _asking = <String>{};
  Timer? _timer;

  /// The device music is being moved to or from.
  String? _moving;

  /// What went wrong, by device ('' for the sound outputs). Said in here: a
  /// message at the bottom of the page would be behind this sheet.
  (String, String)? _problem;

  /// How often a button of each device was pressed.
  final _presses = <String, int>{};

  /// The device whose slider is held, and where.
  (String, double, String)? _seek;
  (String, double)? _volume;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _askAll());
    _askAll();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _askAll() {
    for (final device in context.read<DeviceSyncService>().devices) {
      unawaited(_ask(device));
    }
  }

  Future<void> _ask(PairedDevice device, {bool pressed = false}) async {
    if (!_asking.add(device.id) && !pressed) return;
    final presses = _presses[device.id];
    try {
      final state = await context.read<DeviceSyncService>().remoteState(device);
      // Asked before a button was pressed: how it was then is old news.
      if (mounted && presses == _presses[device.id]) setState(() => _states[device.id] = state);
    } finally {
      _asking.remove(device.id);
    }
  }

  Future<void> _press(PairedDevice device, String action, [num? value, String? only]) async {
    void count() => _presses[device.id] = (_presses[device.id] ?? 0) + 1;
    count();
    await context.read<DeviceSyncService>().control(device, action, value, only);
    count();
    if (mounted) await _ask(device, pressed: true);
  }

  /// The heart of the song that plays there. Taking it away asks, as here.
  Future<void> _like(PairedDevice device, RemoteState state) async {
    final liked = state.liked ?? false;
    if (liked && !await askUnlike(context, '“${state.title}”')) return;
    if (mounted) await _press(device, 'like', liked ? 0 : 1, state.song);
  }

  Future<void> _move(PairedDevice device, Future<String?> Function() move) async {
    setState(() {
      _moving = device.id;
      _problem = null;
    });
    final error = await move();
    if (!mounted) {
      if (error != null) toastAnywhere(error);
      return;
    }
    setState(() {
      _moving = null;
      _problem = error == null ? null : (device.id, error);
    });
    _askAll();
  }

  Widget _problemText() => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(_problem!.$2, textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.error)),
      );

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<DeviceSyncService>();
    final playingHere = context.select((PlayerService p) => p.current != null);
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(16, desktopMenus ? 12 : 0, 16, 16),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(tr('Devices'), style: Theme.of(context).textTheme.titleLarge),
        for (final device in sync.devices) _device(context, sync, device, playingHere),
        if (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS) ...[
          ValueListenableBuilder(
            valueListenable: AudioOutput.instance,
            builder: (context, output, _) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(_outputIcon(output)),
              title: Text(tr('Speakers and headphones')),
              subtitle: switch (_outputName(output)) { null => null, final name => Text(name, maxLines: 1, overflow: TextOverflow.ellipsis) },
              onTap: () async {
                final shown = await showAudioOutputs();
                if (mounted) setState(() => _problem = shown ? null : ('', tr('Couldn’t open the device list')));
              },
            ),
          ),
          if (_problem?.$1 == '') _problemText(),
        ],
      ]),
    );
  }

  Widget _device(BuildContext context, DeviceSyncService sync, PairedDevice device, bool playingHere) {
    final state = _states[device.id];
    final on = Theme.of(context).colorScheme.primary;
    final title = state?.title;
    final length = state?.duration.inMilliseconds.toDouble() ?? 0;
    // A hold is for the song it began on.
    final song = state?.song ?? '$title|${state?.artist}|$length';
    final held = _seek?.$1 == device.id && _seek!.$3 == song ? _seek!.$2 : null;
    final at = (held ?? state?.position.inMilliseconds.toDouble() ?? 0).clamp(0.0, length);
    final status = device.outdated
        ? tr('Update Arion on that device to connect.')
        : state == null
        ? (_states.containsKey(device.id) ? tr('Couldn’t reach that device. Arion has to be open on it.') : tr('Looking…'))
        : title == null
        ? tr('Nothing is playing there.')
        : [title, if (state.onAir ?? state.artist case final about when about.isNotEmpty) about].join(' · ');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.devices_rounded),
        title: Text(device.name),
        subtitle: Text(status, maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: _moving == device.id ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)) : null,
      ),
      if (title != null) ...[
        if (length > 0)
          Row(children: [
            Text(formatDuration(Duration(milliseconds: at.round()))),
            Expanded(
              child: Slider(
                value: at,
                max: length,
                onChangeStart: (v) => setState(() => _seek = (device.id, v, song)),
                onChanged: (v) => setState(() => _seek = (device.id, v, _seek?.$3 ?? song)),
                onChangeEnd: (v) async {
                  if (_seek?.$3 == song) await _press(device, 'seek', v.round(), state?.song);
                  if (mounted) setState(() => _seek = null);
                },
              ),
            ),
            Text(formatDuration(state!.duration)),
          ]),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          if (state!.liked case final liked?)
            IconButton(
              tooltip: liked ? tr('Remove from Liked Songs') : tr('Add to Liked Songs'),
              icon: Icon(liked ? Icons.favorite_rounded : Icons.favorite_border_rounded, size: 22, color: liked ? on : null),
              onPressed: () => _like(device, state),
            ),
          if (state.shuffle case final shuffle?)
            IconButton(
              tooltip: tr('Shuffle'),
              icon: ShuffleIcon(smart: shuffle == 2, color: shuffle > 0 ? on : null),
              onPressed: () => _press(device, 'shuffle', shuffle),
            ),
          IconButton(tooltip: tr('Previous'), icon: const Icon(Icons.skip_previous_rounded), onPressed: () => _press(device, 'previous')),
          IconButton.filled(
            tooltip: state.playing ? tr('Pause') : tr('Play'),
            icon: Icon(state.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
            onPressed: () => _press(device, state.playing ? 'pause' : 'play'),
          ),
          IconButton(tooltip: tr('Next'), icon: const Icon(Icons.skip_next_rounded), onPressed: () => _press(device, 'next')),
          if (state.repeat case final repeat?)
            IconButton(
              tooltip: tr('Repeat'),
              icon: Icon(repeat == LoopMode.one.index ? Icons.repeat_one_rounded : Icons.repeat_rounded, size: 22, color: repeat > 0 ? on : null),
              onPressed: () => _press(device, 'repeat', repeat),
            ),
        ]),
        if (state.volume != null)
          Row(children: [
            const Icon(Icons.volume_up_rounded, size: 20),
            Expanded(
              child: Slider(
                value: (_volume?.$1 == device.id ? _volume!.$2 : state.volume!).clamp(0.0, 100.0),
                max: 100,
                onChanged: (v) => setState(() => _volume = (device.id, v)),
                onChangeEnd: (v) async {
                  await _press(device, 'volume', v);
                  if (mounted) setState(() => _volume = null);
                },
              ),
            ),
          ]),
      ],
      if (state != null && (title != null || playingHere))
        Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
          if (title != null)
            OutlinedButton(onPressed: _moving != null ? null : () => _move(device, () => sync.playHere(device)), child: Text(tr('Play here'))),
          if (playingHere)
            OutlinedButton(onPressed: _moving != null ? null : () => _move(device, () => sync.playThere(device)), child: Text(tr('Play there'))),
        ]),
      if (_problem?.$1 == device.id) _problemText(),
      const Divider(height: 24),
    ]);
  }
}
