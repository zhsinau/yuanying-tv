import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/discovery_media.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/providers/poster_cache.dart';

void main() {
  const token = String.fromEnvironment('TMDB_READ_TOKEN');
  test('official TMDB endpoints return valid movie and TV metadata', () async {
    final api = TmdbApi();
    final folder =
        await Directory('../artwork-preview-cache/content-artwork-v2')
            .create(recursive: true);
    final cache = PosterCache(directory: () async => folder);
    final fixtures = <String, dynamic>{};
    try {
      for (final category in DiscoveryCategory.values) {
        final items = await api.fetch(category, token);
        fixtures[category.name] = items.map((item) => item.toJson()).toList();
        expect(items, isNotEmpty);
        expect(
            items.every((item) => item.title.isNotEmpty && item.poster != null),
            isTrue);
        expect(items.map((item) => item.key).toSet().length, items.length);
        expect(items.any((item) => item.genres.isNotEmpty), isTrue,
            reason:
                'Chinese detail enrichment must succeed, not silently use list data only');
        if (category == DiscoveryCategory.trending) {
          expect(items.any((item) => item.isTv), isTrue);
          expect(items.any((item) => !item.isTv), isTrue);
          for (final item in items.take(8)) {
            final bytes = await cache.load(item.poster!);
            final codec =
                await ui.instantiateImageCodec(bytes, targetWidth: 360);
            final frame = await codec.getNextFrame();
            expect(frame.image.width, greaterThan(0));
            expect(frame.image.height, greaterThan(0));
            frame.image.dispose();
            codec.dispose();
          }
        }
      }
    } finally {
      api.close();
      cache.close();
    }
    await File('../live-content-fixture.json')
        .writeAsString(jsonEncode(fixtures));
  }, skip: token.isEmpty, timeout: const Timeout(Duration(minutes: 3)));
}
