import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/discovery_media.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/providers/tmdb_mapper.dart';

class MemoryDiscoveryStorage implements DiscoveryStorage {
  String? token;
  final caches = <DiscoveryCategory, Map<String, dynamic>>{};
  @override
  Future<String?> readToken() async => token;
  @override
  Future<void> writeToken(String? value) async {
    token = value ?? '';
  }

  @override
  Future<Map<String, dynamic>?> readCache(DiscoveryCategory category) async =>
      caches[category];
  @override
  Future<void> writeCache(
      DiscoveryCategory category, Map<String, dynamic> data) async {
    caches[category] = data;
  }
}

class FakeDiscoveryApi implements DiscoveryApi {
  int count = 1;
  final calls = <DiscoveryCategory>[];
  bool fail = false;
  final pending = <DiscoveryCategory, Completer<List<ContentItem>>>{};
  @override
  Future<List<ContentItem>> fetch(
      DiscoveryCategory category, String token) async {
    calls.add(category);
    if (fail) throw const DiscoveryFailure('network');
    if (pending.containsKey(category)) return pending[category]!.future;
    return [
      for (var index = 0; index < count; index++)
        ContentItem(
            id: 'test:${category.index * 100 + index + 1}',
            isTv: category == DiscoveryCategory.popularTv,
            title: category.name,
            overview: 'Synopsis',
            date: '2026-10-01',
            ratings: const [ContentRating('Test', 8, votes: 200)])
    ];
  }
}

class DailyMemoryDiscoveryStorage extends MemoryDiscoveryStorage
    implements DailyRefreshStorage {
  final days = <DiscoveryCategory?, String>{};
  @override
  Future<String?> readRefreshDay([DiscoveryCategory? category]) async =>
      days[category];
  @override
  Future<void> writeRefreshDay(String day,
      [DiscoveryCategory? category]) async {
    days[category] = day;
  }
}

class FakePagedDiscoveryApi extends FakeDiscoveryApi
    implements PaginatedDiscoveryApi {
  final requestedPages = <int>[];
  FakePagedDiscoveryApi() {
    count = 20;
  }
  @override
  Future<List<ContentItem>> fetchPage(
      DiscoveryCategory category, String token, int page) async {
    requestedPages.add(page);
    return [
      ContentItem(
          id: 'test:1',
          isTv: false,
          title: 'duplicate',
          overview: '',
          date: '2026'),
      ContentItem(
          id: 'page:$page',
          isTv: false,
          title: 'new item',
          overview: '',
          date: '2026')
    ];
  }
}

void main() {
  test('TMDB paging preserves identities, cache date and resumed page',
      () async {
    final store = MemoryDiscoveryStorage()..token = 'test-token';
    final api = FakePagedDiscoveryApi();
    final service = DiscoveryService(api: api, storage: store);
    await service.initialize();
    final date = service.updatedAt;
    expect(service.hasMore, true);
    await service.loadMore();
    expect(service.items.length, 21);
    expect(service.updatedAt, date);
    expect(service.hasMore, false);
    expect(api.requestedPages, [2]);
    service.dispose();
    final restored = DiscoveryService(api: api, storage: store);
    await restored.initialize();
    expect(restored.items.length, 21);
    expect(restored.hasMore, false);
    restored.dispose();
  });
  test(
      'failed first TMDB update is not repeated automatically after restarting',
      () async {
    final store = DailyMemoryDiscoveryStorage()..token = 'test-token';
    final api = FakeDiscoveryApi()..fail = true;
    final first = DiscoveryService(api: api, storage: store);
    await first.initialize();
    expect(api.calls.length, 1);
    first.dispose();
    final next = DiscoveryService(api: api, storage: store);
    await next.initialize();
    expect(api.calls.length, 1);
    api.fail = false;
    await next.select(DiscoveryCategory.trending, force: true);
    expect(api.calls.length, 2);
    expect(next.items, isNotEmpty);
    next.dispose();
  });
  test('first launch with no credential does not request data', () async {
    final api = FakeDiscoveryApi();
    final service = DiscoveryService(
        api: api, storage: MemoryDiscoveryStorage()..token = '');
    await service.initialize();
    expect(service.hasCredential, isFalse);
    expect(api.calls, isEmpty);
    expect(service.items, isEmpty);
    service.dispose();
  });
  test('offline failure preserves cached real data', () async {
    final store = MemoryDiscoveryStorage()..token = 'test-token';
    store.caches[DiscoveryCategory.trending] = {
      'updated': '2020-01-01T00:00:00Z',
      'items': [
        {
          'id': 1,
          'title': 'Cached movie',
          'release_date': '2020-01-01',
          'vote_average': 8.2,
          'vote_count': 500,
          'poster_path': '/poster.jpg'
        }
      ],
    };
    final service =
        DiscoveryService(api: FakeDiscoveryApi()..fail = true, storage: store);
    await service.initialize();
    expect(service.items.single.title, 'Cached movie');
    expect(service.error, 'network');
    expect(service.cached, isTrue);
    service.dispose();
  });
  test('switching columns cannot be overwritten by an older response',
      () async {
    final api = FakeDiscoveryApi();
    final old = Completer<List<ContentItem>>();
    api.pending[DiscoveryCategory.trending] = old;
    final service = DiscoveryService(
        api: api, storage: MemoryDiscoveryStorage()..token = 'test-token');
    final first = service.initialize();
    await Future<void>.delayed(Duration.zero);
    await service.select(DiscoveryCategory.popularTv);
    expect(service.items.single.title, 'popularTv');
    old.complete([
      const ContentItem(
          id: 'test:88',
          isTv: false,
          title: 'Old response',
          overview: '',
          date: '')
    ]);
    await first;
    expect(service.category, DiscoveryCategory.popularTv);
    expect(service.items.single.title, 'popularTv');
    service.dispose();
  });
  test('fresh cache avoids repeated calls and refresh explicitly bypasses it',
      () async {
    final api = FakeDiscoveryApi();
    final service = DiscoveryService(
        api: api, storage: MemoryDiscoveryStorage()..token = 'test-token');
    await service.initialize();
    await service.select(DiscoveryCategory.trending);
    expect(api.calls.length, 1);
    await service.select(DiscoveryCategory.trending, force: true);
    expect(api.calls.length, 2);
    service.dispose();
  });
  test(
      'movie and TV identity, missing dates and metadata survive cache roundtrip',
      () {
    final tv = TmdbMapper.fromJson({
      'id': 10,
      'name': 'TV show',
      'first_air_date': '2024-01-01',
      'vote_average': 8.5,
      'vote_count': 100,
      'poster_path': '/abc.jpg'
    }, isTv: true);
    expect(ContentItem.fromJson(tv.toJson()).key, 'tmdb:tv:10');
    expect(tv.year, '2024');
    expect(tv.poster!.host, 'image.tmdb.org');
    final missing = TmdbMapper.fromJson({'id': 10, 'original_title': 'Film'});
    expect(missing.year, '');
    expect(missing.poster, isNull);
    expect(missing.key, 'tmdb:movie:10');
  });
}
