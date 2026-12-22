import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/widgets/content_grid.dart';

ContentItem item(String id) =>
    ContentItem(id: id, isTv: false, title: '标题$id', overview: '', date: '2026');

void main() {
  testWidgets('loading a page leaves the cards already shown alone', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    var drawn = 0;
    Widget artwork(ContentItem i) => Builder(builder: (_) {
          drawn++;
          return const SizedBox();
        });
    Future<void> show(List<ContentItem> items, {bool loading = false}) =>
        tester.pumpWidget(MaterialApp(
            home: Scaffold(
                body: ContentGrid(
                    items: items,
                    fullScreen: true,
                    loading: loading,
                    artwork: artwork,
                    onOpen: (_) async {}))));
    final first = [for (var i = 0; i < 30; i++) item('$i')];
    await show(first);
    final before = drawn;
    expect(before, greaterThan(0));
    await show(first, loading: true);
    await show([...first, for (var i = 30; i < 50; i++) item('$i')]);
    expect(drawn, before);
    await show([item('new'), ...first.skip(1)]);
    expect(drawn, before + 1);
  });
}
