import 'package:flauncher/playback/serial_progress.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/providers/discovery_hub.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/movie_resolver.dart';
import 'package:flauncher/playback/movie_session.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/widgets/content_grid.dart';
import 'package:flauncher/widgets/for_you_page.dart';
import 'package:flauncher/widgets/media_channel_page.dart';
import 'package:flauncher/widgets/movie_playback_actions.dart';
import 'package:flauncher/widgets/web_search_page.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'discovery_and_focus_test.dart' show PendingPanSou, PendingMovieSources;

class MemoryFeeds implements FeedStorage {
  @override
  Future<Map<String, dynamic>?> read(String provider, String key) async => null;
  @override
  Future<void> write(
      String provider, String key, Map<String, dynamic> data) async {}
}

class OfflineFeeds extends ContentFeedApi {
  @override
  String get provider => 'douban';
  @override
  Future<FeedPage> fetch(FeedRequest request, int page) async =>
      const FeedPage([], false);
}
class CategoryFeeds extends OfflineFeeds {
  int varietyCalls = 0;
  @override
  Future<FeedPage> fetch(FeedRequest request, int page) async {
    if (request.column == 'variety' && varietyCalls++ == 0) throw StateError('temporary outage');
    return FeedPage([
    ContentItem(id: request.key, title: request.filters['score'] == '7' ? 'High candidate' : 'Other candidate',
      isTv: true, overview: '', date: '2024', ratings: [ContentRating('Douban', request.filters['score'] == '7' ? 8 : 6)]),
  ], false);
  }
}

const unmapped = ContentItem(
    id: 'douban:1292052',
    originatingProvider: 'douban',
    title: '肖申克的救赎',
    isTv: false,
    overview: '',
    date: '1994',
    providerIds: {'douban': '1292052'});

class ReadyResolver extends MovieResolver {
  ReadyResolver(PlaybackController controller)
      : super(controller.pansou, controller.quark, controller.discoveryStorage);
  @override
  Future<void> resolve(ContentItem item, {String? preferredId, bool useCache = true}) async {
    resources = [
      const ShareFile(
          share: ShareCandidate(shareId: 'stable-share', name: 'film'),
          id: 'stable-file',
          parentId: '0',
          name: '肖申克的救赎.1994.1080p.mkv',
          size: 1024)
    ];
    notifyListeners();
  }
}

class ReadyMovieSession extends MovieSession {
  ReadyMovieSession(PlaybackController c,ContentItem movie):super('test-session',movie,c.quark,c.movieSources,c.mediaReadiness,c.discoveryStorage);
  @override void start() {
    const file=ShareFile(share:ShareCandidate(shareId:'test-share',name:'肖申克的救赎 1994'),
      id:'test-file',parentId:'0',name:'肖申克的救赎.1994.1080p.mkv',size:12000000000,duration:8500);
    final media=ResolvedMedia(file:file,upstream:Uri.https('example.invalid','/test'),headers:{},refresh:(_)=>throw StateError('test'));
    final resource=VerifiedMovieResource(file,const Qualification(100,100,'CONFIRMED','HQ-B',80,1080,12,[],[]),media);
    resources.add(resource);defaultResource=resource;loading=false;
  }
}
class RecordingPlayback extends PlaybackController {
  RecordingPlayback(super.preferences, super.watch);
  int starts = 0;
  @override
  MovieResolver resolver() => ReadyResolver(this);
  @override MovieSession openMovie(ContentItem item)=>ReadyMovieSession(this,item)..start();
  @override MovieSession openMovieIdle(ContentItem item)=>openMovie(item);
  @override void leaveMovie(MovieSession session)=>session.dispose();
  @override
  Future<void> play(ShareFile file,
      {ContentItem? movie, String? profileId,ResolvedMedia? preparedMedia, SerialProgressContext? serialProgress}) async {
    starts++;
  }
}

