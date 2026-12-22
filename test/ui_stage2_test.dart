import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/widgets/content_grid.dart';
import 'package:flauncher/widgets/grid_metadata_filter.dart';

ContentItem item(int n, {bool metadata = true}) => ContentItem(
    id: 'douban:$n',
    originatingProvider: 'douban',
    isTv: true,
    title: 'Poster $n',
    overview: '',
    date: metadata ? '2026' : '',
    genres: metadata ? ['剧情'] : [],
    countries: metadata ? ['中国大陆'] : [],
    providerIds: {'douban': '$n'},
    ratings: metadata ? [const ContentRating('douban', 8)] : []);
void main() {
  test(
      'Local filter preserves category membership, order and actual identities',
      () {
    final items = [item(1), item(2, metadata: false), item(3)];
    expect(
        filterGridItems(
            items, {'era': '2020年代', 'region': '中国大陆', 'score': '7'}),
        [items[0], items[2]]);
    expect(filterGridItems(items, {}), items);
    expect(gridFilterFields([item(2, metadata: false)]), isEmpty);
  });
  testWidgets(
      '6 by 2 visible posters, missing metadata has no dead filter, UP returns header',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final signal = ValueNotifier(0);
    await tester.pumpWidget(MaterialApp(
        home: ContentGridPage(
            title: 'Category',
            allowMetadataFilter: true,
            listenable: signal,
            items: () =>
                [for (var i = 0; i < 12; i++) item(i, metadata: false)],
            hasMore: () => false,
            loading: () => false,
            loadMore: () async {},
            onOpen: (_) async {},
            artwork: (_) => const ColoredBox(color: Colors.blue),
            subtitle: (_) => '2026')));
    await tester.pumpAndSettle();
    expect(find.text('筛选'), findsNothing);
    final first = tester.getRect(find.byKey(const ValueKey('douban:0')));
    final sixth = tester.getRect(find.byKey(const ValueKey('douban:5')));
    final last = tester.getRect(find.byKey(const ValueKey('douban:11')));
    expect(first.top, sixth.top);
    expect(last.bottom, lessThanOrEqualTo(1080));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    signal.dispose();
  });
  testWidgets(
      'Category filter cancel preserves items and applying cannot add another category',
      (tester) async {
    final signal = ValueNotifier(0);
    final rows = [item(1), item(2, metadata: false)];
    await tester.pumpWidget(MaterialApp(
        home: ContentGridPage(
            title: 'Category',
            allowMetadataFilter: true,
            listenable: signal,
            items: () => rows,
            hasMore: () => false,
            loading: () => false,
            loadMore: () async {},
            onOpen: (_) async {},
            artwork: (_) => const ColoredBox(color: Colors.blue))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('Poster 2'), findsOneWidget);
    await tester.tap(find.text('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('大陆'));
    await tester.pump();
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(find.text('Poster 1'), findsOneWidget);
    expect(find.text('Poster 2'), findsNothing);
    expect(find.text('Poster 3'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    signal.dispose();
  });
}
