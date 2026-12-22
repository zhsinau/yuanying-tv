import '../models/content_item.dart';
import '../models/provider_catalog.dart';
import 'content_feed.dart';
import '../playback/season_title.dart';

const doubanMenu = ProviderMenu('douban', [
  ProviderColumn('popular', '热门'),
  ProviderColumn('movies', '电影'),
  ProviderColumn('tv', '电视剧'),
  ProviderColumn('variety', '综艺'),
  ProviderColumn('domestic', '国产剧'),
  ProviderColumn('animation', '动画'),
  ProviderColumn('documentary', '纪录片'),
], [
  'popular',
  'movies',
  'tv',
  'variety'
]);

class DoubanFeedApi implements ContentFeedApi {
  final PublicJsonClient client;
  /// Search has its own connections: the feed client allows two per host,
  /// and feed pages loading behind the search page must not delay it.
  final PublicJsonClient searchClient;
  DoubanFeedApi({PublicJsonClient? client})
      : client = client ?? PublicJsonClient(),
        searchClient = client ?? PublicJsonClient();
  @override
  String get provider => 'douban';
  Future<Map<String, dynamic>> _get(String path, Map<String, String> params) =>
      client.get(Uri.https('m.douban.com', '/rexxar/api/v2/$path', params),
          referer: 'https://movie.douban.com/');
  @override
  Future<FeedPage> fetch(FeedRequest request, int page) async {
    final start = (page - 1) * 20;
    Map<String, dynamic> data;
    if (request.column == 'theatrical') {
      data = await _get('subject_collection/movie_showing/items', {
        'start': '$start', 'count': '20',
      });
    } else if (request.column == 'filters') {
      final type = request.filters['type'] ?? '电影';
      final tags = [
        type,
        for (final key in ['genre', 'region', 'era'])
          if ((request.filters[key] ?? '').isNotEmpty) request.filters[key]!
      ];
      data = await _get('${type == '电影' ? 'movie' : 'tv'}/recommend', {
        'tags': tags.join(','),
        'sort': request.filters['sort'] ?? 'U',
        'score_range': '${request.filters['score'] ?? '0'},10',
        'start': '$start',
        'count': '20',
      });
    } else {
      final tv = !['popular', 'movies'].contains(request.column);
      data = await _get('subject/recent_hot/${tv ? 'tv' : 'movie'}', {
        'start': '$start',
        'limit': '20',
        if (tv) 'category': request.column == 'variety' ? 'show' : 'tv',
        if (tv)
          'type': switch (request.column) {
            'variety' => 'show',
            'domestic' => 'tv_domestic',
            'animation' => 'tv_animation',
            'documentary' => 'tv_documentary',
            _ => 'tv',
          },
      });
    }
    final entries = ((data['items'] ?? data['subject_collection_items']) as List? ?? []).whereType<Map>();
    final items = entries.map((entry) {
      final item = mapItem(entry);
      if (request.column == 'variety' || request.filters['type'] == '综艺') {
        return ContentItem.fromJson({
          ...item.toJson(),
          'type': 'variety',
          'isTv': true,
          'genres': {...item.genres, '综艺'}.toList()
        });
      }
      return item;
    }).toList();
    final total = (data['total'] as num?)?.toInt();
    return FeedPage(items,
        total != null ? start + items.length < total : items.length == 20);
  }

  /// Douban search, one entry per season ("五十公里桃花坞6"). The older
  /// `search` endpoint stops at five rows and misses seasons.
  Future<List<ContentItem>> search(String query, String type) async {
    final data = await searchClient.get(
        Uri.https('m.douban.com', '/rexxar/api/v2/search/subjects',
            {'q': query, 'start': '0', 'count': '20'}),
        referer: 'https://movie.douban.com/');
    final rows = ((data['subjects'] as Map?)?['items'] as List? ?? []).whereType<Map>();
    final out = <ContentItem>[];
    final varietyBases = <String>{};
    for (final r in rows) {
      final kind = r['target_type'];
      final t = r['target'];
      if (t is! Map || (kind != 'tv' && kind != 'movie')) continue;
      if (type == 'movie' && kind != 'movie') continue;
      if ((type == 'tv' || type == 'variety') && kind != 'tv') continue;
      // card_subtitle: "中国大陆 / 真人秀 / 导演 / 主演"; the last part is cast.
      final parts = '${t['card_subtitle'] ?? ''}'.split(' / ');
      final genres = parts.length > 1
          ? parts[1].split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList()
          : <String>[];
      final variety = kind == 'tv' && genres.any((g) => const ['真人秀', '脱口秀', '综艺'].contains(g));
      if (variety) varietyBases.add(seasonBaseTitle('${t['title'] ?? ''}') ?? '${t['title'] ?? ''}'.trim());
      if (type == 'tv' && variety) continue;
      var item = mapItem({...t, 'type': kind, 'genres': genres, 'cover_url': searchCover('${t['cover_url'] ?? ''}')});
      if (variety) {
        item = ContentItem.fromJson({...item.toJson(), 'type': 'variety', 'isTv': true,
          'genres': {...item.genres, '综艺'}.toList()});
      }
      if (item.title.trim().isNotEmpty) out.add(item);
    }
    // A new season often has no genre yet ("五十公里桃花坞7": "中国大陆"); it
    // is a variety show when an earlier season of the same name is one.
    for (var n = 0; n < out.length; n++) {
      final i = out[n];
      if (i.contentType != 'tv' || i.genres.isNotEmpty ||
          !varietyBases.contains(seasonBaseTitle(i.title) ?? i.title.trim())) continue;
      if (type == 'tv') { out.removeAt(n--); continue; }
      out[n] = ContentItem.fromJson({...i.toJson(), 'type': 'variety', 'isTv': true, 'genres': ['综艺']});
    }
    if (type == 'variety') {
      out.sort((a, b) => (b.contentType == 'variety' ? 1 : 0).compareTo(a.contentType == 'variety' ? 1 : 0));
    }
    return out;
  }

