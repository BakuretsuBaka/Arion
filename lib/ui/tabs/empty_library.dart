import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/library.dart';
import '../../services/settings.dart';
import '../../l10n/tr.dart';

class EmptyLibrary extends StatelessWidget {
  const EmptyLibrary({super.key, required this.onGoOnline});
  final VoidCallback onGoOnline;

  @override
  Widget build(BuildContext context) {
    final lib = context.watch<LibraryService>();
    final settings = context.read<SettingsService>();
    final scheme = Theme.of(context).colorScheme;
    if (lib.scanning) {
      return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
        CircularProgressIndicator(),
        SizedBox(height: 16),
        Text(tr('Scanning your music…')),
      ]));
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.library_music_outlined, size: 72, color: scheme.onSurfaceVariant),
          const SizedBox(height: 16),
          Text(tr('Your library is empty'), style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(tr('Arion looks in: {0}', [settings.libraryFolders.join(', ')]),
              textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)),
          if (lib.error != null) Text(lib.error!, style: TextStyle(color: scheme.error)),
          const SizedBox(height: 24),
          Wrap(spacing: 12, runSpacing: 12, alignment: WrapAlignment.center, children: [
            FilledButton.icon(onPressed: onGoOnline, icon: const Icon(Icons.travel_explore_rounded), label: Text(tr('Search online'))),
            if (lib.notAllowed)
              OutlinedButton.icon(
                onPressed: () => lib.openPermissions([...settings.libraryFolders, settings.downloadFolder]),
                icon: const Icon(Icons.lock_open_rounded),
                label: Text(tr('Allow access')),
              ),
            OutlinedButton.icon(
              onPressed: () => lib.scan([...settings.libraryFolders, settings.downloadFolder]),
              icon: const Icon(Icons.refresh_rounded),
              label: Text(tr('Rescan')),
            ),
          ]),
        ]),
      ),
    );
  }
}
