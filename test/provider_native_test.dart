import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/providers/discovery_hub.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/widgets/content_grid.dart';
import 'package:flauncher/widgets/poster_rating.dart';

const douban = ContentItem(
    id: 'douban:1292052',
    isTv: false,
    title: 'Native',
    overview: '',
    date: '1994',
    providerIds: {'douban': '1292052', 'tmdb': '278'},
    ratings: [ContentRating('TMDB', 7.0), ContentRating('Douban', 9.7)]);
const tmdb = ContentItem(
    id: 'tmdb:movie:278',
    isTv: false,
    title: 'TMDB',
    overview: '',
    date: '1994',
    providerIds: {'tmdb': '278', 'douban': '1292052'},
    ratings: [ContentRating('Douban', 9.7), ContentRating('TMDB', 8.7)]);

class Memory extends FeedStorage {
  Map<String, dynamic>? saved;
  @override
  Future<Map<String, dynamic>?> read(String p, String k) async => saved;
  @override
  Future<void> write(String p, String k, Map<String, dynamic> data) async {
    saved = data;
  }
}

class Native extends ContentFeedApi {
  int requests = 0;
  bool fail = false;
  @override
  String get provider => 'douban';
  @override
  Future<FeedPage> fetch(FeedRequest r, int p) async =>
      const FeedPage([], false);
  @override
  Future<ContentItem> detail(ContentItem item) async {
    requests++;
    if (fail) throw Exception('offline');
    return const ContentItem(
        id: 'douban:1292052',
        isTv: false,
        title: 'Native detail',
        overview: 'Native synopsis',
        date: '1994',
        providerIds: {'douban': '1292052'},
        ratings: [ContentRating('Douban', 9.7)]);
  }
}

class NoTmdb extends DiscoveryService {
  int calls = 0;
  @override
  Future<ContentItem> enrich(ContentItem item) async {
    calls++;
    throw StateError('Unexpected TMDB call');
  }
}

void main() {
  test('ownership survives cache/merge without secondary ID rerouting', () {
    final a = ContentItem.fromJson(douban.toJson()),
        b = ContentItem.fromJson(tmdb.toJson());
    expect(a.originProvider, 'douban');
    expect(a.nativeRating!.value, 9.7);
    expect(b.originProvider, 'tmdb');
    expect(b.nativeRating!.value, 8.7);
    expect(b.fillMissing(a).originProvider, 'tmdb');
    expect(a.fillMissing(b).originProvider, 'douban');
    expect(
        ContentItem.fromJson({...tmdb.toJson()}..remove('originatingProvider'))
            .originProvider,
        'tmdb');
    expect(
        const ContentItem(
            id: 'fongmi:1',
            isTv: false,
            title: 'Unknown',
            overview: '',
            date: '',
            providerIds: {'tmdb': '1'},
            ratings: [ContentRating('TMDB', 8)]).nativeRating,
        isNull);
  });
  test(
      'cold Douban detail caches native result and never calls TMDB; warm/offline preserve behavior',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = Memory(), native = Native(), other = NoTmdb();
    final hub =
        DiscoveryHub(prefs, douban: ContentFeed(native, storage: storage));
    final cold = await hub.detail('douban', douban, other);
    expect(cold.overview, 'Native synopsis');
    expect(cold.originProvider, 'douban');
    expect(cold.ratings.map((r) => r.provider), ['Douban']);
    expect(other.calls, 0);
    expect(native.requests, 1);
    await hub.detail('douban', douban, other);
    expect(native.requests, 1); // unchanged 7-day TTL
    storage.saved!['saved'] =
        DateTime.now().subtract(const Duration(days: 8)).toIso8601String();
    native.fail = true;
    final fallback = await hub.detail('douban', douban, other);
    expect(fallback.overview, 'Native synopsis');
    expect(fallback.ratings.map((r) => r.provider), ['Douban']);
    expect(other.calls, 0);
    hub.dispose();
    other.dispose();
  });
  testWidgets(
      'native badges are attached top-right in both carousel and grid; missing rating omitted',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    const missing = ContentItem(
        id: 'douban:2',
        isTv: false,
        title: 'Missing',
        overview: '',
        date: '',
        providerIds: {'douban': '2'},
        ratings: [ContentRating('TMDB', 8), ContentRating('Douban', 0)]);
    for (final full in [false, true]) {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: ContentGrid(
                  fullScreen: full,
                  items: const [douban, tmdb, missing],
                  onOpen: (_) async {},
                  artwork: (_) => const ColoredBox(color: Colors.blue)))));
      await tester.pumpAndSettle();
      expect(find.text('★ 9.7'), full ? findsOneWidget : findsWidgets);
      expect(find.text('★ 8.7'), full ? findsOneWidget : findsWidgets);
      expect(find.text('★ 0.0'), findsNothing);
      expect(find.byType(RatedPoster), full ? findsNWidgets(3) : findsWidgets);
      final badge = tester.getRect(find.text('★ 9.7').first),
          poster = tester
              .getRect(find.byKey(const ValueKey('douban:1292052')).first);
      expect(badge.center.dx, greaterThan(poster.center.dx));
      expect(badge.center.dy, lessThan(poster.center.dy));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
  });
}
