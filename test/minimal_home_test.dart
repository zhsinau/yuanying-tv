import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'dart:ffi' show DynamicLibrary;
import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flauncher/database.dart';
import 'package:flauncher/flauncher_channel.dart';
import 'package:flauncher/l10n/app_localizations.dart';
import 'package:flauncher/providers/apps_service.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/providers/discovery_hub.dart';
import 'package:flauncher/providers/bilibili_recommendations.dart';
import 'package:flauncher/providers/dock_service.dart';
import 'package:flauncher/providers/poster_cache.dart';
import 'package:flauncher/models/discovery_media.dart';
import 'package:flauncher/widgets/minimal_home.dart';
import 'package:flauncher/widgets/apps_browser.dart';
import 'package:flauncher/widgets/discovery_widgets.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'package:flauncher/widgets/content_connections.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/open.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:transparent_image/transparent_image.dart';
import 'discovery_service_test.dart'
    show FakeDiscoveryApi, MemoryDiscoveryStorage, FakePagedDiscoveryApi;

class _HomeChannel extends FLauncherChannel {
  final launches = <String>[];
  @override
  Future<List<Map<dynamic, dynamic>>> getApplications() async => [
        {
          'packageName': 'com.google.android.youtube.tv',
          'name': 'YouTube',
          'version': '1',
          'sideloaded': false
        },
        {
          'packageName': 'com.example.mobile',
          'name': '普通应用',
          'version': '1',
          'sideloaded': true
        },
        {
          'packageName': 'com.example.hidden',
          'name': '隐藏应用',
          'version': '1',
          'sideloaded': true
        },
      ];
  @override
  void addAppsChangedListener(void Function(Map<String, dynamic>) listener) {}
  @override
  Future<Uint8List> getApplicationIcon(String packageName) async =>
      Uint8List.fromList(kTransparentImage);
  @override
  Future<Uint8List> getApplicationBanner(String packageName) async =>
      Uint8List(0);
  @override
  Future<void> launchApp(String packageName) async {
    launches.add(packageName);
  }
}

class _FixtureApi implements DiscoveryApi {
  final List<ContentItem> items;
  _FixtureApi(this.items);
  @override
  Future<List<ContentItem>> fetch(
          DiscoveryCategory category, String token) async =>
      items;
}

class _PreviewPathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationCachePath() async =>
      Directory('../artwork-preview-cache').absolute.path;
}

