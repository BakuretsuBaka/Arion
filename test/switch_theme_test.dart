import 'package:arion/ui/switch_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a switch that can’t be changed is grey, on or off', () {
    final scheme = ColorScheme.fromSeed(seedColor: Colors.red, brightness: Brightness.dark).copyWith(primary: Colors.red);
    final theme = appSwitchTheme(scheme);
    for (final on in [<WidgetState>{}, {WidgetState.selected}]) {
      final off = {...on, WidgetState.disabled};
      expect(theme.trackColor!.resolve(off), scheme.onSurface.withValues(alpha: 0.12));
      expect(theme.thumbColor!.resolve(off), scheme.onSurface.withValues(alpha: 0.38));
    }
    expect(theme.trackColor!.resolve({WidgetState.selected}), Colors.red);
    expect(theme.thumbColor!.resolve({WidgetState.selected}), Colors.white);
  });
}
