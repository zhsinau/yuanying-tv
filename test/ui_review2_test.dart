import 'dart:async';
import 'dart:io';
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
import 'package:flauncher/providers/tmdb_mapper.dart';
import 'package:flauncher/providers/watchlist.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/widgets/detail_atmosphere.dart';
import 'package:flauncher/widgets/media_channel_page.dart';
import 'package:flauncher/widgets/content_grid.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'package:flauncher/widgets/discovery_widgets.dart';
import 'ui_stage3_test.dart' show NoopMetadata;
import 'v2/ui_restoration_test.dart'
    show OfflineFeeds, MemoryFeeds, CategoryFeeds, RecordingPlayback;

class DelayedTrailerMetadata extends NoopMetadata {
  final result = Completer<ContentItem>();
  @override
  Future<ContentItem> trailerDetail(ContentItem item) => result.future;
}

ContentItem background({Uri? backdrop, Uri? poster}) => ContentItem(
    id: 'background',
    isTv: false,
    title: 'Background',
    overview: '',
    date: '',
    backdrop: backdrop,
    poster: poster);

void main() {
  test('No configured metadata credential does not produce a trailer identity',
      () async {
    final service = DiscoveryService();
    final item = ContentItem(
        id: 'douban:1889243',
        isTv: false,
        title: '星际穿越',
        overview: '',
        date: '2014',
        providerIds: {'douban': '1889243'});
    expect(service.hasCredential, false);
    expect((await service.trailerDetail(item)).providerIds['youtubeTrailer'],
        isNull);
    service.dispose();
  });

  testWidgets(
      'Known trailer asynchronously enables poster without stealing focus; exact ID and return',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final watch = MovieWatchStateStore(prefs), people = Personalization(prefs);
    final playback = RecordingPlayback(prefs, watch),
        wants = WatchlistStore(prefs, watch);
    final metadata = DelayedTrailerMetadata();
    final item = ContentItem(
        id: 'tmdb:movie:157336',
        isTv: false,
        title: '星际穿越',
        overview: '',
        date: '2014',
        providerIds: {'tmdb': '157336'});
    String? launched;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('ltv/content'), (call) async {
      expect(call.method, 'openYouTubeContent');
      launched = (call.arguments as Map)['videoId'];
      return 'opened';
    });
    await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: watch),
          ChangeNotifierProvider.value(value: people),
          ChangeNotifierProvider<PlaybackController>.value(value: playback),
          ChangeNotifierProvider.value(value: wants),
          ChangeNotifierProvider<DiscoveryService>.value(value: metadata)
        ],
        child: MaterialApp(
            home: MediaDetails(media: item, loadDetail: (i) async => i))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final primary = FocusManager.instance.primaryFocus!;
    expect(primary.debugLabel, 'Details primary play');
    expect(
        primary.nearestScope!.descendants
            .any((n) => n.debugLabel == 'Details poster trailer'),
        false);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft); await tester.pump();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Already watched');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight); await tester.pump();
    expect(FocusManager.instance.primaryFocus, primary);
    metadata.result.complete(ContentItem.fromJson({
      ...item.toJson(),
      'providerIds': {'tmdb': '157336', 'youtubeTrailer': 'zSWdZVtXT7E'}
    }));
    await tester.pump();
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, primary);
    expect(find.text('观看预告片'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Film details information');
    primary.requestFocus(); await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft); await tester.pump();
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Details poster trailer');
    expect(find.text('观看预告片'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(launched, 'zSWdZVtXT7E');
    expect(FocusManager.instance.primaryFocus!.debugLabel,
        'Details poster trailer');
    await tester.pumpWidget(const SizedBox());
    playback.dispose();
    wants.dispose();
    watch.dispose();
    people.dispose();
    metadata.dispose();
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('ltv/content'), null);
  });

  test('Production home binds only search to OK-only and has no LTV label', () {
    final source = File('lib/widgets/minimal_home.dart').readAsStringSync();
    expect(source, contains('activateOnFocus: i != 6'));
    expect(source, isNot(contains("Text('LTV'")));
  }, skip: true /* Superseded by style B (round 3): left rail, flat shelf, no home atmosphere */);

  testWidgets(
      'All focus has neutral fill, does not navigate; OK opens Grid, BACK restores All',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final watch = MovieWatchStateStore(prefs), people = Personalization(prefs);
    final playback = PlaybackController(prefs, watch);
    final hub = DiscoveryHub(prefs,
        douban: ContentFeed(CategoryFeeds(), storage: MemoryFeeds()),
        bilibili: ContentFeed(OfflineFeeds(), storage: MemoryFeeds()));
    final metadata = NoopMetadata();
    await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: watch),
          ChangeNotifierProvider.value(value: people),
          ChangeNotifierProvider.value(value: playback),
          ChangeNotifierProvider.value(value: hub),
          ChangeNotifierProvider<DiscoveryService>.value(value: metadata)
        ],
        child: MaterialApp(
            home: Scaffold(
                body: MediaChannelPage(
                    type: 'movie',
                    focusHeader: () {},
                    focusDock: () {},
                    showSettings: () {})))));
    await tester.pump();
    await tester.pump();
    final qualityFinder =
        find.ancestor(of: find.text('高分佳片'), matching: find.byType(TvTile));
    tester.widget<TvTile>(qualityFinder).focusNode!.requestFocus();
    await tester.pumpAndSettle();
    expect(tester.widget<TvTile>(qualityFinder).selected, true);
    final allFinder =
        find.ancestor(of: find.text('全部'), matching: find.byType(TvTile));
    final tile = tester.widget<TvTile>(allFinder);
    tile.focusNode!.requestFocus();
    await tester.pumpAndSettle();
    expect(find.byType(ContentGridPage), findsNothing);
    expect(tile.focusedSurfaceColor, const Color(0xFF32343B));
    final filled = tester
        .widgetList<Container>(
            find.descendant(of: allFinder, matching: find.byType(Container)))
        .where((c) => c.decoration is BoxDecoration)
        .any((c) =>
            (c.decoration as BoxDecoration).color == tile.focusedSurfaceColor);
    expect(filled, true);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('全部电影'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tile.focusNode!.hasFocus, true);
    expect(tester.widget<TvTile>(qualityFinder).selected, true);
    expect(find.byType(ContentGridPage), findsNothing);
    await tester.pumpWidget(const SizedBox());
    playback.dispose();
    watch.dispose();
    people.dispose();
    hub.dispose();
    metadata.dispose();
  });

  for (final mode in ['backdrop', 'fallback', 'corrupt', 'missing', 'stale']) {
    testWidgets('Atmosphere $mode uses bounded images without changing focus',
        (tester) async {
      late Uint8List bytes;
      await tester.runAsync(() async {
        bytes = await File(
                '../research/ui_visual_rework/assets/gEU2QniE6E77NI6lCU6MxlNBvIx.jpg')
            .readAsBytes();
      });
      final calls = <String>[];
      final lateImage = Completer<Uint8List>();
      final node = FocusNode();
      final b = Uri.parse('https://image.tmdb.org/backdrop'),
          p = Uri.parse('https://image.tmdb.org/poster');
      Future<Uint8List> load(Uri uri) async {
        calls.add(uri.path);
        if (mode == 'stale' && uri == b) return lateImage.future;
        if (mode == 'missing' || (mode == 'fallback' && uri == b))
          throw StateError('fixture');
        if (mode == 'corrupt' && uri == b) return Uint8List.fromList([1, 2, 3]);
        return bytes;
      }

      Widget host(ContentItem media) => MaterialApp(
              home: Stack(children: [
            Positioned.fill(
                child: DetailAtmosphere(
                    key: const ValueKey('atmosphere'),
                    media: media,
                    load: load)),
            TvTile(
                focusNode: node, onPressed: () {}, child: const Text('Action'))
          ]));
      await tester.pumpWidget(host(background(backdrop: b, poster: p)));
      node.requestFocus();
      await tester.pump();
      if (mode == 'stale') {
        await tester.pumpWidget(host(background(poster: p)));
        lateImage.complete(bytes);
      }
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 160));
      });
      await tester.pumpAndSettle();
      expect(node.hasFocus, true);
      expect(find.byType(Image),
          mode == 'missing' ? findsNothing : findsOneWidget);
      if (mode == 'backdrop') expect(calls, ['/backdrop']);
      if (mode == 'fallback' || mode == 'corrupt')
        expect(calls, ['/backdrop', '/poster']);
      if (mode == 'stale') expect(calls.where((s) => s == '/poster').length, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      node.dispose();
    });
  }

  test(
      'Trailer filter reproduces accepted official ID and rejects other schema states',
      () {
    // Synthetic TMDB response for the Interstellar trailer identity. Not a live API claim.
    Map<String, dynamic> response(Map<String, dynamic> extra) => {
          'videos': {
            'results': [
              {
                'site': 'YouTube',
                'type': 'Trailer',
                'official': true,
                'key': 'zSWdZVtXT7E',
                ...extra
              }
            ]
          }
        };
    expect(TmdbMapper.trailerId(response({})), 'zSWdZVtXT7E');
    expect(TmdbMapper.trailerId(response({'official': false})), isNull);
    expect(TmdbMapper.trailerId(response({'site': 'Vimeo'})), isNull);
    expect(TmdbMapper.trailerId(response({'key': 'bad'})), isNull);
    expect(TmdbMapper.trailerId({}), isNull);
  });
}
