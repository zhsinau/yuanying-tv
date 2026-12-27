import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/widgets/content_grid.dart';

class _Memory implements FeedStorage {
  final data = <String, Map<String, dynamic>>{};
  @override
  Future<Map<String, dynamic>?> read(String provider, String key) async => data['$provider|$key'];
  @override
  Future<void> write(String provider, String key, Map<String, dynamic> value) async => data['$provider|$key'] = value;
}

class _Api extends ContentFeedApi {
  bool down = true;
  int calls = 0;
  @override
  String get provider => 'douban';
  @override
  Future<FeedPage> fetch(FeedRequest request, int page) async {
    calls++;
    if (down) throw const SocketException('down');
    return FeedPage([ContentItem.fromJson(_item)], false);
  }
}

const _item = {'contentId': 'douban:1', 'title': '某剧', 'type': 'tv', 'isTv': true, 'providerIds': {'douban': '1'}};

void main() {
  test('a filter someone chose is asked for even after earlier failures', () async {
    final api = _Api();
    final feed = ContentFeed(api, storage: _Memory(), brisbaneDaily: true, queueForcedRefresh: true,
        request: const FeedRequest('filters', {'era': 'a'}));
    await feed.refresh();
    expect(api.calls, 1);
    expect(feed.error, isNotNull);
    await feed.refresh();
    expect(api.calls, 1, reason: 'automatic updates still wait');
    api.down = false;
    await feed.select(const FeedRequest('filters', {'era': 'b'}), asked: true);
    expect(feed.items.length, 1);
    await feed.select(const FeedRequest('filters', {'era': 'a'}), asked: true);
    expect(feed.items.length, 1);
    feed.dispose();
  });

  testWidgets('a wall that could not be loaded says so and OK tries again; an empty one stays as it was', (tester) async {
    String? error = 'x';
    var refreshed = 0;
    final changes = ValueNotifier(0);
    await tester.pumpWidget(MaterialApp(home: ContentGridPage(title: '全部电视剧', listenable: changes, items: () => [],
        hasMore: () => false, loading: () => false, loadMore: () async {}, onOpen: (_) async {},
        error: () => error, refresh: () async { refreshed++; })));
    await tester.pumpAndSettle();
    expect(find.text('这次没有取到内容，按确定键重试'), findsOneWidget);
    expect(find.text('x'), findsNothing);
    await tester.tap(find.text('这次没有取到内容，按确定键重试'));
    await tester.pumpAndSettle();
    expect(refreshed, 1);
    error = null;
    changes.value++;
    await tester.pumpAndSettle();
    expect(find.text('此条件下暂无内容，请调整筛选或返回重试'), findsOneWidget);
  });
}
