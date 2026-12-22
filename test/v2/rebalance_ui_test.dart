import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/widgets/content_grid.dart';
import 'package:flauncher/widgets/ui_style.dart';

void main() {
  testWidgets(
      'expanded poster grid has stable purple focus outline and one Back pops legacy double-back route',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    final update = ValueNotifier(0);
    final nav = GlobalKey<NavigatorState>();
    final movie = ContentItem(
        id: 'poster', isTv: false, title: '测试电影', overview: '', date: '2026');
    await tester.pumpWidget(MaterialApp(
        navigatorKey: nav,
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => ContentGridPage(
                                title: '展开海报墙',
                                doubleBackToExit: true,
                                listenable: update,
                                items: () => [movie],
                                hasMore: () => false,
                                loading: () => false,
                                loadMore: () async {},
                                onOpen: (_) async {},
                                artwork: (_) =>
                                    const ColoredBox(color: Colors.blue)))),
                    child: const Text('打开'))))));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('poster'));
    final before = tester.getSize(card);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    final chrome = find.descendant(
        of: card,
        matching: find.byWidgetPredicate(
            (w) => w is Container && w.foregroundDecoration is BoxDecoration));
    final decoration =
        tester.widget<Container>(chrome).foregroundDecoration as BoxDecoration;
    final border = decoration.border as Border;
    expect(border.top.color, UiStyle.accent);
    expect(border.top.width, 2.0); // Style B focus outline (round 3).
    expect(tester.getSize(card), before);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('展开海报墙'), findsNothing);
    expect(find.text('打开'), findsOneWidget);
    expect(find.text('再次按返回，回到上级菜单'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    update.dispose();
    await tester.binding.setSurfaceSize(null);
  });
}
