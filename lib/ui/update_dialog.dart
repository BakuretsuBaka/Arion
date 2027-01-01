import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/updater.dart';
import '../l10n/tr.dart';

/// Where donations go.
const supportPage = 'https://buymeacoffee.com/bakubaka';

bool _open = false;

/// Once: the start and the settings may both find the update at the same time.
Future<void> showUpdateDialog(BuildContext context) async {
  if (_open) return;
  _open = true;
  try {
    await showDialog<void>(context: context, builder: (_) => const _UpdateDialog());
  } finally {
    _open = false;
  }
}

class _UpdateDialog extends StatelessWidget {
  const _UpdateDialog();

  @override
  Widget build(BuildContext context) {
    final u = context.watch<UpdateService>();
    final rel = u.latest;
    final busy = u.state == UpdateState.downloading || u.state == UpdateState.installing;
    return AlertDialog(
      icon: const Icon(Icons.system_update_rounded),
      title: Text(rel == null ? tr('Update') : tr('Arion {0} is available', [rel.version])),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420, maxHeight: 320),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('You have {0}.', [u.currentVersion])),
          if (rel != null && rel.notes.trim().isNotEmpty) ...[
            const SizedBox(height: 12),
            Flexible(child: SingleChildScrollView(child: Text(rel.notes.trim()))),
          ],
          if (busy) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(value: u.state == UpdateState.installing || u.progress == 0 ? null : u.progress),
            const SizedBox(height: 8),
            Text(u.state == UpdateState.installing ? tr('Installing…') : tr('Downloading {0}%', [(u.progress * 100).round()])),
          ],
          if (u.error != null) ...[
            const SizedBox(height: 12),
            Text(u.error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ]),
      ),
      // Apart from the update's own buttons; above them where there's no room.
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actionsOverflowButtonSpacing: 12,
      actions: [
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFFFFDD00), foregroundColor: Colors.black),
          onPressed: () => launchUrl(Uri.parse(supportPage), mode: LaunchMode.externalApplication),
          icon: const Icon(Icons.coffee_rounded, size: 18),
          label: Text(tr('Buy me a coffee'), style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
        Row(mainAxisSize: MainAxisSize.min, children: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(context), child: Text(tr('Later'))),
          const SizedBox(width: 8),
          FilledButton(onPressed: busy ? null : u.install, child: Text(tr('Update now'))),
        ]),
      ],
    );
  }
}
