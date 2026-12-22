import 'package:flauncher/widgets/open_source_page.dart';
import 'package:flauncher/playback/frozen_movie_sources.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/providers/bilibili_recommendations.dart';
import 'package:flauncher/providers/discovery_hub.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/providers/settings_service.dart';
import 'package:flauncher/widgets/home_settings.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'discovery_service_test.dart' show FakeDiscoveryApi, MemoryDiscoveryStorage;

void main() {
  late SharedPreferences preferences;
  Future<void> open(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    FrozenMovieSources.panSou.load(preferences);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('ltv/playback'), (call) async => null);
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<SharedPreferences>.value(value: preferences),
          ChangeNotifierProvider(create: (_) => Personalization(preferences)),
          ChangeNotifierProvider(create: (_) => MovieWatchStateStore(preferences)),
          ChangeNotifierProvider(create: (c) => PlaybackController(preferences, c.read<MovieWatchStateStore>())),
          ChangeNotifierProvider(create: (_) => DiscoveryHub(preferences)),
          ChangeNotifierProvider(create: (_) => SettingsService(preferences)),
          ChangeNotifierProvider(create: (_) => DiscoveryService(api: FakeDiscoveryApi(), storage: MemoryDiscoveryStorage())),
          ChangeNotifierProvider(create: (_) => BilibiliRecommendations(observe: false)),
        ],
        child: const MaterialApp(
            locale: Locale('zh'),
            supportedLocales: [Locale('zh'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: HomeSettings())));
    await tester.pumpAndSettle();
  }

  testWidgets('six groups fit the TV screen and the first holds every login', (tester) async {
    await open(tester);
    for (final title in ['账号与服务', '播放与搜索', '首页内容', '应用', '界面与语言', '系统', '返回']) {
      expect(tester.getRect(find.text(title)).bottom, lessThan(540), reason: title);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('夸克网盘'), findsOneWidget);
    expect(find.text('TMDB 影视资料'), findsOneWidget);
    expect(find.text('Cloudflare 加速'), findsOneWidget);
    expect(find.text('可选，不配置也能正常使用'), findsOneWidget);
    expect(find.text('未配置'), findsNWidgets(3));
    expect(find.text('PanSou 搜索服务器'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the B站 switch shows its new state and hides its own options', (tester) async {
    await open(tester);
    await tester.tap(find.text('首页内容'));
    await tester.pumpAndSettle();
    expect(find.text('B站显示哪些内容'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(DiscoveryHub.bilibiliVisibleIn(preferences), false);
    expect(find.text('B站显示哪些内容'), findsNothing);
    expect(find.text('已关闭'), findsOneWidget);
    final toggle = tester.widget<TvTile>(find.byKey(const ValueKey('home-setting-0')).last);
    toggle.onPressed();
    await tester.pumpAndSettle();
    expect(DiscoveryHub.bilibiliVisibleIn(preferences), true);
    expect(tester.takeException(), isNull);
  });

  testWidgets('every other group opens without an error', (tester) async {
    await open(tester);
    for (final (title, row) in [
      ('播放与搜索', '画质与播放器'),
      ('应用', '编辑常用应用'),
      ('界面与语言', '按键音'),
      ('系统', 'HOME 键与默认桌面')
    ]) {
      await tester.tap(find.text(title).first);
      await tester.pumpAndSettle();
      expect(find.text(row), findsOneWidget, reason: title);
      expect(tester.takeException(), isNull, reason: title);
      await tester.tap(find.text('返回').last);
      await tester.pumpAndSettle();
    }
  });
  testWidgets('the licence texts open and scroll with the remote', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: OpenSourcePage()));
    expect(find.textContaining('NO WARRANTY'), findsOneWidget);
    await tester.tap(find.text('GPL-3.0 text'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(find.textContaining('GNU GENERAL PUBLIC LICENSE'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(find.textContaining('GNU GENERAL PUBLIC LICENSE'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('GPL-3.0 text'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
