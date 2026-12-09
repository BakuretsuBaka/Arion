import 'package:arion/services/user_library.dart';
import 'package:arion/ui/widgets/track_table.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a playlist remembers when songs were added', () {
    final pl = Playlist(id: 'p', name: 'P', created: DateTime(2026), trackIds: ['a', 'b'], added: {'a': 1000, 'gone': 5});
    final again = Playlist.fromJson(pl.toJson());
    expect(again.added, {'a': 1000});
    expect(again.addedAt('b'), isNull);
  });

  testWidgets('says how long ago something was added', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const SizedBox();
    })));
    final now = DateTime(2026, 12, 10, 1);
    String ago(DateTime d) => addedAgo(context, d, now: now);
    expect(ago(DateTime(2026, 12, 10)), 'Today');
    expect(ago(DateTime(2026, 12, 9, 23)), '1 day ago');
    expect(ago(DateTime(2026, 12, 7)), '3 days ago');
    expect(ago(DateTime(2026, 11, 20)), '2 weeks ago');
    expect(ago(DateTime(2026, 3, 1)), contains('Mar'));
    expect(ago(DateTime(2025, 3, 1)), contains('2025'));
  });
}
