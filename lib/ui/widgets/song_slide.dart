import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/track.dart';

/// The song playing with the ones before and after it beside it, out of view,
/// like Spotify: the next song slides in as this one slides out, whether it
/// was swiped, skipped with a button or came to its end. Those beside it are
/// built already, so their covers are there when they come in.
class SongSlide extends StatefulWidget {
  const SongSlide({
    super.key,
    required this.song,
    required this.index,
    required this.queue,
    this.previous,
    this.next,
    required this.onNext,
    required this.onPrevious,
    required this.builder,
    this.gap = 16,
    this.bleed,
    this.softEdge,
  });

  final Track song;

  /// The place of [song] in the queue.
  final int index;

  /// Which queue that is: a song picked from a list brings another, and is no
  /// skip to slide to.
  final int queue;

  /// Where a skip goes, if anywhere.
  final Track? previous, next;
  final Future<void> Function() onNext, onPrevious;
  final Widget Function(BuildContext context, Track song) builder;

  /// Between two songs.
  final double gap;

  /// When set, the slide shows only this far outside its own box.
  final double? bleed;

  /// When set, songs come in fully visible and vanish softly over this width
  /// at both sides, instead of fading as a whole.
  final double? softEdge;

  @override
  State<SongSlide> createState() => _SongSlideState();
}

class _SongSlideState extends State<SongSlide> with SingleTickerProviderStateMixin {
  /// Where the song playing is, in steps from its place: below 0 is left.
  late final _at = AnimationController.unbounded(vsync: this)..addStatusListener(_rested);

  /// Songs just left, still sliding out, and their steps from the one playing.
  var _left = <(Track, int)>[];

  /// The song that was last at rest here. It leaves as it is; the others fade in.
  late String _solid = widget.song.id;

  /// The way of a swipe whose song is about to come: 1 for the next.
  int? _swiped;

  @override
  void dispose() {
    _at.dispose();
    super.dispose();
  }

  void _rested(AnimationStatus status) {
    if (status != AnimationStatus.completed || _at.value != 0 || !mounted) return;
    if (_left.isEmpty && _solid == widget.song.id) return;
    setState(_rest);
  }

  void _rest() {
    _left = [];
    _solid = widget.song.id;
  }

  @override
  void didUpdateWidget(SongSlide old) {
    super.didUpdateWidget(old);
    final swiped = _swiped;
    _swiped = null;
    if (widget.song.id == old.song.id) {
      // The same song twice in a row: the second one is in place at once.
      if (swiped != null && widget.index != old.index) {
        _at.value = 0;
        _rest();
      }
      return;
    }
    final way = swiped ?? _way(old);
    final picked = swiped == null && widget.queue != old.queue;
    if (way == null || picked || !TickerMode.valuesOf(context).enabled || MediaQuery.disableAnimationsOf(context)) {
      _at.value = 0;
      _rest();
      return;
    }
    final moving = _at.value != 0;
    _left = [
      for (final (song, step) in _left)
        if (step != way) (song, step - way),
      (old.song, -way),
    ];
    _at.value += way;
    unawaited(_at.animateTo(0, duration: const Duration(milliseconds: 320), curve: moving ? Curves.easeOutCubic : Curves.easeInOutCubic));
  }

  /// 1 when the queue went on, -1 when it went back; null when the song was
  /// swapped for another copy of it where it stood.
  int? _way(SongSlide old) {
    final on = widget.song.id == old.next?.id, back = widget.song.id == old.previous?.id;
    if (on != back) return on ? 1 : -1;
    if (!on && widget.index == old.index && widget.next?.id == old.next?.id && widget.previous?.id == old.previous?.id) return null;
    return widget.index < old.index ? -1 : 1;
  }

  void _settle() => unawaited(_at.animateTo(0, duration: const Duration(milliseconds: 220), curve: Curves.easeOut));

