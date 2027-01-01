import 'package:flutter/material.dart';

import '../../core/errors.dart';
import '../../l10n/tr.dart';

/// Why a page couldn't be loaded, and a button to try it again.
class LoadFailed extends StatelessWidget {
  const LoadFailed(this.message, {super.key, required this.onRetry});
  LoadFailed.of(Object error, {super.key, required this.onRetry}) : message = tr('Could not load: {0}', [friendlyError(error)]);

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton.tonal(onPressed: onRetry, child: Text(tr('Try again'))),
          ]),
        ),
      );
}