void main() {
  testWidgets('detail starts discovery immediately; unverified Play never launches library',
      (tester) async {
    await tester.runAsync(ContextQualifier.load);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final watch = MovieWatchStateStore(prefs), people = Personalization(prefs);
    final pending = PendingPanSou();
    final playback = PlaybackController(prefs, watch, searchProvider: pending,movieSources:PendingMovieSources(pending));
    final library = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: watch),
          ChangeNotifierProvider.value(value: people),
          ChangeNotifierProvider.value(value: playback),
        ],
        child: MaterialApp(home: Scaffold(body: MoviePlaybackActions(
            movie: unmapped,
            onPrimaryPlay: () { calls++; return library.future; },
            onLibrarySearch: () {},
            onBack: () {})))));
    await tester.pump();
    await tester.tap(find.text('播放'));
    await tester.pump(const Duration(milliseconds:10));
    expect(calls, 0);
    expect(pending.calls, 1);
    expect(find.text('正在寻找片源…'), findsOneWidget);
    final before = FocusManager.instance.primaryFocus;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, isNot(same(before)));
    expect(library.isCompleted, false);
    library.complete();
    await tester.pump();
    expect(find.text('播放'), findsOneWidget);
    expect(pending.calls, 1);
    await tester.pumpWidget(const SizedBox());
    playback.dispose();
    watch.dispose();
    people.dispose();
  });
  testWidgets(
      'verified detail resource launches playback with one press',
      (tester) async {
    await tester.runAsync(ContextQualifier.load);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final watch = MovieWatchStateStore(prefs), people = Personalization(prefs);
    final playback = RecordingPlayback(prefs, watch);
    await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: watch),
          ChangeNotifierProvider.value(value: people),
          ChangeNotifierProvider<PlaybackController>.value(value: playback),
          ChangeNotifierProvider(create: (_) => DiscoveryService()),
        ],
        child: MaterialApp(
            home: Scaffold(body: MoviePlaybackActions(movie: unmapped)))));
    await tester.tap(find.text('播放'));
    await tester.pump();
    await tester.pump();
    expect(playback.starts, 1);
    await tester.pumpWidget(const SizedBox());
    playback.dispose();
    watch.dispose();
    people.dispose();
  });
  testWidgets(
      'mouse entry can leave search input and empty Dock returns to search',
      (tester) async {
    final header = FocusNode(), dock = FocusNode();
    final web = GlobalKey<WebSearchPageState>();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Column(children: [
      TvTile(focusNode: header, onPressed: () {}, child: const Text('Header')),
      Expanded(
          child: WebSearchPage(
              key: web,
              focusHeader: header.requestFocus,
              focusDock: dock.requestFocus,
              showSettings: () {})),
      TvTile(
          focusNode: dock,
          onPressed: () {},
          onDirection: (key) {
            if (key == LogicalKeyboardKey.arrowUp) {
              web.currentState!.focusContent();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: const Text('Dock')),
    ]))));
    await tester.tap(find.byKey(const ValueKey('web-search-input')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('search-key-0')),findsOneWidget);
    expect(find.text('系统键盘'),findsOneWidget);
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(header.hasPrimaryFocus, true);
    await tester.tap(find.byKey(const ValueKey('web-search-input')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('search-key-0')),findsOneWidget);
    expect(find.text('系统键盘'),findsOneWidget);
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(
        tester
            .widget<TvTile>(find.ancestor(
                of: find.text('搜索'), matching: find.byType(TvTile)))
            .focusNode!
            .hasPrimaryFocus,
        true);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(dock.hasPrimaryFocus, true);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(dock.hasPrimaryFocus, false);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(header.hasPrimaryFocus, true);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    header.dispose();
    dock.dispose();
  });

  testWidgets(
      'unmapped poster Change Resource starts search immediately and four actions share a row',
      (tester) async {
    await tester.runAsync(ContextQualifier.load);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final watch = MovieWatchStateStore(prefs),
        people = Personalization(prefs),
        pending = PendingPanSou();
    final playback = PlaybackController(prefs, watch, searchProvider: pending,movieSources:PendingMovieSources(pending));
    await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: watch),
          ChangeNotifierProvider.value(value: people),
          ChangeNotifierProvider.value(value: playback),
          ChangeNotifierProvider(create: (_) => DiscoveryService()),
        ],
        child: MaterialApp(
            home: Scaffold(
                body: MoviePlaybackActions(
                    movie: unmapped, onLibrarySearch: () {}, onBack: () {})))));
    final y = tester.getCenter(find.text('播放')).dy;
    for (final label in ['更多资源', '片库查找', '返回']) {
      expect(tester.getCenter(find.text(label)).dy, closeTo(y, 1));
    }
    await tester.tap(find.text('更多资源'));
    await tester.pump(const Duration(milliseconds:10));
    // Explicit More Resources now also runs the separate bounded manual browser.
    expect(pending.calls, 2);
    expect(find.text('正在寻找片源…'), findsOneWidget);
    expect(find.text('暂未确认电影身份，请使用片库查找'), findsNothing);
    expect(find.text('返回详情'),findsOneWidget);
    await tester.tap(find.text('返回详情'));
    await tester.pump();
    pending.pending.complete([]);
    await tester.pump();
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    playback.dispose();
    watch.dispose();
    people.dispose();
  });

  testWidgets('All view returns to the upper menu with two Back presses',
      (tester) async {
    final notifier = ValueNotifier(0);
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => ContentGridPage(
                                title: '全部电影',
                                listenable: notifier,
                                items: () => [],
                                hasMore: () => false,
                                loading: () => false,
                                loadMore: () async {},
                                onOpen: (_) async {},
                                doubleBackToExit: true))),
                    child: const Text('Upper menu'))))));
    await tester.tap(find.text('Upper menu'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('全部电影'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Upper menu'), findsOneWidget);
    expect(find.text('全部电影'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    notifier.dispose();
  });

  testWidgets(
      'channel uses horizontal secondary menu; continue tab stays visible when empty',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    await tester.runAsync(ContextQualifier.load);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final watch = MovieWatchStateStore(prefs), people = Personalization(prefs);
    final playback = PlaybackController(prefs, watch);
    final hub = DiscoveryHub(prefs,
          douban: ContentFeed(CategoryFeeds(), storage: MemoryFeeds()),
        bilibili: ContentFeed(OfflineFeeds(), storage: MemoryFeeds()));
    Widget host(Widget child) => MultiProvider(providers: [
          ChangeNotifierProvider.value(value: watch),
          ChangeNotifierProvider.value(value: people),
          ChangeNotifierProvider.value(value: playback),
          ChangeNotifierProvider.value(value: hub),
          ChangeNotifierProvider(create: (_) => DiscoveryService()),
        ], child: MaterialApp(home: Scaffold(body: child)));
    await tester.pumpWidget(host(MediaChannelPage(
        type: 'tv',
        focusHeader: () {},
        focusDock: () {},
        showSettings: () {})));
    await tester.pump();
    await tester.pump();
    final y = tester.getCenter(find.text('热门国剧')).dy;
    for (final label in ['热门美剧', '高分剧集', '全部']) {
      expect(tester.getCenter(find.text(label)).dy, closeTo(y, 1));
    }
    expect(find.byType(ContentGrid), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('高分剧集')); await tester.pump();
    tester.state<ContentGridState>(find.byType(ContentGrid)).focusMore();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pumpAndSettle();
    expect(find.text('高分剧集'), findsOneWidget);
    expect(find.text('全部电视剧'), findsNothing);
    expect(tester.widget<ContentGrid>(find.byType(ContentGrid)).items.every((item) => item.title == 'High candidate'), true);
    await tester.tap(find.text('返回')); await tester.pumpAndSettle();
    await tester.pumpWidget(host(MediaChannelPage(key: const ValueKey('variety'),
        type: 'variety', focusHeader: () {}, focusDock: () {}, showSettings: () {})));
    await tester.pump(); await tester.pump();
    expect(find.text('热门综艺'), findsOneWidget);
    expect(find.text('真人秀'), findsOneWidget);
    expect(find.text('高分综艺'), findsNothing);
    expect(find.text('全部'), findsOneWidget);
    expect(find.text('暂无综艺内容，按确定重试'), findsOneWidget);
    tester.state<ContentGridState>(find.byType(ContentGrid)).focusContent();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(tester.widget<ContentGrid>(find.byType(ContentGrid)).items, isNotEmpty);
    tester.state<ContentGridState>(find.byType(ContentGrid)).focusMore();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pumpAndSettle();
    expect(find.text('全部综艺'), findsOneWidget);
    expect(find.text('筛选'), findsOneWidget);
    expect(tester.widget<ContentGrid>(find.byType(ContentGrid)).items.single.title, 'Other candidate');
    await tester.tap(find.text('返回')); await tester.pumpAndSettle();
    await tester.pumpWidget(host(
        ForYouPage(focusHeader: () {}, focusDock: () {}, showSettings: () {})));
    await tester.pump();
    await tester.pump();
    expect(find.text('继续播放 (0)'), findsOneWidget);
    await tester.tap(find.text('继续播放 (0)'));
    await tester.pump();
    expect(find.textContaining('暂无继续播放记录'), findsOneWidget);
    final mapped = ContentItem(
        id: 'tmdb:278',
        title: '肖申克的救赎',
        isTv: false,
        overview: '',
        date: '1994',
        providerIds: const {'tmdb': '278'});
    await watch.record(
        profileId: people.activeId,
        item: mapped,
        positionMs: 600000,
        durationMs: 7200000,
        resourceId: 'quark:stable-share:stable-file');
    await tester.pump();
    expect(find.text('继续播放 (1)'), findsOneWidget);
    expect(
        tester.widget<ContentGrid>(find.byType(ContentGrid)).items.single.key,
        mapped.key);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    hub.dispose();
    playback.dispose();
    watch.dispose();
    people.dispose();
    await tester.binding.setSurfaceSize(null);
  });
}
