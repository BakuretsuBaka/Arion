import 'dart:typed_data';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/remix.dart';
import '../../core/track.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import '../../services/waveform.dart';
import 'waveform_track.dart';

/// Projects the playhead onto the smallest value a visible UI needs.
class PlaybackPosition<T> extends StatefulWidget {
  const PlaybackPosition({
    super.key,
    required this.project,
    required this.builder,
  });

  final T Function(Duration) project;
  final Widget Function(BuildContext, T) builder;

  @override
  State<PlaybackPosition<T>> createState() => _PlaybackPositionState<T>();
}

class _PlaybackPositionState<T> extends State<PlaybackPosition<T>> {
  late final _position = context.read<PlayerService>().positionListenable;
  late T _value;
  bool _listening = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible != _listening) {
      _listening = visible;
      if (visible) {
        _position.addListener(_changed);
      } else {
        _position.removeListener(_changed);
      }
    }
    _value = widget.project(_position.value);
  }

  @override
  void didUpdateWidget(covariant PlaybackPosition<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    _value = widget.project(_position.value);
  }

  void _changed() {
    final value = widget.project(_position.value);
    if (value != _value) setState(() => _value = value);
  }

  @override
  void dispose() {
    if (_listening) _position.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RepaintBoundary(child: widget.builder(context, _value));
}

class PlaybackProgressBar extends StatelessWidget {
  const PlaybackProgressBar({
    super.key,
    required this.height,
    this.color,
    this.backgroundColor,
  });

  final double height;
  final Color? color;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    final duration = context.select<PlayerService, int>(
      (p) => p.duration.inMilliseconds,
    );
    return PlaybackPosition<double>(
      project: (position) =>
          duration == 0 ? 0 : (position.inMilliseconds / duration).clamp(0, 1),
      builder: (_, progress) => LinearProgressIndicator(
        value: progress,
        minHeight: height,
        color: color,
        backgroundColor: backgroundColor,
      ),
    );
  }
}

class PlaybackSeekBar extends StatefulWidget {
  const PlaybackSeekBar({super.key, this.compact = false, this.bottomBar = false, this.alwaysWaveform = false, this.times = true});

  /// Off, the compact bar stands alone, without the times beside it.
  final bool times;

  final bool compact;

  /// The one in the bar at the bottom, not the full player's.
  final bool bottomBar;

  /// Draws the waveform even with that setting off, as Audio Lab does.
  final bool alwaysWaveform;

  @override
  State<PlaybackSeekBar> createState() => _PlaybackSeekBarState();
}

class _PlaybackSeekBarState extends State<PlaybackSeekBar> {
  double? _drag;

  /// Where you let go, shown until the player gets there, so the playhead
  /// doesn't jump back to the old place for a moment.
  double? _sought;
  Timer? _soughtTimeout;

  /// The playing of a song it was asked in, and the seeks made before it.
  (String?, int, int)? _soughtFor;

  /// Another song, a restart or another seek ends the holding.
  void _dropStale(PlayerService player) {
    final then = _soughtFor;
    if (_sought == null || then == null) return;
    if (then.$1 != player.current?.id || then.$2 != player.turn || player.seekRevision > then.$3 + 1) _sought = null;
  }

  @override
  void dispose() {
    _soughtTimeout?.cancel();
    super.dispose();
  }

