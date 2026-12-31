import 'package:arion/ui/widgets/sheet_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Page extends StatefulWidget {
  const _Page();
  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  late final scroll = SheetScrollController(() => SheetRoute.of(context));
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SingleChildScrollView(
      controller: scroll,
      physics: const ClampingScrollPhysics(),
      child: const Column(children: [
        Hero(tag: 'cover', child: SizedBox(key: Key('large'), width: 300, height: 300, child: Placeholder())),
        SizedBox(height: 1200),
      ]),
    ),
  );
}

void main() {
  final key = GlobalKey<NavigatorState>();
  final page = find.byType(_Page), small = find.byKey(const Key('small')), large = find.byKey(const Key('large'));

  late SheetHeroController covers;
  setUp(() => covers = SheetHeroController());
  tearDown(() => covers.dispose());

  Future<void> open(WidgetTester tester, {Size size = const Size(400, 800)}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      navigatorKey: key,
      builder: (_, child) => HeroControllerScope(controller: covers, child: child!),
      home: const Scaffold(
        body: Align(
          alignment: Alignment.bottomLeft,
          child: Hero(tag: 'cover', child: SizedBox(key: Key('small'), width: 40, height: 40, child: Placeholder())),
        ),
      ),
    ));
    key.currentState!.push(SheetRoute(pageBuilder: (_, _, _) => const _Page()));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(page).dy, 0);
  }

  double top(WidgetTester tester) => tester.getTopLeft(page).dy;

  testWidgets('follows the finger with its cover, over the page with the small player', (tester) async {
    await open(tester);
    final finger = await tester.startGesture(const Offset(200, 300));
    await finger.moveBy(const Offset(0, 20));
    await finger.moveBy(const Offset(0, 100));
    await tester.pump();
    final at = top(tester);
    expect(at, closeTo(110, 15));
    // The cover is still the sheet's, and the small player has its own.
    expect(tester.getTopLeft(large).dy, at);
    expect(small, findsOneWidget);

    // Pushed up again it goes back first, and only then scrolls.
    await finger.moveBy(const Offset(0, -60));
    await tester.pump();
    expect(top(tester), closeTo(at - 60, .1));
    expect(tester.getTopLeft(large).dy, top(tester));
    await finger.moveBy(const Offset(0, -100));
    await tester.pump();
    expect(top(tester), 0);
    expect(tester.getTopLeft(large).dy, closeTo(at - 160, .1));
    await finger.up();
    await tester.pumpAndSettle();
    expect(page, findsOneWidget);
    expect(key.currentState!.userGestureInProgress, isFalse);
  });

  testWidgets('let go far down or flicked it closes, a little way down it comes back', (tester) async {
    await open(tester);
    Future<void> drag(double by, {required int ms}) async {
      await tester.timedDrag(find.byType(SingleChildScrollView), Offset(0, by), Duration(milliseconds: ms));
      await tester.pumpAndSettle();
    }

    await drag(120, ms: 2000);
    expect((top(tester), key.currentState!.userGestureInProgress), (0, false));
    // A second go works as the first.
    await drag(450, ms: 4000);
    expect(page, findsNothing);
    expect(small, findsOneWidget);
    expect(key.currentState!.userGestureInProgress, isFalse);

    await open(tester);
    await drag(120, ms: 100);
    expect(page, findsNothing);
  });

  testWidgets('from page to page each small player keeps its cover', (tester) async {
    await open(tester);
    const second = Key('second');
    MaterialPageRoute<void> other() => MaterialPageRoute(
      builder: (_) => const Scaffold(
        body: Align(
          alignment: Alignment.bottomRight,
          child: Hero(tag: 'cover', child: SizedBox(key: second, width: 40, height: 40, child: Placeholder())),
        ),
      ),
    );
    // Where its page has it, half way in or out.
    void stays() {
      final at = tester.getRect(find.byKey(second)), on = tester.getRect(find.ancestor(of: find.byKey(second), matching: find.byType(Scaffold)));
      expect(at.bottomRight, on.bottomRight);
    }

    for (final below in [large, small]) {
      key.currentState!.push(other());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      stays();
      expect(below, findsOneWidget);
      await tester.pumpAndSettle();
      key.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      stays();
      expect(below, findsOneWidget);
      await tester.pumpAndSettle();
      // First over the sheet, then over the page below it.
      if (below == large) key.currentState!.pop();
      await tester.pumpAndSettle();
    }

    // Opening the sheet it still flies.
    key.currentState!.push(SheetRoute(pageBuilder: (_, _, _) => const _Page()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(small.evaluate().isEmpty || large.evaluate().isEmpty || tester.getTopLeft(large).dy != top(tester), isTrue);
    await tester.pumpAndSettle();
    expect(large, findsOneWidget);
  }, variant: TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.android, TargetPlatform.windows}));

  testWidgets('scrolled down, a swipe down scrolls', (tester) async {
    await open(tester);
    await tester.timedDrag(find.byType(SingleChildScrollView), const Offset(0, -400), const Duration(seconds: 2));
    await tester.pumpAndSettle();
    await tester.timedDrag(find.byType(SingleChildScrollView), const Offset(0, 200), const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(top(tester), 0);
    expect(tester.getTopLeft(large).dy, lessThan(-100));
  });

  for (final (what, size, flies) in [('phone', const Size(400, 800), false), ('wide window', const Size(1200, 800), true)]) {
    testWidgets('closed with the button on a $what, the cover ${flies ? 'flies' : 'leaves with the sheet'}', (tester) async {
      await open(tester, size: size);
      key.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final at = top(tester);
      // Fast at first, slower at the end.
      expect(at, greaterThan(size.height * .3));
      // In flight, neither page shows its own.
      expect(large.evaluate().isEmpty || (tester.getTopLeft(large).dy - at).abs() > .1, flies);
      await tester.pumpAndSettle();
      expect(page, findsNothing);
      expect(small, findsOneWidget);
    });
  }
}