  /// Search covers come from a signed host the poster cache does not load,
  /// sized 120 px high. The same photo id on the regular image host is the
  /// poster size the Douban feeds use.
  static String searchCover(String url) {
    final id = RegExp(r'/public/(p\d+)\.(?:jpg|webp|png)').firstMatch(url)?[1];
    return id == null ? url : 'https://img9.doubanio.com/view/photo/m_ratio_poster/public/$id.jpg';
  }

  static ContentItem mapItem(Map data, {String? verifiedDetailSubject}) {
    List<String> strings(String field) =>
        (data[field] as List? ?? []).whereType<String>().toList();
    List<String> people(String field) => (data[field] as List? ?? [])
        .whereType<Map>()
        .map((entry) => '${entry['name'] ?? ''}')
        .where((name) => name.isNotEmpty)
        .toList();
    final subtitle = '${data['card_subtitle'] ?? ''}'.split(' / ');
    final year = '${data['year'] ?? (subtitle.isEmpty ? '' : subtitle.first)}';
    final rating = data['rating'] as Map? ?? {};
    final cover = data['cover'] as Map?;
    final image = (cover?['image'] as Map?)?['large'] as Map?;
    final picture = data['pic'] as Map?;
    final poster = data['cover_url'] ?? picture?['large'] ?? image?['url'];
    final duration = strings('durations').firstOrNull;
    // The current Douban detail endpoint uses singular pubdate. Older cached
    // fixtures may still carry pubdates; both are explicit regional dates.
    final releaseDates = strings('pubdate').isNotEmpty ? strings('pubdate') : strings('pubdates');
    final mainlandDates = releaseDates.where((d) => d.contains('中国大陆') &&
        !RegExp(r'网络|电视|流媒体').hasMatch(d) &&
        RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(d)).toList()..sort();
    return ContentItem(
      id: 'douban:${data['id']}',
      isTv: data['type'] == 'tv',
      title: '${data['title'] ?? ''}',
      originalTitle: '${data['original_title'] ?? ''}',
      overview: '${data['intro'] ?? data['summary'] ?? ''}',
      date: RegExp(r'^\d{4}').hasMatch(year) ? year.substring(0, 4) : '',
      genres: strings('genres').isNotEmpty
          ? strings('genres')
          : (subtitle.length > 2
              ? subtitle.last
                  .split(RegExp(r'[,，\s]+'))
                  .where((s) => s.isNotEmpty)
                  .toList()
              : const []),
      countries: strings('countries'),
      directors: people('directors'),
      cast: people('actors'),
      runtimeMinutes: duration == null
          ? null
          : int.tryParse(RegExp(r'\d+').firstMatch(duration)?.group(0) ?? ''),
      ratings: [(rating['value'] as num?)?.toDouble() ?? 0]
          .where((value) => value > 0)
          .map((value) => ContentRating('Douban', value,
              votes: (rating['count'] as num?)?.toInt() ?? 0))
          .toList(),
      popularity: {
        if(verifiedDetailSubject != null && '${data['id']}'==verifiedDetailSubject && data['type']=='tv' && data['episodes_count'] is int && data['episodes_count']>0 && data['episodes_count']<=5000) ...{
          'totalEpisodes':'${data['episodes_count']}', 'episodeCountSubject':verifiedDetailSubject, 'episodeCountSource':'douban-detail:episodes_count',
        },
        // Douban detail text such as "24集全" or "更新至11集"; used only to decide
        // whether a finished series still needs automatic resource discovery.
        if(verifiedDetailSubject != null && '${data['id']}'==verifiedDetailSubject && data['type']=='tv' && data['episodes_info'] is String && (data['episodes_info'] as String).trim().isNotEmpty) ...{
          'episodesInfo':(data['episodes_info'] as String).trim(), 'episodesInfoSubject':verifiedDetailSubject,
        },
        if (mainlandDates.isNotEmpty && data['webisode'] != true)
          'chinaReleaseDate': mainlandDates.first.substring(0,10),
        if(mainlandDates.isNotEmpty&&data['webisode']!=true)
          'chinaReleaseEvidence':'douban:中国大陆:theatrical:earliest',
      },
      providerIds: {'douban': '${data['id']}'},
      poster: poster is String ? Uri.tryParse(poster) : null,
    );
  }

  @override
  Future<ContentItem> detail(ContentItem item) async {
    final data = await _get(
        '${item.isTv ? 'tv' : 'movie'}/${item.providerIds['douban']}', {});
    if('${data['id']}'!=item.providerIds['douban']) throw const FormatException('Douban subject identity mismatch');
    return mapItem({...data, 'type': item.isTv ? 'tv' : 'movie'},verifiedDetailSubject:item.contentType=='tv'?item.providerIds['douban']:null);
  }
}

