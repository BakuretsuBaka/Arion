import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/updater.dart';

Future<void> showUpdateDialog(BuildContext context) => showDialog(
      context: context,
      builder: (_) => const _UpdateDialog(),
    );

class _UpdateDialog extends StatelessWidget {
  const _UpdateDialog();

  @override
  Widget build(BuildContext context) {
    final u = context.watch<UpdateService>();
    final rel = u.latest;
    final busy = u.state == UpdateState.downloading || u.state == UpdateState.installing;
    return AlertDialog(
      icon: const Icon(Icons.system_update_rounded),
      title: Text(rel == null ? 'Update' : 'Arion ${rel.version} is available'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420, maxHeight: 320),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('You have ${u.currentVersion}.'),
          if (rel != null && rel.notes.trim().isNotEmpty) ...[
            const SizedBox(height: 12),
            Flexible(child: SingleChildScrollView(child: Text(rel.notes.trim()))),
          ],
          if (busy) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(value: u.state == UpdateState.installing || u.progress == 0 ? null : u.progress),
            const SizedBox(height: 8),
            Text(u.state == UpdateState.installing ? 'Installing…' : 'Downloading ${(u.progress * 100).round()}%'),
          ],
          if (u.error != null) ...[
            const SizedBox(height: 12),
            Text(u.error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: busy ? null : () => Navigator.pop(context), child: const Text('Later')),
        FilledButton(onPressed: busy ? null : u.install, child: const Text('Update now')),
      ],
    );
  }
}
