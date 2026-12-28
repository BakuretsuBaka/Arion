import 'package:flutter/material.dart';

import 'pointer_popup.dart';

/// Dragging the list in [child] puts the keyboard away, which covers half of
/// it. On a computer the search field keeps the cursor.
class HideKeyboardOnScroll extends StatelessWidget {
  const HideKeyboardOnScroll({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => NotificationListener<ScrollStartNotification>(
    onNotification: (scroll) {
      // Not the chips' own scrolling, nor a list that moves by itself.
      if (!desktopMenus && scroll.dragDetails != null && scroll.metrics.axis == Axis.vertical) {
        FocusManager.instance.primaryFocus?.unfocus();
      }
      return false;
    },
    child: child,
  );
}
