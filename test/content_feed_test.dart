import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/providers/douban_feed.dart';
import 'package:flauncher/providers/content_match.dart';

ContentItem item(String id) =>
    ContentItem(id: id, isTv: false, title: id, overview: '', date: '2026');

class MemoryFeedStorage implements FeedStorage {
  final data = <String, Map<String, dynamic>>{};
  @override
  Future<Map<String, dynamic>?> read(String provider, String key) async =>
      data[key];
  @override
  Future<void> write(
      String provider, String key, Map<String, dynamic> value) async {
    data[key] = value;
  }
}

class FakeFeed implements ContentFeedApi {
  @override
  String get provider => 'fake';
  int calls = 0;
  bool fail = false;
  final pending = <String, Completer<FeedPage>>{};
  @override
  Future<FeedPage> fetch(FeedRequest request, int page) async {
    calls++;
    if (fail) throw StateError('offline');
    if (pending.containsKey(request.column))
      return pending[request.column]!.future;
    return FeedPage([item('first'), item('$page')], page < 3);
  }

  @override
  Future<ContentItem> detail(ContentItem item) async => item;
}

void main() {
  test('News queues one explicit refresh while the first load is pending',
      () async {
    final api = FakeFeed(), wait = Completer<FeedPage>();
    api.pending['hot'] = wait;
    final feed = ContentFeed(api,
        storage: MemoryFeedStorage(), queueForcedRefresh: true);
    final initial = feed.select(const FeedRequest('hot'));
    await Future<void>.delayed(Duration.zero);
    await feed.refresh(force: true);
    await feed.refresh(force: true);
    api.pending.remove('hot');
    wait.complete(FeedPage([item('cached')], false));
    await initial;
    expect(api.calls, 2);
    expect(feed.loading, false);
    expect(feed.items.first.id, 'first');
    feed.dispose();
  });
  test('cross-provider matching rejects remakes, type mismatches and ambiguity',
      () {
    const native = ContentItem(
        id: 'douban:1', isTv: false, title: '同名作品', overview: '', date: '2026');
    final candidate = {
      'id': 10,
      'title': '同名作品',
      'release_date': '2026-01-01',
      'media_type': 'movie'
    };
    expect(highConfidenceTmdbMatch(native, [candidate])?['id'], 10);
    expect(
        highConfidenceTmdbMatch(native, [
          candidate,
          {...candidate, 'id': 11}
        ]),
        isNull);
    expect(
        highConfidenceTmdbMatch(native, [
          {...candidate, 'release_date': '2025-01-01'}
        ]),
        isNull);
    expect(
        highConfidenceTmdbMatch(native, [
          {...candidate, 'media_type': 'tv'}
        ]),
        isNull);
    expect(
        highConfidenceTmdbMatch(
            const ContentItem(
                id: 'no-year',
                isTv: false,
                title: '同名作品',
                overview: '',
                date: ''),
            [candidate]),
        isNull);
  });
  test(
      'today is offline, yesterday refreshes once and failure survives restart',
      () async {
    final now = DateTime(2026, 10, 4, 14);
    final store = MemoryFeedStorage();
    final api = FakeFeed();
    final request = const FeedRequest('popular');
    store.data[request.key] = {
      'saved': DateTime(2026, 10, 3).toIso8601String(),
      'page': 1,
      'hasMore': true,
      'items': [item('cached').toJson()]
    };
    api.fail = true;
    final feed =
        ContentFeed(api, storage: store, clock: () => now, daily: true);
    await feed.refresh();
    expect(feed.items.single.id, 'cached');
    expect(feed.updatedAt, DateTime(2026, 10, 3));
    expect(api.calls, 1);
    feed.dispose();
    final restarted =
        ContentFeed(api, storage: store, clock: () => now, daily: true);
    await restarted.refresh();
    expect(api.calls, 1);
    expect(restarted.items.single.id, 'cached');
    api.fail = false;
    await restarted.refresh(force: true);
    expect(api.calls, 2);
    expect(restarted.updatedAt, now);
    restarted.dispose();
    final today =
        ContentFeed(api, storage: store, clock: () => now, daily: true);
    await today.refresh();
    expect(api.calls, 2);
    today.dispose();
  });
  test(
      'paging deduplicates IDs and a late response cannot replace a new column',
      () async {
    final api = FakeFeed(), store = MemoryFeedStorage();
    final feed = ContentFeed(api, storage: store);
    await feed.refresh();
    await feed.loadMore();
    expect(feed.items.map((item) => item.id), ['first', '1', '2']);
    api.pending['slow'] = Completer();
    final old = feed.select(const FeedRequest('slow'));
    await Future<void>.delayed(Duration.zero);
    await feed.select(const FeedRequest('new'));
    api.pending['slow']!.complete(FeedPage([item('obsolete')], false));
    await old;
    expect(feed.items.any((item) => item.id == 'obsolete'), false);
    feed.setEnabled(false);
    await feed.refresh(force: true);
    final calls = api.calls;
    await feed.loadMore();
    expect(api.calls, calls);
    feed.dispose();
  });
  test(
      'native metadata/rating survives enrichment; only missing fields are filled',
      () {
    final native = ContentItem(
        id: 'douban:1',
        isTv: false,
        title: '中文片名',
        overview: '豆瓣简介',
        date: '2026',
        ratings: const [ContentRating('Douban', 8.6)],
        providerIds: const {'douban': '1'},
        poster: Uri.parse('https://img2.doubanio.com/a.jpg'));
    final enriched = native.fillMissing(ContentItem(
        id: 'tmdb:2',
        isTv: false,
        title: 'English title',
        overview: 'other',
        date: '2025',
        runtimeMinutes: 110,
        ratings: const [ContentRating('TMDB', 7.9)],
        providerIds: const {'tmdb': '2'}));
    expect(enriched.id, native.id);
    expect(enriched.title, native.title);
    expect(enriched.overview, native.overview);
    expect(enriched.date, native.date);
    expect(enriched.runtimeMinutes, 110);
    expect(enriched.ratings.length, 2);
    expect(ContentItem.fromJson(enriched.toJson()).providerIds,
        {'douban': '1', 'tmdb': '2'});
  });
  test('column management persists order and refuses unsupported/empty menus',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    expect(
        doubanMenu.read(prefs).map((column) => column.id), doubanMenu.defaults);
    await doubanMenu
        .save(prefs, ['documentary', 'movies', 'unsupported', 'movies']);
    expect(doubanMenu.read(prefs).map((column) => column.id),
        ['documentary', 'movies']);
    await expectLater(doubanMenu.save(prefs, []), throwsArgumentError);
  });
}