void main() {
  late SharedPreferences preferences;
  TestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows)
    open.overrideFor(
        OperatingSystem.windows,
        () => DynamicLibrary.open(
            Platform.environment['LTV_TEST_SQLITE_DLL'] ?? '${Directory.current.parent.path}/tools/sqlite/sqlite3.dll'));

  Future<
      (
        AppsService,
        FLauncherDatabase,
        DockService,
        DiscoveryService,
        _HomeChannel
      )> setup([DiscoveryApi? api]) async {
    SharedPreferences.setMockInitialValues({});
    final db = FLauncherDatabase.inMemory();
    final channel = _HomeChannel();
    final apps = AppsService(channel, db);
    await Future.doWhile(() async {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      return !apps.initialized;
    });
    await apps.hideApplication(apps.getApp('com.example.hidden')!);
    preferences = await SharedPreferences.getInstance();
    final dock = DockService(preferences);
    final discovery = DiscoveryService(
        api: api ?? (FakeDiscoveryApi()..count = 20),
        storage: MemoryDiscoveryStorage()..token = '');
    await discovery.initialize();
    return (apps, db, dock, discovery, channel);
  }

  Widget harness(AppsService apps, DockService dock, DiscoveryService discovery,
          {Widget? child,
          bool realFonts = false,
          BilibiliRecommendations? bili}) =>
      MultiProvider(
        providers: [
          Provider<SharedPreferences>.value(value:preferences),
          ChangeNotifierProvider(create:(_)=>Personalization(preferences)),
          ChangeNotifierProvider(create:(_)=>MovieWatchStateStore(preferences)),
          ChangeNotifierProvider(create:(context)=>PlaybackController(preferences,context.read<MovieWatchStateStore>())),
          ChangeNotifierProvider.value(value: apps),
          ChangeNotifierProvider.value(value: dock),
          ChangeNotifierProvider.value(value: discovery),
          ChangeNotifierProvider(create: (_) => DiscoveryHub(preferences)),
          ChangeNotifierProvider(
              create: (_) => bili ?? BilibiliRecommendations(observe: false))
        ],
        child: RepaintBoundary(
            key: const ValueKey('home-capture'),
            child: MaterialApp(
                locale: const Locale('zh'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                theme: ThemeData(
                    brightness: Brightness.dark,
                    useMaterial3: true,
                    fontFamily: realFonts ? 'Preview Chinese' : null),
                home: child ?? const MinimalHome())),
      );

  Future<void> editDock(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('home-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('home-setting-1')));
    await tester.pumpAndSettle();
  }

  testWidgets('HOME consumes explicit intent, pops detail and selects actual root home without rebuilding',(tester)async {
    tester.view.physicalSize=const Size(960,540);tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
    var pending=false;
    const channel=MethodChannel('me.efesser.flauncher/method');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,(call)async {
      if(call.method=='consumeHomeNavigation'){final value=pending;pending=false;return value;}
      return null;
    });
    addTearDown(()=>tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,null));
    final (apps,db,dock,discovery,_)= (await tester.runAsync(()=>setup().timeout(const Duration(seconds:5))))!;
    await tester.pumpWidget(harness(apps,dock,discovery));await tester.pumpAndSettle();
    debugPrint('HOME test root ready');
    final state=tester.state(find.byType(MinimalHome));
    tester.widget<RailTile>(find.byKey(const ValueKey('page-1'))).onPressed();await tester.pumpAndSettle();
    final navigator=tester.state<NavigatorState>(find.byType(Navigator).first);
    unawaited(navigator.push(MaterialPageRoute<void>(builder:(_)=>const Scaffold(body:Text('详情测试页')))));
    await tester.pumpAndSettle();debugPrint('HOME test detail ready');pending=true;
    unawaited(tester.binding.defaultBinaryMessenger.handlePlatformMessage('me.efesser.flauncher/method',const StandardMethodCodec().encodeMethodCall(const MethodCall('homeNavigation')),(_){ }));
    await tester.pumpAndSettle();
    debugPrint('HOME test message handled');
    expect(find.text('详情测试页'),findsNothing);
    expect(tester.widget<RailTile>(find.byKey(const ValueKey('page-0'))).selected,true);
    expect(identical(state,tester.state(find.byType(MinimalHome))),true);
    await tester.pumpWidget(const SizedBox());apps.dispose();discovery.dispose();await tester.runAsync(db.close);
  });

  testWidgets('B站 can be turned off: its page closes, leaves the rail and is skipped by Down',(tester) async {
    tester.view.physicalSize=const Size(960,540);tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
    final (apps,db,dock,discovery,_)= (await tester.runAsync(()=>setup().timeout(const Duration(seconds:5))))!;
    await tester.pumpWidget(harness(apps,dock,discovery));await tester.pumpAndSettle();
    expect(find.text('新闻'),findsNothing);
    RailTile rail(int i)=>tester.widget<RailTile>(find.byKey(ValueKey('page-$i')));
    rail(4).onPressed();await tester.pumpAndSettle();
    expect(rail(4).selected,true);
    final hub=tester.element(find.byType(MinimalHome)).read<DiscoveryHub>();
    await hub.showBilibili(false);await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('page-4')),findsNothing);
    expect(rail(0).selected,true);
    rail(3).focusNode!.requestFocus();await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);await tester.pumpAndSettle();
    expect(rail(6).focusNode!.hasFocus,true);
    expect(DiscoveryHub.bilibiliVisibleIn(preferences),false);
    await hub.showBilibili(true);await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('page-4')),findsOneWidget);
    await tester.pumpWidget(const SizedBox());apps.dispose();discovery.dispose();await tester.runAsync(db.close);
  });

  testWidgets(
      'TMDB load-more restores focus onto the first newly appended poster',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final (apps, db, dock, discovery, _) =
        (await tester.runAsync(() => setup(FakePagedDiscoveryApi())))!;
    await tester.runAsync(() => discovery.setCredential('test'));
    await tester.pumpWidget(harness(apps, dock, discovery));
    await tester.pumpAndSettle();
    tester
        .widget<TvTile>(find.byKey(const ValueKey('test:1')))
        .focusNode!
        .requestFocus();
    await tester.pumpAndSettle();
    for (var index = 0; index < 20; index++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
    }
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'More TMDB content');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Poster page:2');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      apps.dispose();
      dock.dispose();
      discovery.dispose();
      await db.close();
    });
  });

  testWidgets('More lists both app types and Back restores focus to More',
      (tester) async {
    final state = await tester.runAsync(setup);
    final (apps, db, dock, discovery, _) = state!;
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(harness(apps, dock, discovery));
    await tester.pumpAndSettle();
    expect(find.text('普通应用'), findsNothing);
    await tester.tap(find.text('更多'));
    await tester.pumpAndSettle();
    expect(find.byType(AppsBrowser), findsOneWidget);
    expect(find.text('YouTube'), findsNWidgets(2));
    expect(find.text('普通应用'), findsOneWidget);
    expect(find.text('隐藏应用'), findsNothing);
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(find.byType(AppsBrowser), findsNothing);
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'More apps');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      apps.dispose();
      dock.dispose();
      discovery.dispose();
      await db.close();
    });
  });

  testWidgets(
      'Dock selection saves across reload and cancellation changes nothing',
      (tester) async {
    final state = await tester.runAsync(setup);
    final (apps, db, dock, discovery, _) = state!;
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(harness(apps, dock, discovery));
    await tester.pumpAndSettle();
    if (find.byKey(const ValueKey('home-setting-1')).evaluate().isNotEmpty) {
      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
    }
    await editDock(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text('普通应用'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(dock.apps(apps.applications).map((app) => app.packageName),
        ['com.google.android.youtube.tv', 'com.example.mobile']);
    final reloaded = DockService(await SharedPreferences.getInstance());
    expect(reloaded.apps(apps.applications).length, 2);
    reloaded.dispose();
    if (find.byKey(const ValueKey('home-setting-1')).evaluate().isNotEmpty) {
      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
    }
    await editDock(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text('普通应用').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(dock.apps(apps.applications).length, 2);
    if (find.byKey(const ValueKey('home-setting-1')).evaluate().isNotEmpty) {
      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
    }
    await editDock(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text('调整顺序'));
    await tester.pumpAndSettle();
    final orderTile =
        find.byKey(const ValueKey('order-com.google.android.youtube.tv'));
    final orderFocus = tester.widget<Focus>(
        find.descendant(of: orderTile, matching: find.byType(Focus)).first);
    orderFocus.focusNode!.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(dock.apps(apps.applications).map((app) => app.packageName),
        ['com.example.mobile', 'com.google.android.youtube.tv']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      apps.dispose();
      dock.dispose();
      discovery.dispose();
      await db.close();
    });
  });

  testWidgets(
      'Home and details fit 960x540 and a focused poster scales without overflow',
      (tester) async {
    final state = await tester.runAsync(setup);
    final (apps, db, dock, discovery, _) = state!;
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() => discovery.setCredential('test-token'));
    await tester.pumpWidget(harness(apps, dock, discovery));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(
        FocusManager.instance.primaryFocus!.debugLabel, startsWith('Poster '));
    for (var index = 0; index < 12; index++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(
          FocusManager.instance.primaryFocus!.debugLabel, startsWith('Poster '),
          reason: 'All offscreen posters must be reachable by remote');
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('TMDB 影视资料 · 不代表可播放片源'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('home-capture')));
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('../home-layout-960.png')
          .writeAsBytes(data!.buffer.asUint8List());
      image.dispose();
    });
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      apps.dispose();
      dock.dispose();
      discovery.dispose();
      await db.close();
    });
  });

  testWidgets(
      'separate pages share Dock and preserve publisher order and focused movie',
      (tester) async {
    final state = await tester.runAsync(setup);
    final (apps, db, dock, discovery, _) = state!;
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() => discovery.setCredential('test'));
    final bili = BilibiliRecommendations(observe: false)
      ..status = 'ready'
      ..channels = [
        PublishedChannel(
            '1',
            '推荐',
            List.generate(
                10,
                (i) => PublishedProgram(
                    id: '$i',
                    title: '推荐 $i',
                    packageName: 'com.xiaodianshi.tv.yst',
                    intentUri: 'bilibili://$i')))
      ];
    await tester.pumpWidget(harness(apps, dock, discovery, bili: bili));
    await tester.pumpAndSettle();
    expect(find.text('推荐 0'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('page-1')));
    await tester.pumpAndSettle();
    expect(find.byType(PosterImage), findsNothing);
    final tab =
        tester.widget<TvTile>(find.byKey(const ValueKey('page-1'))).focusNode!;
    tab.requestFocus();
    await tester.pumpAndSettle();
    final tvSettings = tester
        .widgetList<TvTile>(find.byType(TvTile))
        .firstWhere(
            (tile) => tile.focusNode?.debugLabel == 'TV system settings')
        .focusNode!;
    tvSettings.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Provider settings');
    tab.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel,
        'Column recommendations');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Bilibili 0');
    for (var i = 0; i < 6; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
    }
    final lastBili = FocusManager.instance.primaryFocus!.debugLabel;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'First Dock app');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, lastBili);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'TMDB page');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(
        FocusManager.instance.primaryFocus!.debugLabel, startsWith('Poster '));
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
    }
    final lastMovie = FocusManager.instance.primaryFocus!.debugLabel;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('在影视中搜索'), findsOneWidget);
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, lastMovie);
    expect(find.text('编辑 Dock'), findsNothing);
    expect(find.text('常用应用'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      apps.dispose();
      dock.dispose();
      discovery.dispose();
      await db.close();
    });
  });

  testWidgets(
      'every filter switches on focus and Down reaches its posters without OK',
      (tester) async {
    final state = await tester.runAsync(setup);
    final (apps, db, dock, discovery, _) = state!;
    await tester.runAsync(() => discovery.setCredential('test'));
    await tester.pumpWidget(harness(apps, dock, discovery));
    await tester.pumpAndSettle();
    final first = tester
        .widget<TvTile>(find.byKey(const ValueKey('filter-0')))
        .focusNode!;
    first.requestFocus();
    await tester.pumpAndSettle();
    var previousIndex = 0;
    for (final index in [0, 1, 2, 3, 2, 1, 0]) {
      final tab = tester
          .widget<TvTile>(find.byKey(ValueKey('filter-$index')))
          .focusNode!;
      if (index != previousIndex) {
        await tester.sendKeyEvent(index > previousIndex
            ? LogicalKeyboardKey.arrowRight
            : LogicalKeyboardKey.arrowLeft);
      }
      previousIndex = index;
      await tester.pumpAndSettle();
      expect(discovery.category.index, index);
      expect(FocusManager.instance.primaryFocus, tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus!.debugLabel,
          'Poster test:${index * 100 + 1}');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, tab);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      apps.dispose();
      dock.dispose();
      discovery.dispose();
      await db.close();
    });
  });

  testWidgets(
      'Down while category loads enters posters after arrival and can be cancelled',
      (tester) async {
    final api = FakeDiscoveryApi()..count = 20;
    final state = await tester.runAsync(() => setup(api));
    final (apps, db, dock, discovery, _) = state!;
    await tester.runAsync(() => discovery.setCredential('test'));
    final pending = Completer<List<ContentItem>>();
    api.pending[DiscoveryCategory.topRated] = pending;
    await tester.pumpWidget(harness(apps, dock, discovery));
    await tester.pumpAndSettle();
    tester
        .widget<TvTile>(find.byKey(const ValueKey('filter-1')))
        .focusNode!
        .requestFocus();
    await tester.pump();
    await tester.pump();
    expect(discovery.loading, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(
        FocusManager.instance.primaryFocus!.debugLabel, 'Discovery filter 1');
    pending.complete([
      const ContentItem(
          id: 'delayed', isTv: false, title: '载入完成', overview: '', date: '')
    ]);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Poster delayed');
    final cancelled = Completer<List<ContentItem>>();
    api.pending[DiscoveryCategory.nowPlaying] = cancelled;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'TMDB page');
    cancelled.complete([
      const ContentItem(
          id: 'cancelled', isTv: false, title: '完成', overview: '', date: '')
    ]);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'TMDB page');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      apps.dispose();
      dock.dispose();
      discovery.dispose();
      await db.close();
    });
  });

  testWidgets(
      'detail keeps search autofocus and Up reveals a focused scrollable synopsis',
      (tester) async {
    final state = await tester.runAsync(setup);
    final (apps, db, dock, discovery, _) = state!;
    final item = ContentItem(
        id: 'long',
        isTv: false,
        title: '长简介',
        overview: List.filled(100, '这是测试剧情简介，可以通过遥控器继续向下阅读。').join(),
        date: '2026');
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
        harness(apps, dock, discovery, child: MediaDetails(media: item)));
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Search in FongMi');
    final scroll = tester.widget<Scrollbar>(find.byType(Scrollbar));
    expect(scroll.thumbVisibility, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel,
        'Film details information');
    expect(tester.widget<Scrollbar>(find.byType(Scrollbar)).thumbVisibility,
        isTrue);
    final surface = tester.widget<AnimatedContainer>(
        find.byKey(const ValueKey('details-information-surface')));
    expect((surface.decoration as BoxDecoration).border,
        Border.all(color: Colors.white70, width: 2));
    final controller =
        tester.widget<Scrollbar>(find.byType(Scrollbar)).controller!;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Search in FongMi');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      apps.dispose();
      dock.dispose();
      discovery.dispose();
      await db.close();
    });
  });

  testWidgets(
      'TV connection dialog shows progress and actual denial even without system popup',
      (tester) async {
    final state = await tester.runAsync(setup);
    final (apps, db, dock, discovery, _) = state!;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final permission = Completer<String>();
    messenger.setMockMethodCallHandler(
        BilibiliRecommendations.channel,
        (call) async => call.method == 'requestPermission'
            ? permission.future
            : {
                'status': 'permission_required',
                'channels': [],
                'permissionGranted': false,
                'providerPresent': true,
                'sdk': 34
              });
    final bili = BilibiliRecommendations(observe: false);
    await bili.refresh();
    await tester.pumpWidget(harness(apps, dock, discovery,
        bili: bili, child: const ContentConnections()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('允许读取推荐'));
    await tester.pump();
    expect(find.text('正在检查…'), findsOneWidget);
    expect(find.textContaining('正在请求系统允许'), findsOneWidget);
    permission.complete('denied');
    await tester.pumpAndSettle();
    expect(find.textContaining('系统未授予读取权限'), findsOneWidget);
    expect(find.text('允许读取推荐'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    messenger.setMockMethodCallHandler(BilibiliRecommendations.channel, null);
    await tester.runAsync(() async {
      apps.dispose();
      dock.dispose();
      discovery.dispose();
      await db.close();
    });
  });

  testWidgets('real Chinese posters and detail metadata render at TV size',
      (tester) async {
    final data = await tester.runAsync(() async {
      final loader = FontLoader('Preview Chinese')
        ..addFont(File('C:/Windows/Fonts/msyh.ttc')
            .readAsBytes()
            .then((bytes) => ByteData.sublistView(bytes)));
      final icons = FontLoader('MaterialIcons')
        ..addFont(File(
                '../tools/flutter/bin/cache/artifacts/material_fonts/materialicons-regular.otf')
            .readAsBytes()
            .then((bytes) => ByteData.sublistView(bytes)));
      await loader.load();
      await icons.load();
      return jsonDecode(
          await File('../live-content-fixture.json').readAsString()) as Map;
    });
    final items = (data!['trending'] as List)
        .take(8)
        .map((item) => ContentItem.fromJson(Map<String, dynamic>.from(item)))
        .toList();
    final oldPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _PreviewPathProvider();
    await tester.runAsync(() async {
      for (final item in items) {
        await PosterCache.instance.load(item.poster!);
      }
    });
    final state = await tester.runAsync(() => setup(_FixtureApi(items)));
    final (apps, db, dock, discovery, _) = state!;
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() => discovery.setCredential('test'));
    await tester.pumpWidget(harness(apps, dock, discovery, realFonts: true));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)));
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byType(PosterImage), matching: find.byType(Image)),
        findsWidgets,
        reason:
            'Real poster bytes must render, not only app icons/placeholders');
    final node =
        tester.widget<TvTile>(find.byKey(ValueKey(items.first.key))).focusNode!;
    node.requestFocus();
    await tester.pumpAndSettle();
    Future<void> capture(String filename) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('home-capture')));
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('../$filename').writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }

    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)));
    await tester.pumpAndSettle();
    await capture('content-home-real-960.png');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(find.text('在影视中搜索'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await capture('content-details-real-960.png');
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      apps.dispose();
      dock.dispose();
      discovery.dispose();
      await db.close();
    });
    PathProviderPlatform.instance = oldPathProvider;
  },
      skip: !Platform.isWindows ||
          !File('../live-content-fixture.json').existsSync());
}
