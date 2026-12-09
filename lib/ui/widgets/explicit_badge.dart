import 'package:flutter/material.dart';

import '../../l10n/tr.dart';

/// The small "E" next to songs with explicit lyrics, like Spotify's.
class ExplicitBadge extends StatelessWidget {
  const ExplicitBadge({super.key, this.size = 14});

  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: tr('Explicit'),
      excludeSemantics: true,
      child: Tooltip(
        message: tr('Explicit'),
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(size * 0.18),
          ),
          child: Text(
            'E',
            style: TextStyle(
              color: scheme.surface,
              fontSize: size * 0.7,
              height: 1,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ),
    );
  }
}
