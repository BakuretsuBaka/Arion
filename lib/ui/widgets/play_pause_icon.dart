import 'dart:async';

import 'package:flutter/material.dart';

/// Pause while playing, play while paused, and a circle when a song takes a
/// while to load. The next song is usually there at once, and a circle for a
/// moment looks like a flicker: until [patience] is over the icon stays.
class PlayPauseIcon extends StatefulWidget {
  const PlayPauseIcon({super.key, required this.playing, required this.loading, this.size = 30, this.circle, this.color, this.circleColor});
  final bool playing;

  /// Loading a song that isn't heard yet.
  final bool loading;
  final double size;

  /// How large the circle is, within [size].
  final double? circle;
  final Color? color, circleColor;

  static const patience = Duration(milliseconds: 400);

  @override
  State<PlayPauseIcon> createState() => _PlayPauseIconState();
}

class _PlayPauseIconState extends State<PlayPauseIcon> {
  late bool _pause = widget.playing;

  /// Already loading when first shown: no telling for how long.
  late bool _slow = widget.loading;
  Timer? _wait;

  @override
  void didUpdateWidget(PlayPauseIcon old) {
    super.didUpdateWidget(old);
    if (!widget.loading) {
      _wait?.cancel();
      _wait = null;
      _slow = false;
      _pause = widget.playing;
    } else if (!_slow) {
      _wait ??= Timer(PlayPauseIcon.patience, () => setState(() => _slow = true));
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  // Of one size, so nothing around it moves.
  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: widget.size,
        child: _slow
            ? Center(
                child: SizedBox.square(
                  dimension: widget.circle ?? widget.size * 0.8,
                  child: CircularProgressIndicator(strokeWidth: 2.5, color: widget.circleColor ?? widget.color),
                ),
              )
            : Icon(_pause ? Icons.pause_rounded : Icons.play_arrow_rounded, size: widget.size, color: widget.color),
      );
}
