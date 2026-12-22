import '../models/content_item.dart';
import '../models/provider_catalog.dart';
import 'content_feed.dart';

const bilibiliMenu = ProviderMenu('bilibili', [
  ProviderColumn('recommendations', '推荐'),
  ProviderColumn('popular', '热门'),
  ProviderColumn('animation', '番剧/国创'),
  ProviderColumn('film', '影视'),
  ProviderColumn('documentary', '纪录片'),
], [
  'recommendations',
  'popular',
  'animation',
  'film',
  'documentary'
]);

class BilibiliFeedApi implements ContentFeedApi {
  final PublicJsonClient client;
  BilibiliFeedApi({PublicJsonClient? client})
      : client = client ?? PublicJsonClient();
  @override
  String get provider => 'bilibili';
  Future<Map<String, dynamic>> _get(
      String path, Map<String, String> params) async {
    final result = await client.get(Uri.https('api.bilibili.com', path, params),
        referer: 'https://www.bilibili.com/');
    if (result['code'] != 0)
      throw const FormatException('Bilibili unavailable');
    return Map<String, dynamic>.from(result['data'] as Map);
  }

  @override
  Future<FeedPage> fetch(FeedRequest request, int page) async {
    final column = request.column;
    if (column == 'popular') {
      final data =
          await _get('/x/web-interface/popular', {'pn': '$page', 'ps': '20'});
      final raw = data['list'] as List? ?? [];
      final items = raw.whereType<Map>().map(mapVideo).toList();
      return FeedPage(items, data['no_more'] != true && items.length == 20);
    }
    final types = switch (column) {
      'animation' => [1, 4],
      'film' => [2, 5],
      'documentary' => [3],
      _ => throw ArgumentError('Unsupported column'),
    };
    final groups =
        await Future.wait(types.map((type) => _get('/pgc/season/index/result', {
              'season_type': '$type',
              'type': '1',
              'page': '$page',
              'pagesize': '20',
              'order': request.filters['sort'] ?? '2',
              'sort': '0',
            })));
    final items = <ContentItem>[];
    for (final data in groups) {
      items.addAll(
          (data['list'] as List? ?? []).whereType<Map>().map(mapSeason));
    }
    return FeedPage(
        items,
        groups
            .any((data) => data['has_next'] == 1 || data['has_next'] == true));
  }

  static Uri? _image(dynamic value) {
    if (value is! String || value.isEmpty) return null;
    final uri = Uri.tryParse(value.startsWith('//') ? 'https:$value' : value);
    return uri?.scheme == 'http' ? uri!.replace(scheme: 'https') : uri;
  }

  static ContentItem mapVideo(Map data) => ContentItem(
        id: 'bilibili:av${data['aid']}',
        isTv: false,
        kind: 'video',
        title: '${data['title'] ?? ''}',
        overview: '${data['desc'] ?? ''}',
        date: '',
        poster: _image(data['pic']),
        popularity: {
          if ((data['stat'] as Map?)?['view'] != null)
            'Bilibili': '播放 ${(data['stat'] as Map)['view']}'
        },
        providerIds: {
          'bilibili': 'av${data['aid']}',
          'bilibiliAid': '${data['aid']}',
          if (data['cid'] != null) 'bilibiliCid': '${data['cid']}',
          if (data['bvid'] is String) 'bilibiliBvid': data['bvid'] as String
        },
      );
  static ContentItem mapSeason(Map data) {
    final score = double.tryParse('${data['score'] ?? ''}');
    final first = data['first_ep'] as Map?;
    return ContentItem(
      id: 'bilibili:ss${data['season_id']}',
      isTv: data['season_type'] != 2,
      kind: switch (data['season_type']) {
        2 => 'movie',
        3 => 'documentary',
        1 || 4 => 'animation',
        7 => 'variety',
        _ => 'tv',
      },
      title: '${data['title'] ?? ''}',
      overview: '${data['subTitle'] ?? ''}',
      date: '',
      poster: _image(data['cover']),
      popularity: {
        if (data['order'] is String) 'Bilibili': data['order'] as String
      },
      ratings:
          score == null || score <= 0 ? [] : [ContentRating('Bilibili', score)],
      providerIds: {
        'bilibili': 'ss${data['season_id']}',
        'bilibiliSeason': '${data['season_id']}',
        if (first?['ep_id'] != null) 'bilibiliEpisode': '${first!['ep_id']}',
        if (data['link'] is String) 'bilibiliLink': data['link'] as String,
      },
    );
  }

  @override
  Future<ContentItem> detail(ContentItem item) async => item;
}
