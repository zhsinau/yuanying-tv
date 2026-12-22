import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:transparent_image/transparent_image.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/providers/poster_cache.dart';
import 'support/wait.dart';

ContentItem item(String id) =>
    ContentItem(id: id, isTv: false, title: '标题$id', overview: '', date: '2026');

class _Storage implements FeedStorage {
  final data = <String, Map<String, dynamic>>{};
  int reads = 0;
  @override
  Future<Map<String, dynamic>?> read(String provider, String key) async {
    reads++;
    return data[key];
  }

  @override
  Future<void> write(
          String provider, String key, Map<String, dynamic> value) async =>
      data[key] = value;
}

class _Api implements ContentFeedApi {
  int calls = 0;
  @override
  String get provider => 'fake';
  @override
  Future<FeedPage> fetch(FeedRequest request, int page) async {
    calls++;
    return FeedPage([for (var i = 0; i < 30; i++) item('$page-$i')], page < 4);
  }

  @override
  Future<ContentItem> detail(ContentItem item) async => item;
}

void main() {
  test('returning to a current list neither re-reads it nor rebuilds the page',
      () async {
    final storage = _Storage(), api = _Api();
    var now = DateTime(2026, 12, 22, 10);
    final feed = ContentFeed(api,
        storage: storage, brisbaneDaily: true, clock: () => now);
    await feed.refresh();
    final reads = storage.reads;
    var notified = 0;
    feed.addListener(() => notified++);
    await feed.refresh();
    expect((storage.reads, notified, api.calls), (reads, 0, 1));
    await feed.refresh(force: true);
    expect(api.calls, 2);
    now = now.add(const Duration(days: 1));
    await feed.refresh();
    expect(api.calls, 3);
    feed.dispose();
  });

  test('pages loaded by another feed of the same list are picked up', () async {
    final storage = _Storage(), api = _Api();
    final a = ContentFeed(api, storage: storage, brisbaneDaily: true);
    final b = ContentFeed(api, storage: storage, brisbaneDaily: true);
    await a.refresh();
    await b.refresh();
    await b.loadMore();
    expect(a.items.length, 30);
    await a.refresh();
    expect(a.items.length, 60);
    a.dispose();
    b.dispose();
  });

  test('a long list survives the background write and read', () async {
    final folder = await Directory.systemTemp.createTemp('launcher-feed-');
    final storage = FileFeedStorage(directory: () async => folder);
    try {
      final items = [for (var i = 0; i < 400; i++) item('$i').toJson()];
      await storage.write('fake', 'k', {'page': 9, 'items': items});
      final back = await storage.read('fake', 'k');
      expect(back!['page'], 9);
      expect((back['items'] as List).length, 400);
      expect(ContentItem.fromJson(Map<String, dynamic>.from(back['items'][399]))
          .title, '标题399');
    } finally {
      await deleteWhenReleased(folder);
    }
  });

  test('saved posters skip the download queue and the newest request goes first',
      () async {
    final folder = await Directory.systemTemp.createTemp('launcher-artwork-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final order = <String>[];
    final gate = Completer<void>();
    server.listen((request) async {
      order.add(request.uri.pathSegments.last);
      if (request.uri.path.contains('slow')) await gate.future;
      request.response.add(kTransparentImage);
      await request.response.close();
    });
    Uri uri(String name) => Uri.http('127.0.0.1:${server.port}', '/p/$name.png');
    PosterCache open() => PosterCache(
        directory: () async => folder, allowedHosts: {'127.0.0.1'});
    final first = open(), cache = open();
    try {
      await first.load(uri('saved'));
      order.clear();
      final slow = [for (var i = 0; i < 3; i++) cache.load(uri('slow$i'))];
      while (order.length < 3) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final queued = <Future>[];
      for (final name in ['old', 'middle', 'new']) {
        queued.add(cache.load(uri(name)));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      // All three slots are stuck, yet a poster on disk still appears.
      expect(await cache.load(uri('saved')).timeout(const Duration(seconds: 2)),
          kTransparentImage);
      expect(order.length, 3);
      gate.complete();
      await Future.wait([...slow, ...queued]);
      expect(order[3], 'new.png');
    } finally {
      if (!gate.isCompleted) gate.complete();
      first.close();
      cache.close();
      await server.close(force: true);
      await deleteWhenReleased(folder);
    }
  });

  test('pages saved as encoded text read back complete and in order', () async {
    final folder = await Directory.systemTemp.createTemp('launcher-feed-');
    try {
      ContentFeed open() => ContentFeed(_Api(),
          storage: FileFeedStorage(directory: () async => folder),
          brisbaneDaily: true);
      final a = open();
      await a.refresh();
      await a.loadMore();
      await a.loadMore();
      final b = open();
      await b.refresh();
      expect(b.page, 3);
      expect(b.items.map((i) => i.toJson()), a.items.map((i) => i.toJson()));
      await b.loadMore();
      expect((b.items.length, b.hasMore), (120, false));
      final c = open();
      await c.refresh();
      expect((c.items.length, c.hasMore), (120, false));
      for (final f in [a, b, c]) f.dispose();
    } finally {
      await deleteWhenReleased(folder);
    }
  });
}
