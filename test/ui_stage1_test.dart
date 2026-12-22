import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/providers/watchlist.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/widgets/cover_flow.dart';
import 'package:flauncher/widgets/content_grid.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'package:flauncher/widgets/ui_style.dart';

void main() {
  testWidgets('Straight cover path retains perspective on both aspect ratios',
      (tester) async {
    for (final ratio in [2 / 3, 16 / 9]) {
      await tester.pumpWidget(MaterialApp(
          home: SizedBox(
              width: 960,
              height: 500,
              child: CoverFlow(
                  position: const AlwaysStoppedAnimation(2),
                  aspectRatio: ratio,
                  cards: List.generate(
                      5,
                      (i) => ColoredBox(
                          color: Colors.blue, child: Text('$i')))))));
      final transforms =
          tester.widgetList<Transform>(find.byType(Transform)).toList();
      expect(transforms, isNotEmpty);
      for (final transform in transforms) {
        expect(transform.transform.storage[13], 0); // No vertical arc.
      }
      expect(transforms.any((t) => t.transform.storage[8] > 0), isTrue);
      expect(transforms.any((t) => t.transform.storage[8] < 0), isTrue);
      expect(tester.takeException(), isNull);
    }
  });
  testWidgets(
      'CoverFlow sides tilt inward and share the poster bottom baseline',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    await tester.pumpWidget(MaterialApp(
        home: Center(
            child: SizedBox(
                width: 960,
                height: 400,
                child: CoverFlow(
                    position: const AlwaysStoppedAnimation(2),
                    aspectRatio: 2 / 3,
                    cards: List.generate(
                        5, (_) => const ColoredBox(color: Colors.blue)))))));
    final bottoms = <double>[];
    for (final i in [1, 2, 3]) {
      final slot = find.byKey(ValueKey('cover-slot-$i-0'));
      final projection =
          find.descendant(of: slot, matching: find.byType(Transform)).first;
      final t = tester.widget<Transform>(projection),
          size = tester.getSize(projection);
      final pivot = t.alignment!.resolve(TextDirection.ltr).alongSize(size);
      Offset project(Offset p) =>
          MatrixUtils.transformPoint(t.transform, p - pivot) + pivot;
      final left = project(Offset.zero), right = project(Offset(size.width, 0));
      if (i == 1) expect(left.dy, lessThan(right.dy));
      if (i == 3) expect(right.dy, lessThan(left.dy));
      final bottom = size.height - 34;
      final a = project(Offset(0, bottom)),
          b = project(Offset(size.width, bottom));
      expect(a.dy, closeTo(b.dy, .001));
      bottoms.add(a.dy);
    }
    expect(bottoms[0], closeTo(bottoms[1], .001));
    expect(bottoms[2], closeTo(bottoms[1], .001));
    await tester.binding.setSurfaceSize(null);
  });
  testWidgets(
      'Styled tile keeps focus across async rebuild and invokes OK once',
      (tester) async {
    final node = FocusNode();
    var pressed = 0;
    Widget page(bool selected) => MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 120,
                height: 42,
                child: TvTile(
                    focusNode: node,
                    autofocus: true,
                    selected: selected,
                    focusColor: UiStyle.accent,
                    selectedColor: UiStyle.selected,
                    onPressed: () => pressed++,
                    child: const Text('电影')))));
    await tester.pumpWidget(page(false));
    await tester.pumpAndSettle();
    expect(node.hasFocus, isTrue);
    await tester.pumpWidget(page(true));
    await tester.pumpAndSettle();
    expect(node.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(pressed, 1);
    await tester.pumpWidget(const SizedBox());
    node.dispose();
  });
  test(
      'Existing watched completion hides wanted after reload, discovery alone retains it',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    const movie = ContentItem(
        id: 'tmdb:movie:1',
        isTv: false,
        title: 'Film',
        overview: '',
        date: '2026',
        providerIds: {'tmdb': '1'});
    final watch = MovieWatchStateStore(prefs);
    final list = WatchlistStore(prefs, watch);
    await list.toggle('p', movie);
    await list.checked(movie, available: true);
    expect(list.wanted('p', movie), isTrue);
    expect(list.items('p'), hasLength(1));
    await watch.record(
        profileId: 'p',
        item: movie,
        positionMs: 950000,
        durationMs: 1000000,
        resourceId: 'r');
    expect(list.items('p'), isEmpty);
    list.dispose();
    watch.dispose();
    final restoredWatch = MovieWatchStateStore(prefs),
        restored = WatchlistStore(prefs, restoredWatch);
    expect(restored.wanted('p', movie), isFalse);
    expect(restored.items('p'), isEmpty);
    restored.dispose();
    restoredWatch.dispose();
  });
  testWidgets(
      'CoverFlow OK/Back restores selected source and async append keeps focus',
      (tester) async {
    final grid = GlobalKey<ContentGridState>();
    var items = [
      for (var i = 0; i < 3; i++)
        ContentItem(
            id: 'p$i',
            isTv: false,
            title: 'Poster $i',
            overview: '',
            date: '2026')
    ];
    late StateSetter update;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) =>
                Scaffold(body: StatefulBuilder(builder: (ctx, set) {
                  update = set;
                  return ContentGrid(
                      key: grid,
                      items: items,
                      artwork: (_) => const ColoredBox(color: Colors.blue),
                      onOpen: (item) async {
                        await Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                                builder: (_) => Scaffold(
                                    body: TextButton(
                                        autofocus: true,
                                        onPressed: () => Navigator.pop(context),
                                        child: Text('Close ${item.title}')))));
                      });
                })))));
    grid.currentState!.focusContent();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    final label = FocusManager.instance.primaryFocus!.debugLabel;
    update(() => items = [
          ...items,
          const ContentItem(
              id: 'new', isTv: false, title: 'New', overview: '', date: '2026')
        ]);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, label);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Close Poster 1'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, label);
    expect(tester.takeException(), isNull);
  });
}
