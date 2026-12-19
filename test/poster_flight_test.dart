import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/ui/screens/details_common.dart';
import 'package:sahra/ui/widgets/cards.dart';
import 'package:sahra/ui/widgets/poster_flight.dart';

final _movie = MediaItem(kind: MediaKind.movie, id: 7, name: 'Movie');

// A card with no artwork and no TMDB lookup, so the test needs no app state.
final _card = MediaItem(kind: MediaKind.live, id: 9, name: 'Card');

void main() {
  test('the poster lands in the details poster slot, mirrored for Arabic', () {
    const size = Size(1440, 900);
    final ltr = PosterFlight.target(size, TextDirection.ltr);
    final rtl = PosterFlight.target(size, TextDirection.rtl);
    final h = PosterFlight.headerHeight(size);
    expect(ltr.size, PosterFlight.slotSize);
    expect(ltr.right, size.width - PosterFlight.slotEnd);
    expect(ltr.bottom, h - PosterFlight.slotBottom);
    expect(rtl.left, PosterFlight.slotEnd);
    expect(rtl.top, ltr.top);
  });

  test('a narrow window has no slot, so the poster grows in the middle', () {
    const size = Size(800, 700);
    final r = PosterFlight.target(size, TextDirection.ltr);
    expect(r.center.dx, size.width / 2);
    expect(r.height, closeTo(r.width * 1.5, 0.01));
    expect(r.bottom, lessThanOrEqualTo(PosterFlight.headerHeight(size)));
  });

  testWidgets('a record is used once and only for the same title', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (c) {
        ctx = c;
        return const SizedBox(width: 100, height: 150);
      }),
    ));
    PosterFlight.record(ctx, _movie, 'owner');
    expect(PosterFlight.take(MediaItem(kind: MediaKind.movie, id: 8, name: 'Other')), isNull);
    PosterFlight.record(ctx, _movie, 'owner');
    expect(PosterFlight.take(_movie), isNotNull);
    expect(PosterFlight.take(_movie), isNull);
  });

  testWidgets('the poster flies out, the card hides, and back restores focus', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 160,
            height: 280,
            child: Builder(
              builder: (c) => PosterCard(
                key: const ValueKey('card'),
                item: _card,
                watched: false,
                onTap: () => Navigator.of(c).push(PosterFlight.route(
                  const Scaffold(body: Text('details')),
                  origin: PosterFlight.take(_card),
                )),
              ),
            ),
          ),
        ),
      ),
    ));

    // Keyboard: focus the card and press Enter.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final cardFocus = FocusManager.instance.primaryFocus;
    expect(cardFocus, isNotNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    // Mid-flight: the card's own poster is hidden while its copy moves.
    expect(PosterFlight.flying.value, isNotNull);
    final hidden = tester.widgetList<Opacity>(
        find.descendant(of: find.byKey(const ValueKey('card')), matching: find.byType(Opacity)));
    expect(hidden.any((o) => o.opacity == 0), isTrue);

    await tester.pumpAndSettle();
    expect(find.text('details'), findsOneWidget);
    expect(PosterFlight.flying.value, isNull);

    navKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(PosterFlight.flying.value, isNotNull);
    await tester.pumpAndSettle();
    expect(PosterFlight.flying.value, isNull);
    expect(FocusManager.instance.primaryFocus, cardFocus);
  });

  testWidgets('reduced motion opens the page with no flight', (tester) async {
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      builder: (c, child) =>
          MediaQuery(data: MediaQuery.of(c).copyWith(disableAnimations: true), child: child!),
      home: const SizedBox(),
    ));
    navKey.currentState!.push(PosterFlight.route(const Text('details'),
        origin: PosterOrigin('movie:7', const Rect.fromLTWH(0, 0, 100, 150), null, 'x', DateTime.now())));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(PosterFlight.flying.value, isNull);
    await tester.pumpAndSettle();
  });

  testWidgets('About repeats the plot only when the header cuts it off', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      ctx = c;
      return const SizedBox();
    })));
    expect(DetailHeader.plotFits(ctx, 'A short plot.'), isTrue);
    expect(DetailHeader.plotFits(ctx, List.filled(80, 'A much longer plot line').join(' ')), isFalse);
  });

  testWidgets('a Top 10 card hands its poster to the flight too', (tester) async {
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 220,
            height: 240,
            child: Builder(
              builder: (c) => Top10Card(
                key: const ValueKey('top'),
                rank: 1,
                item: _card,
                onTap: () => Navigator.of(c).push(PosterFlight.route(
                  const Scaffold(body: Text('details')),
                  origin: PosterFlight.take(_card),
                )),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.byType(ClipRRect).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(PosterFlight.flying.value, isNotNull);
    final hidden = tester.widgetList<Opacity>(
        find.descendant(of: find.byKey(const ValueKey('top')), matching: find.byType(Opacity)));
    expect(hidden.any((o) => o.opacity == 0), isTrue);
    await tester.pumpAndSettle();
    expect(PosterFlight.flying.value, isNull);
  });
}
