import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

/// A page that comes up from the bottom and, on a phone, is pulled down with
/// the finger to close, like Spotify's player: all of it moves as one, its top
/// corners rounded, and it leaves at the speed it was let go with.
class SheetRoute extends PageRouteBuilder<void> {
  SheetRoute({required super.pageBuilder})
    : super(transitionDuration: const Duration(milliseconds: 250), reverseTransitionDuration: const Duration(milliseconds: 250));

  /// The sheet [context] is in, if it can be pulled.
  static SheetRoute? of(BuildContext context) {
    final route = ModalRoute.of(context);
    return route is SheetRoute ? route : null;
  }

  static bool _phone(BuildContext context) => MediaQuery.sizeOf(context).width <= 760;

  static const _corners = 16.0;

  /// Faster than this, a flick decides, however far it went.
  static const _flick = 400.0;

  /// Further than this share of the screen, it closes when let go.
  static const _far = 0.25;

  /// Its cover doesn't fly to the small player when it closes: that would tear
  /// it out of the sheet.
  final _coverStays = ValueNotifier(false);

  /// Set while a finger moves it. The navigator has to be told when that ends.
  NavigatorState? _pulling;
  bool get isPulled => _pulling != null;

  double get _height => navigator!.context.size!.height;

  /// Moves it with the finger, [dy] down. Returns what is left of an upward
  /// move once it is all the way up again.
  double pull(double dy) {
    final controller = this.controller!;
    if (_pulling == null) {
      if (dy <= 0 || !isCurrent || !controller.isCompleted) return dy;
      _pulling = navigator!..didStartUserGesture();
    }
    final up = (1 - controller.value) * _height;
    controller.value -= dy / _height;
    return dy < -up ? dy + up : 0;
  }

  /// The finger let go, moving down at [speed] points a second.
  void letGo(double speed) {
    final nav = _pulling;
    if (nav == null) return;
    _pulling = null;
    final controller = this.controller!;
    final close = isCurrent && (speed.abs() > _flick ? speed > 0 : 1 - controller.value > _far);
    // easeOutCubic starts at three times its average speed: this long, it
    // carries on as fast as the finger was.
    Duration time(double share) =>
        Duration(milliseconds: (3000 * share * _height / max(speed.abs(), 1)).clamp(150, 300).round());
    if (close) {
      final left = controller.value;
      nav.pop();
      if (controller.isAnimating) controller.animateBack(0, duration: time(left), curve: Curves.easeOutCubic);
    } else {
      controller.animateTo(1, duration: time(1 - controller.value), curve: Curves.easeOutCubic);
    }
    if (!controller.isAnimating) return nav.didStopUserGesture();
    late final AnimationStatusListener done;
    done = (status) {
      if (status.isAnimating) return;
      controller.removeStatusListener(done);
      nav.didStopUserGesture();
    };
    controller.addStatusListener(done);
  }

  @override
  bool didPop(void result) {
    if (_phone(navigator!.context)) _coverStays.value = true;
    return super.didPop(result);
  }

  @override
  void dispose() {
    // Taken away under the finger.
    if (_pulling case final nav?) {
      scheduleMicrotask(() {
        if (nav.mounted) nav.didStopUserGesture();
      });
    }
    _coverStays.dispose();
    super.dispose();
  }

  // Inside the page: flying covers are looked for from there down.
  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) => ValueListenableBuilder(
    valueListenable: _coverStays,
    builder: (_, stays, child) => HeroMode(enabled: !stays, child: child!),
    child: super.buildPage(context, animation, secondaryAnimation),
  );

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    final phone = _phone(context);
    // Under the finger it is where the finger is; else it slows down at the
    // end, both ways.
    final double shown;
    if (Navigator.of(context).userGestureInProgress) {
      shown = animation.value;
    } else if (animation.status == AnimationStatus.reverse) {
      shown = Curves.easeInCubic.transform(animation.value);
    } else {
      shown = Curves.easeOutCubic.transform(animation.value);
    }
    final down = (1 - shown) * MediaQuery.sizeOf(context).height;
    return FractionalTranslation(
      translation: Offset(0, 1 - shown),
      child: ClipRRect(
        borderRadius: BorderRadius.vertical(top: Radius.circular(phone ? min(down, _corners) : 0)),
        child: child,
      ),
    );
  }
}

/// Flies the cover only between the small player and a [SheetRoute] that opens
/// or closes. Every page has a small player of its own: between two of those
/// it would leave its card and glide across the changing pages.
class SheetHeroController extends HeroController {
  SheetHeroController() : super(createRectTween: (begin, end) => MaterialRectArcTween(begin: begin, end: end));

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    final opens = topRoute is SheetRoute && topRoute.animation?.status == AnimationStatus.forward;
    final closes = previousTopRoute is SheetRoute && previousTopRoute.animation?.status == AnimationStatus.reverse;
    if (opens || closes) super.didChangeTop(topRoute, previousTopRoute);
  }
}

/// For the scrolling content of a [SheetRoute]: pulled down at its top, it
/// moves the sheet, and pushed up again first puts the sheet back.
class SheetScrollController extends ScrollController {
  SheetScrollController(this.sheet);
  final SheetRoute? Function() sheet;

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) =>
      _SheetScrollPosition(sheet, physics: physics, context: context, oldPosition: oldPosition);
}

class _SheetScrollPosition extends ScrollPositionWithSingleContext {
  _SheetScrollPosition(this.sheet, {required super.physics, required super.context, super.oldPosition});
  final SheetRoute? Function() sheet;

  @override
  void applyUserOffset(double delta) {
    final sheet = this.sheet();
    var left = delta;
    if (sheet != null && (sheet.isPulled || delta > 0 && pixels <= minScrollExtent)) {
      left = sheet.pull(delta);
      if (left == 0) return;
    }
    super.applyUserOffset(left);
  }

  @override
  void goBallistic(double velocity) {
    final sheet = this.sheet();
    if (sheet != null && sheet.isPulled) {
      sheet.letGo(-velocity);
      return super.goBallistic(0);
    }
    super.goBallistic(velocity);
  }
}
