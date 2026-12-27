import 'package:arion/sources/source.dart';
import 'package:arion/ui/widgets/track_actions.dart';
import 'package:flutter_test/flutter_test.dart';

class _Source extends OnlineSource {
  _Source(this.id);
  @override
  final String id;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // In the order arranged in Settings.
  final all = <OnlineSource>[for (final id in ['musify', 'youtube', 'saavn', 'audius']) _Source(id)];
  List<String> asked(List<String> yours, {Set<String> off = const {}}) =>
      [for (final s in profileSources(all, yours, (id) => !off.contains(id))) s.id];

  test('the source you have most of their songs from is asked first, then your order', () {
    expect(asked(['saavn', 'youtube']), ['saavn', 'youtube', 'musify', 'audius']);
    expect(asked(const []), ['musify', 'youtube', 'saavn', 'audius']);
  });

  test('a switched-off source is asked only when your songs are from it', () {
    expect(asked(['audius'], off: {'audius', 'musify'}), ['audius', 'youtube', 'saavn']);
    expect(asked(const ['hifi'], off: {'audius'}), ['musify', 'youtube', 'saavn']);
  });
}