  void _dragged(double steps) {
    // Nothing there to come in: it gives way only a little.
    final towards = _at.value + steps < 0 ? widget.next : widget.previous;
    _at.value = (_at.value + (towards == null && _left.isEmpty ? steps * 0.3 : steps)).clamp(-1.0, 1.0);
  }

  void _released(double speed) {
    final way = speed < -300 || (speed <= 0 && _at.value < -0.25)
        ? 1
        : speed > 300 || (speed >= 0 && _at.value > 0.25)
        ? -1
        : null;
    if (way == null) return _settle();
    _swiped = way;
    unawaited(way == 1 ? widget.onNext() : widget.onPrevious());
    // The song changes with the next frame, if there is one to go to.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _swiped == null) return;
      _swiped = null;
      _settle();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    final taken = {0, for (final (_, step) in _left) step};
    final songs = [
      (widget.song, 0),
      ..._left,
      if (widget.next case final next? when !taken.contains(1)) (next, 1),
      if (widget.previous case final previous? when !taken.contains(-1)) (previous, -1),
    ];
    // A song keeps its key as it moves from one place to another, and with it
    // the cover it has loaded.
    final times = <String, int>{};
    final keys = [for (final (song, _) in songs) ValueKey((song.id, times[song.id] = (times[song.id] ?? 0) + 1))];
    final sliding = LayoutBuilder(builder: (context, box) {
      final width = box.maxWidth + widget.gap;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (_) => _at.stop(),
        onHorizontalDragUpdate: (d) => _dragged(d.delta.dx / width),
        onHorizontalDragEnd: (d) => _released(d.primaryVelocity ?? 0),
        onHorizontalDragCancel: () {
          if (!_at.isAnimating && _at.value != 0) _settle();
        },
        child: Stack(
          alignment: Alignment.center,
          clipBehavior: Clip.none,
          children: [
            // The one playing last, so it is on top.
            for (var i = songs.length - 1; i >= 0; i--)
              _placed(songs[i].$1, songs[i].$2, width, key: keys[i]),
          ],
        ),
      );
    });
    final bleed = widget.bleed;
    final edged = widget.softEdge == null ? sliding : _softened(sliding, widget.softEdge!);
    return bleed == null ? edged : ClipRect(clipper: _Bleed(bleed), child: edged);
  }

  /// The edges are only soft on the way: at rest the song reaches them.
  Widget _softened(Widget child, double edge) => AnimatedBuilder(
    animation: _at,
    child: child,
    builder: (context, child) {
      final hidden = Colors.black.withValues(alpha: 1 - (_at.value.abs() * 10).clamp(0.0, 1.0));
      return ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (box) {
          final part = (edge / box.width).clamp(0.0, 0.5);
          return LinearGradient(
            colors: [hidden, Colors.black, Colors.black, hidden],
            stops: [0, part, 1 - part, 1],
          ).createShader(box);
        },
        child: child,
      );
    },
  );

  Widget _placed(Track song, int step, double width, {required Key key}) => AnimatedBuilder(
    key: key,
    animation: _at,
    builder: (context, child) {
      final at = _at.value + step, away = at.abs();
      final seen = away >= 1 ? 0.0 : widget.softEdge != null || song.id == _solid ? 1.0 : ((1 - away) * 2).clamp(0.0, 1.0);
      return Transform.translate(offset: Offset(at * width, 0), child: Opacity(opacity: seen, child: child));
    },
    child: ExcludeSemantics(
      excluding: step != 0,
      child: IgnorePointer(
        ignoring: step != 0,
        // Only the one playing flies between the small and the large player.
        child: HeroMode(enabled: step == 0, child: RepaintBoundary(child: widget.builder(context, song))),
      ),
    ),
  );
}

class _Bleed extends CustomClipper<Rect> {
  const _Bleed(this.by);
  final double by;

  @override
  Rect getClip(Size size) => (Offset.zero & size).inflate(by);

  @override
  bool shouldReclip(_Bleed old) => by != old.by;
}
