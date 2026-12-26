import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// On a computer, menus open by the mouse, like Spotify's; phones and tablets
/// keep their sheets from the bottom.
bool get desktopMenus => switch (defaultTargetPlatform) {
      TargetPlatform.macOS || TargetPlatform.windows || TargetPlatform.linux => true,
      _ => false,
    };

Offset? _lastDown;
bool _watching = false;

/// Remembers where the mouse was last pressed. Called once, at startup.
void watchPointer() {
  if (_watching) return;
  _watching = true;
  GestureBinding.instance.pointerRouter.addGlobalRoute((event) {
    if (event is PointerDownEvent) _lastDown = event.position;
  });
}

/// Where a menu asked for by a click belongs.
Offset pointerSpot(BuildContext context) => _lastDown ?? MediaQuery.sizeOf(context).center(Offset.zero);

/// A panel beside the mouse, for what is more than a list of commands. A click
/// outside or Escape closes it.
Future<T?> showAtPointer<T>(BuildContext context, {required double width, required WidgetBuilder builder}) {
  final at = pointerSpot(context);
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.transparent,
    transitionDuration: Duration.zero,
    pageBuilder: (context, _, _) => CustomSingleChildLayout(
      delegate: _Beside(at, width),
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        elevation: 8,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: builder(context),
      ),
    ),
  );
}

/// Right of and below [at] where there is room, else to the other side of it,
/// and always inside the window.
class _Beside extends SingleChildLayoutDelegate {
  _Beside(this.at, this.width);
  final Offset at;
  final double width;
  static const _edge = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints window) => BoxConstraints(
        minWidth: width.clamp(0, window.maxWidth - 2 * _edge),
        maxWidth: width.clamp(0, window.maxWidth - 2 * _edge),
        maxHeight: (window.maxHeight - 2 * _edge).clamp(0, double.infinity),
      );

  @override
  Offset getPositionForChild(Size window, Size child) {
    double place(double pointer, double length, double room) {
      final after = pointer + length + _edge <= room ? pointer : pointer - length;
      return after.clamp(_edge, (room - length - _edge).clamp(_edge, double.infinity));
    }

    return Offset(place(at.dx, child.width, window.width), place(at.dy, child.height, window.height));
  }

  @override
  bool shouldRelayout(_Beside old) => old.at != at || old.width != width;
}
