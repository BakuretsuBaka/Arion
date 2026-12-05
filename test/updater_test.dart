import 'package:arion/services/updater.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('version comparison', () {
    expect(UpdateService.isNewer('v1.0.1', '1.0.0'), isTrue);
    expect(UpdateService.isNewer('v1.2.10', '1.2.9'), isTrue);
    expect(UpdateService.isNewer('1.0.0', '1.0.0'), isFalse);
    expect(UpdateService.isNewer('v0.9.9', '1.0.0'), isFalse);
    expect(UpdateService.isNewer('v2.0', '1.9.9+5'), isTrue);
  });

  test('release notes lose markdown', () {
    expect(UpdateService.plainNotes('## What\'s new\n**Full Changelog**: [compare](https://x)'),
        "What's new\nFull Changelog: compare");
  });
}
