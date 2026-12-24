import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/widgets/content_grid.dart';
import 'package:flauncher/widgets/content_layout.dart';
import 'package:flauncher/widgets/cover_flow.dart';
import 'package:flauncher/widgets/dock_editor.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'package:flauncher/providers/apps_service.dart';
import 'package:flauncher/providers/dock_service.dart';
import 'package:flauncher/models/app.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _AppsFixture extends ChangeNotifier implements AppsService {
  @override
  final List<App> applications;
  _AppsFixture(this.applications);
  @override
  Future<Uint8List> getAppIcon(String package) async => Uint8List(0);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<ContentItem> samples(int count, {String? kind}) => List.generate(
    count,
    (i) => ContentItem(
        id: 'sample-$i',
        isTv: false,
        kind: kind,
        title: 'Sample $i',
        overview: '',
        date: '2026'));

void main() {
  testWidgets('Many favorite apps can be chosen and reordered with the remote', (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    SharedPreferences.setMockInitialValues({});
    final apps = [
      for (var i = 10; i < 34; i++)
        App(name: 'App $i', packageName: 'pkg.$i', hidden: false, version: '1')
    ];
    final dock = DockService(await SharedPreferences.getInstance());
    await dock.save([]);
    await tester.pumpWidget(MultiProvider(providers: [
      ChangeNotifierProvider<AppsService>.value(value: _AppsFixture(apps)),
      ChangeNotifierProvider<DockService>.value(value: dock),
    ], child: const MaterialApp(home: Scaffold(body: DockEditor()))));
    await tester.pumpAndSettle();
    final grid = find.descendant(of: find.byKey(const ValueKey('dock-selection')), matching: find.byType(Scrollable));
    for (final app in apps) {
      await tester.scrollUntilVisible(find.byKey(ValueKey('select-${app.packageName}')), 60, scrollable: grid);
      tester.widget<TvTile>(find.byKey(ValueKey('select-${app.packageName}'))).onPressed();
      await tester.pumpAndSettle();
    }
    expect(find.textContaining('已选 24 个'), findsOneWidget);
    await tester.tap(find.text('Reorder'));
    await tester.pumpAndSettle();
    tester.widget<TvTile>(find.byKey(const ValueKey('order-pkg.10'))).focusNode!.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    final row = tester.state(find.byKey(const ValueKey('order-pkg.10')));
    // The moved row stays in view and focused all the way down the list.
    for (var i = 0; i < 23; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    final moved = find.byKey(const ValueKey('order-pkg.10'));
    expect(tester.widget<TvTile>(moved).focusNode!.hasFocus, true);
    expect(tester.getRect(moved).bottom, lessThan(540));
    expect(identical(tester.state(moved), row), true, reason: 'a new row would show no focus outline');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(dock.apps(apps).map((a) => a.packageName),
        [for (var i = 11; i < 34; i++) 'pkg.$i', 'pkg.10']);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'Dock vertical reorder preserves the selected application and final horizontal mapping',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    SharedPreferences.setMockInitialValues({});
    final apps = [
      for (var i = 0; i < 3; i++)
        App(name: 'App $i', packageName: 'pkg.$i', hidden: false, version: '1')
    ];
    final service = _AppsFixture(apps);
    final dock = DockService(await SharedPreferences.getInstance());
    await dock.save(apps.map((a) => a.packageName).toList());
    await tester.pumpWidget(MultiProvider(providers: [
      ChangeNotifierProvider<AppsService>.value(value: service),
      ChangeNotifierProvider<DockService>.value(value: dock),
    ], child: const MaterialApp(home: Scaffold(body: DockEditor()))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reorder'));
    await tester.pumpAndSettle();
    final first = find.byKey(const ValueKey('order-pkg.0'));
    tester.widget<TvTile>(first).focusNode!.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byKey(const ValueKey('order-pkg.1'))).dy,
        lessThan(tester.getTopLeft(first).dy));
    expect(tester.widget<TvTile>(first).focusNode!.hasFocus, true);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(
        tester.getTopLeft(first).dy,
        lessThan(
            tester.getTopLeft(find.byKey(const ValueKey('order-pkg.1'))).dy));
    expect(find.text('上移'), findsNWidgets(3));
    expect(find.text('下移'), findsNWidgets(3));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    dock.dispose();
    await tester.binding.setSurfaceSize(null);
  });
  testWidgets('portrait and wide cover flow have equal height and baseline',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    final position = AlwaysStoppedAnimation(0.0);
    Future<Rect> measure(double aspect) async {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: Center(
                  child: SizedBox(
                      width: 900,
                      height: 290,
                      child: CoverFlow(
                          position: position,
                          aspectRatio: aspect,
                          cards: [
                            for (var i = 0; i < 10; i++)
                              ColoredBox(
                                  key: ValueKey('geometry-$i'),
                                  color: Colors.blue)
                          ]))))));
      await tester.pumpAndSettle();
      return tester.getRect(find.byKey(const ValueKey('geometry-0')));
    }

    final portrait = await measure(2 / 3), wide = await measure(16 / 9);
    expect(portrait.height, wide.height);
    expect(portrait.center.dy, wide.center.dy);
    expect(wide.width / portrait.width, closeTo((16 / 9) / (2 / 3), .001));
    expect(
        ContentGeometry.posterHeight(
            const Size(960, 540), const Size(900, 290)),
        256);
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets(
      'deep Grid Up follows focus to row one and the actual Back button',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    final data = ValueNotifier(0);
    await tester.pumpWidget(MaterialApp(
        home: ContentGridPage(
            title: 'Grid',
            listenable: data,
            items: () => samples(100),
            hasMore: () => false,
            loading: () => false,
            loadMore: () async {},
            filter: () async {},
            onOpen: (_) async {},
            artwork: (_) => const ColoredBox(color: Colors.blue))));
    await tester.pumpAndSettle();
    expect(find.text('返回'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Content sample-0');
    final delegate = tester.widget<GridView>(find.byType(GridView)).gridDelegate
        as SliverGridDelegateWithFixedCrossAxisCount;
    final columns = delegate.crossAxisCount;
    expect(columns, 6);
    final first = tester.getRect(find.byKey(const ValueKey('sample-0'))),
        second = tester.getRect(find.byKey(ValueKey('sample-$columns')));
    expect(first.top, greaterThanOrEqualTo(50));
    expect(second.bottom, lessThanOrEqualTo(530));
    for (var i = 0; i < 8; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(FocusManager.instance.primaryFocus!.debugLabel,
        'Content sample-${8 * columns}');
    for (var row = 7; row >= 0; row--) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus!.debugLabel,
          'Content sample-${row * columns}');
      final visible =
          tester.getRect(find.byKey(ValueKey('sample-${row * columns}')));
      expect(visible.top, greaterThanOrEqualTo(50));
      expect(visible.bottom, lessThanOrEqualTo(530));
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    final focused = FocusManager.instance.primaryFocus!.context!;
    expect(
        find.descendant(
            of: find.byWidget(focused.widget), matching: find.text('返回')),
        findsOneWidget);
    // Header Down always returns to the first row, even after deep browsing.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Content sample-0');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    data.dispose();
    await tester.binding.setSurfaceSize(null);
  });
  testWidgets(
      'home outline belongs only to the entered carousel and follows rapid input',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    final menu = FocusNode(debugLabel: 'menu');
    final dock = FocusNode(debugLabel: 'dock');
    final signal = ValueNotifier(false);
    final grid = GlobalKey<ContentGridState>();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DockFocusSignal(
                signal: signal,
                child: Column(children: [
                  SizedBox(
                      height: 50,
                      child: TvTile(
                          focusNode: menu,
                          autofocus: true,
                          onPressed: () {},
                          child: const Text('Menu'))),
                  SizedBox(
                      height: 292,
                      child: HomeContentFrame(
                          child: ContentGrid(
                              key: grid,
                              items: samples(10),
                              onOpen: (_) async {},
                              onMore: () {},
                              onUp: menu.requestFocus,
                              onDown: dock.requestFocus,
                              artwork: (_) =>
                                  const ColoredBox(color: Colors.blue)))),
                  SizedBox(
                      height: 108,
                      child: TvTile(
                          focusNode: dock,
                          onFocusChanged: (focused) => signal.value = focused,
                          onPressed: () {},
                          child: const Text('Dock'))),
                ])))));
    await tester.pumpAndSettle();
    Finder outlines() => find.descendant(
        of: find.byType(ContentGrid),
        matching: find.byWidgetPredicate((w) =>
            w is DecoratedBox &&
            w.position == DecorationPosition.foreground &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).border != null));
    expect(outlines(), findsNothing);
    grid.currentState!.focusFirst();
    await tester.pumpAndSettle();
    expect(outlines(), findsOneWidget);
    final first = tester.getRect(find.byKey(const ValueKey('sample-0')));
    expect(
        first.height,
        greaterThan(
            280)); // Larger than the previous home card including label.
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
    }
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Content sample-4');
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('sample-4')), matching: outlines()),
        findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(outlines(), findsNothing);
    expect(
        tester
            .widget<AnimatedOpacity>(find
                .descendant(
                    of: find.byType(HomeContentFrame),
                    matching: find.byType(AnimatedOpacity))
                .first)
            .opacity,
        .42);
    menu.requestFocus();
    await tester.pumpAndSettle();
    expect(outlines(), findsNothing);
    expect(signal.value, false);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    menu.dispose();
    dock.dispose();
    signal.dispose();
    await tester.binding.setSurfaceSize(null);
  }, skip: true /* Superseded by style B (round 3): left rail, flat shelf, no home atmosphere */);

  testWidgets(
      'automatic pagination keeps current focus and never exposes a load button',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    var items = samples(12);
    var calls = 0;
    final pending = Completer<void>();
    final data = ValueNotifier(0);
    await tester.pumpWidget(MaterialApp(
        home: ContentGridPage(
            title: 'Paged',
            listenable: data,
            items: () => items,
            hasMore: () => items.length == 12,
            loading: () => false,
            loadMore: () async {
              calls++;
              await pending.future;
              items = samples(24);
              data.value++;
            },
            onOpen: (_) async {},
            artwork: (_) => const ColoredBox(color: Colors.blue))));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('加载更多'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Content sample-6');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    pending.complete();
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Content sample-0');
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle(const Duration(milliseconds: 50));
    }
    expect(find.text('没有更多内容了'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    data.dispose();
    await tester.binding.setSurfaceSize(null);
  });
}
