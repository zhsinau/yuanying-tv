import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/season_title.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/providers/douban_feed.dart';
import 'package:flauncher/providers/metadata_search.dart';
import 'dart:convert';

const _fixture = r'''{"subjects": {"items": [{"layout": "subject", "target_type": "tv", "type_name": "电视剧", "target": {"id": "35656136", "title": "五十公里桃花坞2", "year": "2022", "card_subtitle": "中国大陆 / 真人秀 / 池源 谢涤葵 / 宋丹丹 董璇", "cover_url": "https://qnmob3-sign.doubanio.com/view/photo/large/public/p2874271435.jpg?sa_cv=3723433ee7026fa6043f94034cc5dced&sa_ct=6b27a3f7&imageView2/0/q/80/w/9999/h/120/format/jpg"}}, {"layout": "subject", "target_type": "tv", "type_name": "电视剧", "target": {"id": "35236744", "title": "五十公里桃花坞", "year": "2021", "card_subtitle": "中国大陆 / 真人秀 / 宋丹丹 舒淇", "cover_url": "https://qnmob3-sign.doubanio.com/view/photo/large/public/p2651378827.jpg?sa_cv=a6156fd12e369b48816b39d998983265&sa_ct=6b27a3f7&imageView2/0/q/80/w/9999/h/120/format/jpg"}}, {"layout": "subject", "target_type": "tv", "type_name": "电视剧", "target": {"id": "37814472", "title": "五十公里桃花坞6", "year": "2026", "card_subtitle": "中国大陆 / 真人秀 / 周涛 袁咏仪", "cover_url": "https://qnmob3-sign.doubanio.com/view/photo/large/public/p2932210378.jpg?sa_cv=3522c028250eb49d3279778932141a67&sa_ct=6b27a3f7&imageView2/0/q/80/w/9999/h/120/format/jpg"}}, {"layout": "subject", "target_type": "tv", "type_name": "电视剧", "target": {"id": "36540855", "title": "五十公里桃花坞4", "year": "2024", "card_subtitle": "中国大陆 / 真人秀 / 池源 谢涤葵 / 张国立 宋丹丹", "cover_url": "https://qnmob3-sign.doubanio.com/view/photo/large/public/p2908169638.jpg?sa_cv=1ac0f6b927e0437e7e7d1ae827019394&sa_ct=6b27a3f7&imageView2/0/q/80/w/9999/h/120/format/jpg"}}, {"layout": "subject", "target_type": "tv", "type_name": "电视剧", "target": {"id": "36145316", "title": "五十公里桃花坞3", "year": "2023", "card_subtitle": "中国大陆 / 真人秀 / 池源 谢涤葵 / 张国立 宋丹丹", "cover_url": "https://qnmob3-sign.doubanio.com/view/photo/large/public/p2896295296.jpg?sa_cv=e59800b18ed755d1f88ccaf11a9356d3&sa_ct=6b27a3f7&imageView2/0/q/80/w/9999/h/120/format/jpg"}}, {"layout": "subject", "target_type": "tv", "type_name": "电视剧", "target": {"id": "37078952", "title": "五十公里桃花坞5", "year": "2025", "card_subtitle": "中国大陆 / 真人秀 / 谢涤葵 徐晴 / 汪峰 宁静", "cover_url": "https://qnmob3-sign.doubanio.com/view/photo/large/public/p2921695101.jpg?sa_cv=c5d33bdc45cb054e3bba93dbdd155b71&sa_ct=6b27a3f7&imageView2/0/q/80/w/9999/h/120/format/jpg"}}, {"layout": "subject", "target_type": "tv", "type_name": "电视剧", "target": {"id": "39020521", "title": "五十公里桃花坞7", "year": "2027", "card_subtitle": "中国大陆", "cover_url": "https://qnmob3-sign.doubanio.com/view/photo/large/public/p2937194635.jpg?sa_cv=a953346034d20e3fccb864c3cced27e7&sa_ct=6b27a3f7&imageView2/0/q/80/w/9999/h/120/format/jpg"}}, {"layout": "subject", "target_type": "tv", "type_name": "电视剧", "target": {"id": "1", "title": "某剧", "year": "2024", "card_subtitle": "中国大陆 / 剧情 / 导演 / 主演", "cover_url": "https://img/x.jpg?sa=1&imageView2/0/q/80/w/9999/h/120/format/jpg"}}]}}''';

class _Fixed extends PublicJsonClient {
  Uri? last;
  @override
  Future<Map<String, dynamic>> get(Uri uri, {required String referer}) async {
    last = uri;
    return Map<String, dynamic>.from(jsonDecode(_fixture) as Map);
  }
}

