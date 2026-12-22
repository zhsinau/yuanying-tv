import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/providers/discovery_hub.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/widgets/provider_discovery_page.dart';
import 'package:flauncher/widgets/content_grid.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'package:flutter/rendering.dart';
import 'content_feed_test.dart' show FakeFeed, MemoryFeedStorage;
import 'discovery_service_test.dart'
    show FakeDiscoveryApi, MemoryDiscoveryStorage;

class ObservedFeed extends FakeFeed {
  final pages=<int>[];FeedRequest? lastRequest;
  @override Future<FeedPage> fetch(FeedRequest request,int page) {
    pages.add(page);lastRequest=request;return super.fetch(request,page);
  }
}
void main() {
  testWidgets(
      'D-pad columns, paging, configuration and update date work at TV size',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = ObservedFeed();
    final douban = ContentFeed(api,
        storage: MemoryFeedStorage(),
        daily: true,
        clock: () => DateTime(2026, 10, 4));
    final hub = DiscoveryHub(prefs,
        douban: douban,
        bilibili: ContentFeed(FakeFeed(), storage: MemoryFeedStorage()));
    final discovery = DiscoveryService(
        api: FakeDiscoveryApi(), storage: MemoryDiscoveryStorage()..token = '');
    var dockFocuses = 0;
    final key = GlobalKey<ProviderDiscoveryPageState>();
    await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: hub),
          ChangeNotifierProvider.value(value: discovery),
        ],
        child: MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
                body: Padding(
                    padding: const EdgeInsets.all(30),
                    child: ProviderDiscoveryPage(
                        key: key,
                        provider: 'douban',
                        focusHeader: () {},
                        focusDock: () => dockFocuses++,
                        showSettings: () {}))))));
    await tester.pumpAndSettle();
    expect(find.text('数据更新：2026 年 10 月 4 日'), findsOneWidget);
    key.currentState!.focusNavigation();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(douban.request.column, 'movies');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Content first');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(dockFocuses, 1);
    tester.state<ContentGridState>(find.byType(ContentGrid)).focusMore();await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel,'Content more');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);await tester.pumpAndSettle();
    expect(api.pages,contains(2));
    await tester.binding.handlePopRoute();await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.view_list_outlined));
    await tester.pumpAndSettle();
    expect(find.text('栏目管理'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('＋  纪录片'), 100,
        scrollable: find
            .descendant(
                of: find.byType(Dialog), matching: find.byType(Scrollable))
            .first);
    await tester.tap(find.text('＋  纪录片'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(hub.columns('douban').any((column) => column.id == 'documentary'),
        true);
    tester.state<ContentGridState>(find.byType(ContentGrid)).focusMore();await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel,'Content more');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);await tester.pumpAndSettle();
    await tester.tap(find.text('筛选'));await tester.pumpAndSettle();
    expect(find.text('豆瓣内容筛选'),findsOneWidget);
    await tester.tap(find.text('8+'));await tester.pumpAndSettle();
    await tester.tap(find.text('应用'));await tester.pumpAndSettle();
    expect(api.lastRequest!.filters['score'],'8');expect(douban.request.filters['score'],isNull);
    await tester.binding.handlePopRoute();await tester.pumpAndSettle();
    tester.widget<TvTile>(find.byKey(const ValueKey('douban-column-documentary'))).focusNode!.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight); await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Provider control 刷新');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight); await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Provider control 栏目管理');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter); await tester.pumpAndSettle();
    expect(find.text('栏目管理'), findsOneWidget);
    Navigator.of(tester.element(find.text('栏目管理'))).pop(); await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    hub.dispose();
    discovery.dispose();
  });
}
