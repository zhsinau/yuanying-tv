import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'dart:ffi' show DynamicLibrary;
import 'dart:async';
import 'dart:io';
import 'package:flauncher/database.dart';
import 'package:flauncher/flauncher_channel.dart';
import 'package:flauncher/l10n/app_localizations.dart';
import 'package:flauncher/providers/apps_service.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/providers/discovery_hub.dart';
import 'package:flauncher/providers/local_metadata_index.dart';
import 'package:flauncher/widgets/metadata_search_page.dart';
import 'package:flauncher/providers/bilibili_recommendations.dart';
import 'package:flauncher/providers/dock_service.dart';
import 'package:flauncher/models/discovery_media.dart';
import 'package:flauncher/widgets/minimal_home.dart';
import 'package:flauncher/widgets/apps_browser.dart';
import 'package:flauncher/widgets/discovery_widgets.dart';
import 'package:flauncher/widgets/detail_information.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'package:flauncher/widgets/content_connections.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/open.dart';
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

void main() {
  late SharedPreferences preferences;
  TestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows)
    open.overrideFor(
        OperatingSystem.windows,
        () => DynamicLibrary.open(
            // Otherwise the one Windows finds on the PATH.
            Platform.environment['LTV_TEST_SQLITE_DLL'] ?? 'sqlite3.dll'));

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
          ChangeNotifierProvider(create:(_)=>LocalMetadataIndex()),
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

  testWidgets('Search in the rail opens the poster search over all kinds and Back returns to the rail',(tester) async {
    tester.view.physicalSize=const Size(960,540);tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
    final (apps,db,dock,discovery,_)= (await tester.runAsync(()=>setup().timeout(const Duration(seconds:5))))!;
    await tester.pumpWidget(harness(apps,dock,discovery));await tester.pumpAndSettle();
    RailTile rail(int i)=>tester.widget<RailTile>(find.byKey(ValueKey('page-$i')));
    rail(1).onPressed();await tester.pumpAndSettle();
    rail(5).focusNode!.requestFocus();await tester.pumpAndSettle();
    expect(find.byType(MetadataSearchPage),findsNothing);
    for(final key in [LogicalKeyboardKey.enter,LogicalKeyboardKey.arrowRight]) {
      await tester.sendKeyEvent(key);await tester.pumpAndSettle();
      expect(tester.widget<MetadataSearchPage>(find.byType(MetadataSearchPage)).type,'all');
      expect(find.text('全网搜'),findsNothing);
      await tester.binding.handlePopRoute();await tester.pumpAndSettle(); // letter keyboard
      await tester.binding.handlePopRoute();await tester.pumpAndSettle();
      expect(find.byType(MetadataSearchPage),findsNothing);
      expect(rail(5).focusNode!.hasFocus,true);
      expect(rail(1).selected,true);
    }
    await tester.pumpWidget(const SizedBox());apps.dispose();discovery.dispose();await tester.runAsync(db.close);
  });

  testWidgets('Another batch sits beside its heading and keeps the focus when pressed',(tester) async {
    tester.view.physicalSize=const Size(960,540);tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
    final (apps,db,dock,discovery,_)= (await tester.runAsync(()=>setup().timeout(const Duration(seconds:5))))!;
    await tester.pumpWidget(harness(apps,dock,discovery));await tester.pumpAndSettle();
    final button=find.ancestor(of:find.text('换一批'),matching:find.byType(TvTile));
    final heading=tester.getRect(find.text('今日推荐').last),place=tester.getRect(button);
    expect((heading.center.dy-place.center.dy).abs(),lessThan(4));
    expect(place.left-heading.right,inInclusiveRange(1,30));
    final node=tester.widget<TvTile>(button).focusNode!;
    node.requestFocus();await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);await tester.pump();expect(find.text('正在换…'),findsOneWidget);await tester.pump(const Duration(seconds:9));await tester.pumpAndSettle();
    expect(find.text('换一批'),findsOneWidget);
    expect(node.hasFocus,true);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);await tester.pumpAndSettle();
    expect(node.hasFocus,true);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);await tester.pumpAndSettle();
    expect(node.hasFocus,false);
    expect(tester.takeException(),isNull);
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

  testWidgets('every page fits a 960x540 screen', (tester) async {
    final state = await tester.runAsync(setup);
    final (apps, db, dock, discovery, _) = state!;
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(harness(apps, dock, discovery));
    await tester.pumpAndSettle();
    for (final page in [1, 2, 3, 4, 6, 0]) {
      tester.widget<RailTile>(find.byKey(ValueKey('page-$page'))).onPressed();
      await tester.pumpAndSettle();
      expect(tester.widget<RailTile>(find.byKey(ValueKey('page-$page'))).selected, true);
      expect(tester.takeException(), isNull, reason: 'page $page');
    }
    // Search opens its keyboard on top of the home screen.
    tester.widget<RailTile>(find.byKey(const ValueKey('page-5'))).onPressed();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'search');
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      apps.dispose();
      dock.dispose();
      discovery.dispose();
      await db.close();
    });
  });

  testWidgets('All apps lists both app types and Back returns focus to its tile',
      (tester) async {
    final state = await tester.runAsync(setup);
    final (apps, db, dock, discovery, _) = state!;
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(harness(apps, dock, discovery));
    await tester.pumpAndSettle();
    tester.widget<RailTile>(find.byKey(const ValueKey('page-6'))).onPressed();
    await tester.pumpAndSettle();
    expect(find.text('普通应用'), findsNothing);
    final all = tester.widget<TvTile>(
        find.ancestor(of: find.text('全部应用'), matching: find.byType(TvTile)));
    all.focusNode!.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(AppsBrowser), findsOneWidget);
    expect(find.descendant(of: find.byType(AppsBrowser), matching: find.text('YouTube')), findsOneWidget);
    expect(find.text('普通应用'), findsOneWidget);
    expect(find.text('隐藏应用'), findsNothing);
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(find.byType(AppsBrowser), findsNothing);
    expect(all.focusNode!.hasFocus, true);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      apps.dispose();
      dock.dispose();
      discovery.dispose();
      await db.close();
    });
  });

  testWidgets('favourite apps: choosing, cancelling and reordering are saved correctly',
      (tester) async {
    final state = await tester.runAsync(setup);
    final (apps, db, dock, discovery, _) = state!;
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(harness(apps, dock, discovery));
    await tester.pumpAndSettle();
    tester.widget<RailTile>(find.byKey(const ValueKey('page-6'))).onPressed();
    await tester.pumpAndSettle();
    List<String> favourites() =>
        dock.apps(apps.applications).map((app) => app.packageName).toList();
    Future<void> edit() async {
      await tester.tap(find.text('编辑常用'));
      await tester.pumpAndSettle();
    }
    Finder choice(String name) => find.descendant(
        of: find.byKey(const ValueKey('dock-selection')), matching: find.text(name));

    State tile(String name) => tester.state(
        find.ancestor(of: find.text(name), matching: find.byType(TvTile)));
    final more = tile('全部应用'), editTile = tile('编辑常用');
    await edit();
    await tester.tap(choice('普通应用'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    // Each tile keeps its own outline when the number of favourites changes.
    expect(tile('全部应用'), same(more));
    expect(tile('编辑常用'), same(editTile));
    expect(favourites(), ['com.google.android.youtube.tv', 'com.example.mobile']);
    final reloaded = DockService(await SharedPreferences.getInstance());
    expect(reloaded.apps(apps.applications).length, 2);
    reloaded.dispose();

    await edit();
    await tester.tap(choice('普通应用'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(favourites().length, 2);

    await edit();
    await tester.tap(find.text('调整顺序'));
    await tester.pumpAndSettle();
    tester
        .widget<TvTile>(find.byKey(const ValueKey('order-com.google.android.youtube.tv')))
        .focusNode!
        .requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(favourites(), ['com.example.mobile', 'com.google.android.youtube.tv']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      apps.dispose();
      dock.dispose();
      discovery.dispose();
      await db.close();
    });
  });

  testWidgets('film page: play has focus, Up opens a scrollable synopsis, feedback is reachable',
      (tester) async {
    final state = await tester.runAsync(setup);
    final (apps, db, dock, discovery, _) = state!;
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // The page keeps a progress ring turning while it looks for the film.
    Future<void> settle() async {
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    final item = ContentItem(
        id: 'long',
        isTv: false,
        title: '长简介',
        overview: List.filled(100, '这是测试剧情简介，可以通过遥控器继续向下阅读。').join(),
        date: '2026');
    await tester.pumpWidget(harness(apps, dock, discovery,
        child: MediaDetails(media: item, feedback: (_) async {})));
    await settle();
    String? focused() => FocusManager.instance.primaryFocus!.debugLabel;
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await settle();
    }

    expect(focused(), 'Details primary play');
    await press(LogicalKeyboardKey.arrowLeft);
    expect(focused(), 'Already watched');
    await press(LogicalKeyboardKey.arrowLeft);
    expect(focused(), 'Not interested');
    await press(LogicalKeyboardKey.arrowUp);
    expect(focused(), 'Film details information');
    final scroll = tester
        .widget<SingleChildScrollView>(find
            .descendant(of: find.byType(DetailInformation), matching: find.byType(SingleChildScrollView))
            .first)
        .controller!;
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    await press(LogicalKeyboardKey.arrowDown);
    expect(scroll.offset, greaterThan(0));
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await press(LogicalKeyboardKey.arrowDown);
    expect(focused(), 'Details primary play');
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
}
