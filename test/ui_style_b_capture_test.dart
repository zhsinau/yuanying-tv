// Style B screenshots of the real home shell (offline, Windows only).
// Writes PNGs to the folder in LTV_CAPTURE_DIR (default ui-previews/styleB).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flauncher/database.dart';
import 'package:flauncher/flauncher_channel.dart';
import 'package:flauncher/l10n/app_localizations.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/models/discovery_media.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/providers/apps_service.dart';
import 'package:flauncher/providers/bilibili_recommendations.dart';
import 'package:flauncher/providers/discovery_hub.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/providers/dock_service.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/widgets/minimal_home.dart';
import 'package:flauncher/widgets/ui_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transparent_image/transparent_image.dart';

import 'discovery_service_test.dart' show MemoryDiscoveryStorage;

const _titles = ['星际穿越', '盗梦空间', '肖申克的救赎', '漫长的季节', '流浪地球 2', '奥本海默',
  '沙丘 2', '让子弹飞', '琅琊榜', '繁花', '喜人奇妙夜', '疾风劲草'];
final _art = Platform.environment['LTV_CAPTURE_ART'] ?? '';
final _out = Platform.environment['LTV_CAPTURE_DIR'] ?? 'ui-previews/styleB';

ContentItem _item(int i) => ContentItem(
    id: 'tmdb:${1000 + i}',
    providerIds: {'tmdb': '${1000 + i}'},
    isTv: false,
    title: _titles[i],
    overview: '一段用于截图的简介。',
    date: '20${10 + i}-05-01',
    poster: Uri.parse('https://image.tmdb.org/t/p/w500/p$i.jpg'),
    backdrop: Uri.parse('https://image.tmdb.org/t/p/w500/b$i.jpg'),
    ratings: const [ContentRating('TMDB', 8.4, votes: 5000)]);

class _Api implements DiscoveryApi {
  @override
  Future<List<ContentItem>> fetch(DiscoveryCategory category, String token) async =>
      [for (var i = 0; i < 12; i++) _item(i)];
}

class _Channel extends FLauncherChannel {
  @override
  Future<List<Map<dynamic, dynamic>>> getApplications() async => [
        for (final (p, n) in [
          ('com.liskovsoft.smarttubetv', 'SmartTube'),
          ('com.google.android.youtube.tv', 'YouTube'),
          ('com.netflix.ninja', 'Netflix'),
          ('com.example.kodi', 'Kodi'),
        ])
          {'packageName': p, 'name': n, 'version': '1', 'sideloaded': false}
      ];
  @override
  void addAppsChangedListener(void Function(Map<String, dynamic>) listener) {}
  @override
  Future<Uint8List> getApplicationIcon(String packageName) async =>
      Uint8List.fromList(kTransparentImage);
  @override
  Future<Uint8List> getApplicationBanner(String packageName) async => Uint8List(0);
}

class _Paths extends PathProviderPlatform {
  @override
  Future<String?> getApplicationCachePath() async => _art;
}

void main() {
  testWidgets('style B home captures', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    PathProviderPlatform.instance = _Paths();
    await tester.runAsync(() async {
      for (final family in ['Roboto', 'sans-serif']) {
        await (FontLoader(family)
              ..addFont(File('C:/Windows/Fonts/msyh.ttc')
                  .readAsBytes()
                  .then((b) => ByteData.sublistView(b))))
            .load();
      }
      await (FontLoader('MaterialIcons')
            ..addFont(File('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/materialicons-regular.otf')
                .readAsBytes()
                .then((b) => ByteData.sublistView(b))))
          .load();
      await Directory(_out).create(recursive: true);
    });
    final setup = await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = FLauncherDatabase.inMemory();
      final apps = AppsService(_Channel(), db);
      while (!apps.initialized) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final discovery = DiscoveryService(api: _Api(), storage: MemoryDiscoveryStorage()..token = 'x');
      await discovery.initialize();
      await discovery.setCredential('test');
      final people = Personalization(prefs);
      final watch = MovieWatchStateStore(prefs);
      for (final (i, pos) in [(0, .55), (8, .2), (5, .37), (9, .8)]) {
        await watch.record(
            profileId: people.activeId,
            item: _item(i),
            positionMs: (pos * 6000000).round(),
            durationMs: 6000000,
            resourceId: 'r$i');
      }
      return (prefs, db, apps, discovery, people, watch);
    });
    final (prefs, db, apps, discovery, people, watch) = setup!;
    final dock = DockService(prefs);
    final theme = launcherTheme(const Color(0xFF5CCFC0));
    await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<SharedPreferences>.value(value: prefs),
          ChangeNotifierProvider.value(value: people),
          ChangeNotifierProvider.value(value: watch),
          ChangeNotifierProvider(create: (_) => PlaybackController(prefs, watch)),
          ChangeNotifierProvider.value(value: apps),
          ChangeNotifierProvider.value(value: dock),
          ChangeNotifierProvider.value(value: discovery),
          ChangeNotifierProvider(create: (_) => DiscoveryHub(prefs)),
          ChangeNotifierProvider(create: (_) => BilibiliRecommendations(observe: false)),
        ],
        child: RepaintBoundary(
            key: const ValueKey('cap'),
            child: MaterialApp(
                debugShowCheckedModeBanner: false,
                locale: const Locale('zh'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                theme: theme.copyWith(
                    textTheme: theme.textTheme.apply(fontFamily: 'Roboto')),
                home: const MinimalHome()))));
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    Future<void> save(String name) async {
      await settle();
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('cap')));
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$_out/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }

    Future<void> key(LogicalKeyboardKey k, [int times = 1]) async {
      for (var i = 0; i < times; i++) {
        await tester.sendKeyEvent(k);
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    await save('01-home-rail');
    await key(LogicalKeyboardKey.arrowRight); // profile row
    await key(LogicalKeyboardKey.arrowDown); // continue strip
    await save('02-home-continue-focus');
    await key(LogicalKeyboardKey.arrowDown); // poster shelf
    await key(LogicalKeyboardKey.arrowRight, 2);
    await save('03-home-shelf-focus');
    await key(LogicalKeyboardKey.enter);
    await save('04-detail');
    await key(LogicalKeyboardKey.escape);
    await settle();
    await key(LogicalKeyboardKey.arrowLeft, 3); // back to the rail
    await save('05-rail-focus');
    await key(LogicalKeyboardKey.arrowDown, 2); // 搜索 -> 电影
    await save('06-movies');
    await key(LogicalKeyboardKey.arrowDown, 5); // -> 应用
    await save('07-apps');
    await key(LogicalKeyboardKey.arrowRight);
    await save('08-apps-focus');
    await key(LogicalKeyboardKey.arrowLeft);
    await key(LogicalKeyboardKey.arrowLeft);
    await key(LogicalKeyboardKey.arrowDown); // 设置
    await key(LogicalKeyboardKey.enter);
    await save('09-settings');
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      apps.dispose();
      discovery.dispose();
      await db.close();
    });
  }, skip: !Platform.isWindows || _art.isEmpty, timeout: const Timeout(Duration(minutes: 3)));
}
