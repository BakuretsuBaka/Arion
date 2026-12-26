import 'package:flutter/material.dart';

/// ⌘C / Ctrl+C. A page with a link of its own says how to copy it; on any
/// other, the shortcut copies the playing song's.
class Copyable extends StatefulWidget {
  const Copyable({super.key, required this.onCopy, required this.child});

  /// Null from it while the page has no link.
  final VoidCallback? Function() onCopy;
  final Widget child;

  @override
  State<Copyable> createState() => _CopyableState();
}

final _pages = <_CopyableState>[];

/// Copies the link of the page on screen. False if it has none.
bool copyPageLink() {
  for (final page in _pages.reversed) {
    if (!page.mounted || !TickerMode.valuesOf(page.context).enabled) continue;
    if (!(ModalRoute.of(page.context)?.isCurrent ?? true)) continue;
    if (page.widget.onCopy() case final copy?) {
      copy();
      return true;
    }
  }
  return false;
}

class _CopyableState extends State<Copyable> {
  @override
  void initState() {
    super.initState();
    _pages.add(this);
  }

  @override
  void dispose() {
    _pages.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
