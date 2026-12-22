import 'package:arion/services/settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every setting a backup holds is also restored from one', () {
    expect(SettingsService.unchecked, isEmpty);
  });
}
