import 'package:flutter/material.dart';

/// The app's switches: the accent colour when on, and grey when they can't be
/// changed, on or off, so they match their greyed-out row.
SwitchThemeData appSwitchTheme(ColorScheme scheme) {
  return SwitchThemeData(
    thumbColor: WidgetStateProperty.resolveWith((s) {
      if (s.contains(WidgetState.disabled)) return scheme.onSurface.withValues(alpha: 0.38);
      return s.contains(WidgetState.selected) ? Colors.white : scheme.onSurfaceVariant;
    }),
    trackColor: WidgetStateProperty.resolveWith((s) {
      if (s.contains(WidgetState.disabled)) return scheme.onSurface.withValues(alpha: 0.12);
      return s.contains(WidgetState.selected) ? scheme.primary : scheme.surfaceContainerHighest;
    }),
    trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
  );
}
