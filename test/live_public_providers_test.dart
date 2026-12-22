import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/providers/douban_feed.dart';
import 'package:flauncher/providers/bilibili_feed.dart';
import 'package:flauncher/providers/poster_cache.dart';

void main() {
  test(
      'public native categories, server filters, detail, paging and artwork are usable',
      () async {
    final douban = DoubanFeedApi(), bili = BilibiliFeedApi();
    final folder =
        await Directory('../artwork-preview-cache/content-artwork-v2')
            .create(recursive: true);
    final cache = PosterCache(directory: () async => folder);
    final fixtures = <String, dynamic>{};
    try {
      for (final column in [
        'popular',
        'tv',
        'variety',
        'animation',
        'documentary',
        'domestic'
      ]) {
        final page = await douban.fetch(FeedRequest(column), 1);
        expect(page.items, isNotEmpty, reason: 'Douban $column');
        expect(
            page.items.every((item) =>
                item.title.isNotEmpty && item.providerIds['douban'] != null),
            true);
        fixtures['douban:$column'] =
            page.items.map((item) => item.toJson()).toList();
      }
      final filtered = await douban.fetch(
          const FeedRequest('filters', {
            'type': '电影',
            'genre': '剧情',
            'region': '中国大陆',
            'era': '2020年代',
            'score': '8',
            'sort': 'S'
          }),
          1);
      expect(filtered.items, isNotEmpty);
      expect(filtered.items.every((item) => item.rating >= 8), true);
      // Douban's native era tag includes rereleases while displaying original year.
      expect(
          filtered.items
              .where((item) => (int.tryParse(item.year) ?? 0) >= 2020)
              .length,
          greaterThan(filtered.items.length ~/ 2));
      final first =
          (await douban.fetch(const FeedRequest('popular'), 1)).items.first;
      final detail = await douban.detail(first);
      expect(detail.overview, isNotEmpty);
      expect(detail.cast, isNotEmpty);
      fixtures['douban:detail'] = detail.toJson();
      final artwork = [
        detail,
        ...(await douban.fetch(const FeedRequest('popular'), 1)).items.take(3)
      ];
      for (final column in ['popular', 'animation', 'film', 'documentary']) {
        final page = await bili.fetch(FeedRequest(column), 1);
        expect(page.items, isNotEmpty, reason: 'Bilibili $column');
        expect(
            page.items.every((item) =>
                item.title.isNotEmpty && item.providerIds['bilibili'] != null),
            true);
        fixtures['bilibili:$column'] =
            page.items.map((item) => item.toJson()).toList();
        if (column == 'documentary' || column == 'popular')
          artwork.addAll(page.items.take(3));
        if (column == 'documentary') {
          final second = await bili.fetch(FeedRequest(column), 2);
          expect(second.items, isNotEmpty);
          expect(second.items.first.id, isNot(page.items.first.id));
          expect(page.hasMore, true);
          expect(
              page.items
                  .every((item) => item.providerIds['bilibiliSeason'] != null),
              true);
        }
      }
      for (final item in artwork) {
        final bytes = await cache.load(item.poster!);
        final codec = await ui.instantiateImageCodec(bytes, targetWidth: 360);
        final frame = await codec.getNextFrame();
        expect(frame.image.width, greaterThan(0));
        frame.image.dispose();
        codec.dispose();
      }
      await File('../live-provider-fixtures.json')
          .writeAsString(jsonEncode(fixtures));
    } finally {
      douban.client.client.close(force: true);
      bili.client.client.close(force: true);
      cache.close();
    }
  },
      skip: !const bool.fromEnvironment('EXTERNAL_DISCOVERY_LIVE'),
      timeout: const Timeout(Duration(minutes: 4)));
}
