import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Tells its builder whether the page it sits on has finished sliding in.
///
/// Long song lists are slow to build on weaker machines, and doing that work
/// in the same frames as the page transition makes the transition stutter.
/// Pages show their header first and add the list once this turns true.
class WhenSettled extends StatefulWidget {
  const WhenSettled({super.key, required this.builder});

  final Widget Function(BuildContext context, bool settled) builder;

  @override
  State<WhenSettled> createState() => _WhenSettledState();
}

class _WhenSettledState extends State<WhenSettled> {
  Animation<double>? _animation;
  bool _settled = false;

  @override
  void initState() {
    super.initState();
    // A route's animation still reports "completed" while its first frame is
    // being built, so look at it once that frame is done.
    SchedulerBinding.instance.addPostFrameCallback((_) => _check());
  }

  void _check() {
    if (!mounted || _settled) return;
    final animation = ModalRoute.of(context)?.animation;
    if (animation == null || animation.isCompleted) {
      setState(() => _settled = true);
    } else if (!identical(animation, _animation)) {
      _animation?.removeStatusListener(_onStatus);
      _animation = animation..addStatusListener(_onStatus);
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted && !_settled) {
      setState(() => _settled = true);
    }
  }

  @override
  void dispose() {
    _animation?.removeStatusListener(_onStatus);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _settled);
}
