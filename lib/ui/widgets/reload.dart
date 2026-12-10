import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/library.dart';
import '../../services/settings.dart';

/// ⌘R / Ctrl+R. Each page says how it reloads itself, and only what is on
/// screen does: not hidden tabs, and not pages under the one you're on.
class Reloadable extends StatefulWidget {
  const Reloadable({super.key, required this.onReload, required this.child});
  final VoidCallback onReload;
  final Widget child;

  @override
  State<Reloadable> createState() => _ReloadableState();
}

final _pages = <_ReloadableState>[];

/// Reloads what is on screen. False if nothing there can.
bool reloadPage() {
  var any = false;
  for (final page in List.of(_pages)) {
    if (!page.mounted || !TickerMode.valuesOf(page.context).enabled) continue;
    if (!(ModalRoute.of(page.context)?.isCurrent ?? true)) continue;
    page.widget.onReload();
    any = true;
  }
  return any;
}

/// Looks for new, changed or removed files in your music folders.
void rescanLibrary(BuildContext context) {
  final settings = context.read<SettingsService>();
  context.read<LibraryService>().scan([...settings.libraryFolders, settings.downloadFolder]);
}

class _ReloadableState extends State<Reloadable> {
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