  void _seek(PlayerService player, double to) {
    _soughtFor = (player.current?.id, player.turn, player.seekRevision);
    player.seek(Duration(milliseconds: to.round()));
    _soughtTimeout?.cancel();
    _soughtTimeout = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _sought = null);
    });
    setState(() {
      _drag = null;
      _sought = to;
    });
  }

  /// The place to show while the player reports [at].
  double _shown(PlayerService player, double at) {
    if (_drag case final drag?) return drag;
    _dropStale(player);
    final sought = _sought;
    if (sought == null) return at;
    if ((at - sought).abs() > 1500) return sought;
    _sought = null;
    return at;
  }

  /// The bars to draw, when that is switched on and the song is a file here
  /// that has been read. Null shows the plain slider.
  List<int>? _levels(BuildContext context, PlayerService player, Duration duration) {
    final bottomBar = widget.bottomBar;
    final chosen = context.select((SettingsService? s) => s != null && s.waveformSeekBar && !(bottomBar && s.waveformPlayerOnly));
    final on = widget.alwaysWaveform || chosen;
    final track = context.select((PlayerService p) => p.current);
    final next = context.select((PlayerService p) => p.firstUpNext);
    if (!on || track == null || track.isRadio) return null;
    // A remix draws the part of its original that it plays.
    final remix = track.remix;
    final song = remix == null ? track : player.user.sourceOf(track);
    final length = remix == null ? duration : remix.source.duration ?? Duration.zero;
    var levels = context.select((WaveformService? w) => w?.of(song.id));
    if (levels == null) {
      final file = player.user.playableFile(song);
      if (file != null) context.read<WaveformService?>()?.request(song.id, file, length);
    } else if (remix != null) {
      levels = remixLevels(levels, remix.fx, length);
    }
    // The next song's too, so its bars are there when you skip to it.
    final nextFile = next == null || next.isRadio || next.remix != null ? null : player.user.playableFile(next);
    final nextLength = next?.duration;
    if (nextFile != null && nextLength != null) context.read<WaveformService?>()?.prepare(next!.id, nextFile, nextLength);
    return levels;
  }

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerService>();
    final duration = context.select<PlayerService, Duration>((p) => p.duration);
    final limit = duration.inMilliseconds.toDouble();
    final max = limit == 0 ? 1.0 : limit;
    final compact = widget.compact;
    final levels = _levels(context, player, duration);
    _dropStale(player);
    final style = TextStyle(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      fontSize: compact ? 11 : null,
      fontFeatures: compact ? const [FontFeature.tabularFigures()] : null,
    );
    return PlaybackPosition<double>(
      project: (value) => _shown(player, value.inMilliseconds.toDouble()),
      builder: (context, position) {
        final value = (_drag ?? _sought ?? position).clamp(0.0, max);
        final elapsed = formatDuration(Duration(milliseconds: value.round()));
        final total = formatDuration(duration);
        final theme = SliderTheme.of(context);
        // The slider only takes a new size when the room it's given changes: a
        // waveform that arrives late would be drawn tall and clicked thin.
        final barsHeight = levels == null ? null : (compact ? 28.0 : 48.0);
        final track = SliderTheme(
          data: theme.copyWith(
            trackHeight: barsHeight ?? (compact ? 4 : 6),
            trackShape: levels == null ? null : WaveformTrackShape(levels),
            activeTrackColor: levels == null ? null : Theme.of(context).colorScheme.onSurface,
            thumbShape: levels != null
                ? SliderComponentShape.noThumb
                : compact
                    ? const RoundSliderThumbShape(enabledThumbRadius: 6)
                    : theme.thumbShape,
            overlayShape: SliderComponentShape.noOverlay,
          ),
          child: Slider(
            value: value,
            max: max,
            onChanged: limit == 0 ? null : (v) => setState(() => _drag = v),
            onChangeEnd: (v) => _seek(player, v),
          ),
        );
        final slider = SizedBox(height: barsHeight, child: track);
        // "3:16:06" needs more room than "3:16", or it wraps onto two lines.
        final timeWidth = duration.inHours > 0 ? 56.0 : 40.0;
        // Beside a waveform the times sit on the line its bars stand on, not
        // level with the middle of the track.
        final drop = levels == null ? 0.0 : (WaveformTrackShape.line - 0.5) * 28;
        Widget time(String text, {TextAlign? align}) => SizedBox(
              width: timeWidth,
              child: Transform.translate(offset: Offset(0, drop), child: Text(text, style: style, textAlign: align)),
            );
        if (compact && !widget.times) return slider;
        return compact
            ? Row(
                children: [
                  time(elapsed, align: TextAlign.right),
                  Expanded(child: slider),
                  time(total),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  slider,
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(elapsed, style: style),
                      Text(total, style: style),
                    ],
                  ),
                ],
              );
      },
    );
  }
}

/// The bars between a remix's cuts.
Uint8List remixLevels(Uint8List levels, RemixFx fx, Duration length) {
  if (length <= Duration.zero) return levels;
  int bar(Duration at) => (levels.length * at.inMilliseconds / length.inMilliseconds).round().clamp(0, levels.length);
  final from = bar(fx.trimStart), to = bar(fx.trimEnd ?? length);
  return to > from ? levels.sublist(from, to) : levels;
}
