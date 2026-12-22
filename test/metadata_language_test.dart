import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/discovery_media.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/providers/tmdb_mapper.dart';

void main() {
  test('Chinese metadata and artwork win independently of rating provider', () {
    final localized = localizeTmdbDetail({
      'id': 1,
      'title': 'English title',
      'overview': 'English synopsis',
      'original_title': 'Original',
      'original_language': 'en',
      'vote_average': 8.1,
      'genres': [
        {'id': 18, 'name': '剧情'}
      ],
      'translations': {
        'translations': [
          {
            'iso_639_1': 'zh',
            'iso_3166_1': 'CN',
            'data': {'title': '中文片名', 'overview': '简体中文简介'}
          }
        ]
      },
      'images': {
        'posters': [
          {'iso_639_1': 'en', 'file_path': '/english.jpg'},
          {'iso_639_1': 'zh', 'file_path': '/chinese.jpg'}
        ]
      },
    });
    final media = TmdbMapper.fromJson(localized);
    expect(media.title, '中文片名');
    expect(media.overview, '简体中文简介');
    expect(media.poster!.path, '/t/p/w500/chinese.jpg');
    expect(media.genres, ['剧情']);
    expect(ContentItem.fromJson(media.toJson()).genres, ['剧情']);
  });

  test('fallback is per field and never replaces an available Chinese title',
      () {
    final localized = localizeTmdbDetail({
      'title': '中文片名',
      'overview': '',
      'original_language': 'ja',
      'translations': {
        'translations': [
          {
            'iso_639_1': 'zh',
            'iso_3166_1': 'CN',
            'data': {'title': '中文片名', 'overview': ''}
          },
          {
            'iso_639_1': 'en',
            'iso_3166_1': 'US',
            'data': {'title': 'English', 'overview': 'Fallback synopsis'}
          }
        ]
      },
      'images': {
        'posters': [
          {'iso_639_1': 'en', 'file_path': '/english.jpg'}
        ]
      },
    });
    expect(localized['title'], '中文片名');
    expect(localized['overview'], 'Fallback synopsis');
    expect(localized['poster_path'], '/english.jpg');
  });
}
