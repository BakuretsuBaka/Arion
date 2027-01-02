import 'package:arion/core/track.dart';
import 'package:arion/ui/widgets/song_slide.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Track _song(String id) => Track(id: id, title: id, artist: 'Me', origin: TrackOrigin.saavn);

class _Cover extends StatefulWidget {
  const _Cover(this.name);
  final String name;
  static final made = <String>[];
  @override
  State<_Cover> createState() => _CoverState();
}

class _CoverState extends State<_Cover> {
  @override
  void initState() {
    super.initState();
    _Cover.made.add(widget.name);
  }

  @override
  Widget build(BuildContext context) => AspectRatio(aspectRatio: 1, child: Text(widget.name));
}

void main() {
  late StateSetter set;
  var songs = <Track>[];
  var index = 0;
  var queue = 0;

  Future<void> show(WidgetTester tester, List<String> ids, {int at = 0, bool still = false, double? softEdge}) async {
    songs = [for (final id in ids) _song(id)];
    index = at;
    _Cover.made.clear();
    Future<void> go(int by) async {
      if (index + by >= 0 && index + by < songs.length) set(() => index += by);
    }

    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: still),
        child: Center(
          child: SizedBox(
            width: 300,
            child: StatefulBuilder(builder: (context, setState) {
              set = setState;
              return SongSlide(
                song: songs[index],
                index: index,
                queue: queue,
                previous: index > 0 ? songs[index - 1] : null,
                next: index + 1 < songs.length ? songs[index + 1] : null,
                onNext: () => go(1),
                onPrevious: () => go(-1),
                gap: 20,
                softEdge: softEdge,
                builder: (_, t) => _Cover(t.title),
              );
            }),
          ),
        ),
      ),
    ));
  }

  double x(WidgetTester tester, String id) => tester.getTopLeft(find.text(id)).dx;

  testWidgets('a skip slides the next song in beside the one leaving, its cover ready before', (tester) async {
    await show(tester, ['a', 'b', 'c']);
    final home = x(tester, 'a');
    expect(_Cover.made, unorderedEquals(['a', 'b']));
    expect(x(tester, 'b'), home + 320);

    set(() => index = 1);
    await tester.pump();
    // Starts from where they were: nothing jumps and nothing is blank.
    expect([x(tester, 'a'), x(tester, 'b')], [home, home + 320]);
    await tester.pump(const Duration(milliseconds: 160));
    expect(x(tester, 'b'), inExclusiveRange(home, home + 320));
    expect(x(tester, 'b') - x(tester, 'a'), moreOrLessEquals(320, epsilon: 0.01));
    await tester.pumpAndSettle();
    expect([x(tester, 'a'), x(tester, 'b'), x(tester, 'c')], [home - 320, home, home + 320]);
    // Moved, not made anew.
    expect(_Cover.made.where((n) => n == 'b'), hasLength(1));

    set(() => index = 0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    expect(x(tester, 'a'), inExclusiveRange(home - 320, home));
    await tester.pumpAndSettle();
    expect(x(tester, 'a'), home);
  });

  testWidgets('quick skips go on from where the slide is', (tester) async {
    await show(tester, ['a', 'b', 'c', 'd']);
    final home = x(tester, 'a');
    set(() => index = 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final then = x(tester, 'b');
    set(() => index = 2);
    await tester.pump();
    expect(x(tester, 'b'), moreOrLessEquals(then, epsilon: 0.01));
    expect(find.text('a'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(x(tester, 'c'), home);
    expect(find.text('a'), findsNothing);
  });

  testWidgets('a swipe brings the next song along, and comes back where there is none', (tester) async {
    await show(tester, ['a', 'b']);
    final home = x(tester, 'a');
    final finger = await tester.startGesture(tester.getCenter(find.text('a')));
    await finger.moveBy(const Offset(-40, 0));
    await finger.moveBy(const Offset(-100, 0));
    await tester.pump();
    expect(x(tester, 'a'), lessThan(home));
    expect(x(tester, 'b') - x(tester, 'a'), moreOrLessEquals(320, epsilon: 0.01));
    final was = x(tester, 'b');
    await finger.up();
    await tester.pump();
    expect(index, 1);
    expect(x(tester, 'b'), moreOrLessEquals(was, epsilon: 0.01));
    await tester.pumpAndSettle();
    expect(x(tester, 'b'), home);

    await tester.fling(find.text('b'), const Offset(-150, 0), 1000);
    await tester.pumpAndSettle();
    expect(index, 1);
    expect(x(tester, 'b'), home);
  });

  testWidgets('with soft edges the next song is fully there from the start', (tester) async {
    double seen(String id) => tester.widget<Opacity>(find.ancestor(of: find.text(id), matching: find.byType(Opacity)).first).opacity;
    for (final (edge, whole) in [(null, false), (12.0, true)]) {
      await tester.pumpWidget(const SizedBox());
      await show(tester, ['a', 'b'], softEdge: edge);
      final finger = await tester.startGesture(tester.getCenter(find.text('a')));
      await finger.moveBy(const Offset(-20, 0));
      await finger.moveBy(const Offset(-50, 0));
      await tester.pump();
      expect(seen('b') == 1, whole);
      expect(seen('a'), 1);
      await finger.up();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('a song swapped for another copy, or with animations off, is just there', (tester) async {
    await show(tester, ['a', 'b', 'c'], at: 1);
    final home = x(tester, 'b');
    set(() => songs[1] = _song('b2'));
    await tester.pump();
    expect(x(tester, 'b2'), home);
    expect(find.text('b'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await show(tester, ['a', 'b'], still: true);
    set(() => index = 1);
    await tester.pump();
    expect(x(tester, 'b'), home);
  });

  testWidgets('a song picked from a list is there without a slide', (tester) async {
    await show(tester, ['a', 'b', 'c']);
    final home = x(tester, 'a');
    set(() {
      queue++;
      index = 2;
    });
    await tester.pump();
    expect(x(tester, 'c'), home);
    expect(find.text('a'), findsNothing);
  });

  testWidgets('the same song twice, and two songs in turn, have their own places', (tester) async {
    await show(tester, ['a', 'a', 'b', 'a']);
    final home = tester.getTopLeft(find.text('a').last).dx;
    await tester.fling(find.text('a').last, const Offset(-150, 0), 1000);
    await tester.pumpAndSettle();
    expect(index, 1);
    set(() => index = 2);
    await tester.pumpAndSettle();
    expect(x(tester, 'b'), home);
    expect(find.text('a'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
}