ContentItem _tmdb(String title, {bool tv = true, String date = '2021-01-01'}) =>
    ContentItem(overview: '', originalTitle: '', id: 'tmdb:$title', isTv: tv, title: title, date: date);

void main() {
  test('season number from a title', () {
    expect(titleSeasonNumber('五十公里桃花坞6'), 6);
    expect(titleSeasonNumber('现在就出发 第四季'), 4);
    expect(titleSeasonNumber('喜人奇妙夜3'), 3);
    expect(titleSeasonNumber('奔跑吧 第十季'), 10);
    for (final t in ['披荆斩棘2026', '1917', '五十公里桃花坞', '奔跑吧·大湾区篇', '2046']) {
      expect(titleSeasonNumber(t), isNull, reason: t);
    }
  });

  test('base title without the season', () {
    expect(seasonBaseTitle('五十公里桃花坞6'), '五十公里桃花坞');
    expect(seasonBaseTitle('骑有此理 第四季'), '骑有此理');
    expect(seasonBaseTitle('五十公里桃花坞'), isNull);
    expect(SmartPreparationService.stripSeason('Show Season 2'), 'Show');
  });

  test('Douban search lists every season as its own variety entry', () async {
    final client = _Fixed();
    final api = DoubanFeedApi(client: client);
    final items = await api.search('五十公里桃花坞', 'variety');
    expect(client.last!.path, endsWith('/search/subjects'));
    expect(client.last!.queryParameters['count'], '20');
    final seasons = items.where((i) => i.title.startsWith('五十公里桃花坞')).toList();
    expect(seasons, hasLength(7));
    expect(seasons.every((i) => i.contentType == 'variety'), isTrue);
    final six = seasons.singleWhere((i) => i.title == '五十公里桃花坞6');
    expect(six.id, 'douban:37814472');
    expect(six.year, '2026');
    expect(six.genres, contains('真人秀'));
    expect(six.poster.toString(), isNot(contains('h/120')));
    expect(six.poster.toString(), 'https://img9.doubanio.com/view/photo/m_ratio_poster/public/p2932210378.jpg');
    expect(items.last.title, '某剧'); // varieties first
    expect(await api.search('五十公里桃花坞', 'movie'), isEmpty);
    final tv = await api.search('五十公里桃花坞', 'tv');
    expect(tv.map((i) => i.title), ['某剧']);
  });

  test('Douban seasons replace the TMDB whole-series entry', () {
    final douban = [
      ContentItem(overview: '', originalTitle: '', id: 'douban:1', isTv: true, title: '五十公里桃花坞', date: '2021'),
      ContentItem(overview: '', originalTitle: '', id: 'douban:6', isTv: true, title: '五十公里桃花坞6', date: '2026'),
    ];
    final tmdb = MetadataPage([_tmdb('五十公里桃花坞'), _tmdb('Severance')], hasMore: true);
    final merged = mergeDoubanFirst(douban, tmdb, 1);
    expect(merged.items.map((i) => i.title), ['五十公里桃花坞', '五十公里桃花坞6', 'Severance']);
    expect(merged.hasMore, isTrue);
    expect(mergeDoubanFirst(const [], tmdb, 1).items, hasLength(2));
    expect(mergeDoubanFirst(douban, tmdb, 2).items.map((i) => i.title), ['五十公里桃花坞', 'Severance']);
  });

  test('Douban answers when TMDB has no key; a refusal of Douban is named, not the missing key', () async {
    final douban = [ContentItem(overview: '', originalTitle: '', id: 'douban:6', isTv: true, title: '五十公里桃花坞6', date: '2026')];
    final noKey = doubanFirstLookup((q, t, p, c) async => throw const MetadataFailure('auth'),
        (q, t) async => douban);
    final page = await noKey('五十公里桃花坞', 'variety', 1, MetadataCancellation());
    expect(page.items.single.title, '五十公里桃花坞6');
    final none = doubanFirstLookup((q, t, p, c) async => throw const MetadataFailure('auth'),
        (q, t) async => throw Exception('douban down'));
    final tmdbOnly = doubanFirstLookup((q, t, p, c) async => MetadataPage([_tmdb('Severance')]),
        (q, t) async => throw Exception('douban down'));
    expect((await tmdbOnly('x', 'variety', 1, MetadataCancellation())).partial, isTrue);
    final both = doubanFirstLookup((q, t, p, c) async => MetadataPage([_tmdb('Severance')]),
        (q, t) async => douban);
    expect((await both('x', 'variety', 1, MetadataCancellation())).partial, isFalse);
    expect(() => none('x', 'variety', 1, MetadataCancellation()),
        throwsA(isA<MetadataFailure>().having((e) => e.kind, 'kind', 'douban')));
  });
}
