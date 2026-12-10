import 'package:flutter/material.dart';

/// ⌘F / Ctrl+F. A page with a search box of its own says how to get to it;
/// without one on screen the shortcut opens Search instead.
class Findable extends StatefulWidget {
  const Findable({super.key, required this.onFind, required this.child});
  final VoidCallback onFind;
  final Widget child;

  @override
  State<Findable> createState() => _FindableState();
}

final _boxes = <_FindableState>[];

/// Goes to the search box of the page on screen. False if it has none.
bool findOnPage() {
  for (final box in _boxes.reversed) {
    if (!box.mounted || !TickerMode.valuesOf(box.context).enabled) continue;
    if (!(ModalRoute.of(box.context)?.isCurrent ?? true)) continue;
    // It may have been scrolled out of sight.
    Scrollable.ensureVisible(box.context);
    box.widget.onFind();
    return true;
  }
  return false;
}

class _FindableState extends State<Findable> {
  @override
  void initState() {
    super.initState();
    _boxes.add(this);
  }

  @override
  void dispose() {
    _boxes.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
