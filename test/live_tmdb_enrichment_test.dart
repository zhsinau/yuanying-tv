import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/discovery_media.dart';
import 'package:flauncher/providers/discovery_service.dart';

void main() {
  const token = String.fromEnvironment('TMDB_READ_TOKEN');
  test('TMDB page two and conservative native-metadata enrichment work live',
      () async {
    final api = TmdbApi();
    try {
      final items = await api.fetchPage(DiscoveryCategory.topRated, token, 2);
      expect(items, isNotEmpty);
      expect(items.every((item) => !item.isTv && item.title.isNotEmpty), true);
      const native = ContentItem(
          id: 'douban:26752088',
          isTv: false,
          title: '我不是药神',
          overview: '保留原生简介',
          date: '2018',
          providerIds: {'douban': '26752088'},
          ratings: [ContentRating('Douban', 9.0)]);
      final result = await api.enrich(native, token);
      expect(result.title, native.title);
      expect(result.overview, native.overview);
      expect(result.providerIds['douban'], native.providerIds['douban']);
      expect(result.providerIds['tmdb'], isNotNull);
      expect(result.runtimeMinutes, greaterThan(0));
      expect(result.ratings.first.provider, 'Douban');
      expect(result.ratings.any((rating) => rating.provider == 'TMDB'), true);
    } finally {
      api.close();
    }
  }, skip: token.isEmpty, timeout: const Timeout(Duration(minutes: 2)));
}
