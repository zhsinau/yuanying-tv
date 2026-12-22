import '../models/content_item.dart';

/// TMDB transport data is normalized here, not in the shared model.
class TmdbMapper {
  static String? trailerId(Map<String, dynamic> data) {
    final videos = ((data['videos'] as Map?)?['results'] as List? ?? []).whereType<Map>().where((v) => v['site'] == 'YouTube' && ['Trailer','Teaser'].contains(v['type']) && v['official'] == true && RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch('${v['key']}')).toList();
    int rank(Map v) => (v['type']=='Trailer'?10:0)+(['zh','cn'].contains(v['iso_639_1'])?1:0);
    videos.sort((a,b) => rank(b).compareTo(rank(a)));
    return videos.firstOrNull?['key'] as String?;
  }

  static Uri? image(dynamic path, {String size = 'w500'}) =>
      path is String && path.startsWith('/')
          ? Uri.https('image.tmdb.org', '/t/p/$size$path')
          : null;

  static ContentItem fromJson(Map<String, dynamic> data, {bool isTv = false}) {
    final tv = data['media_type'] == 'tv' || isTv;
    final credits = data['credits'] as Map? ?? const {};
    final directors = (credits['crew'] as List? ?? const [])
        .whereType<Map>()
        .where((person) => person['job'] == 'Director')
        .map((person) =>
            (person['name'] ?? person['original_name'] ?? '').toString())
        .where((name) => name.isNotEmpty)
        .toSet()
        .toList();
    if (directors.isEmpty && tv) {
      directors.addAll((data['created_by'] as List? ?? const [])
          .whereType<Map>()
          .map((person) => (person['name'] ?? '').toString())
          .where((name) => name.isNotEmpty));
    }
    final names = (credits['cast'] as List? ?? const [])
        .whereType<Map>()
        .take(8)
        .map((person) =>
            (person['name'] ?? person['original_name'] ?? '').toString())
        .where((name) => name.isNotEmpty)
        .toList();
    final runtime =
        data['runtime'] ?? ((data['episode_run_time'] as List?)?.firstOrNull);
    final countries = (data['production_countries'] as List? ?? const [])
        .whereType<Map>()
        .map((country) =>
            countryNames[(country['iso_3166_1'] ?? '').toString()] ??
            (country['name'] ?? '').toString())
        .where((name) => name.isNotEmpty)
        .toList();
    if (countries.isEmpty)
      countries.addAll((data['origin_country'] as List? ?? const [])
          .map((code) => countryNames[code] ?? code.toString()));
    final id = data['id'].toString();
    final defaultPoster = image(data['fallback_poster_path']);
    return ContentItem(
        id: 'tmdb:${tv ? "tv" : "movie"}:$id',
        isTv: tv,
        providerIds: {
          'tmdb': id,
          if (trailerId(data) != null) 'youtubeTrailer': trailerId(data)!,
          if ((data['belongs_to_collection'] as Map?)?['id'] != null)
            'tmdbCollection': '${(data['belongs_to_collection'] as Map)['id']}'
        },
        title: [
          data[tv ? 'name' : 'title'],
          data[tv ? 'original_name' : 'original_title']
        ]
            .whereType<String>()
            .firstWhere((value) => value.trim().isNotEmpty, orElse: () => ''),
        trustedAliases: [
          for(final row in (((data['alternative_titles'] as Map?)?['titles'] ?? (data['alternative_titles'] as Map?)?['results']) as List? ?? []).whereType<Map>())
            if(row['title'] is String && (row['title'] as String).trim().isNotEmpty) (row['title'] as String).trim(),
          for(final row in ((data['translations'] as Map?)?['translations'] as List? ?? []).whereType<Map>())
            if(['zh','en'].contains(row['iso_639_1']) && row['data'] is Map)
              for(final name in [(row['data'] as Map)[tv?'name':'title']].whereType<String>()) if(name.trim().isNotEmpty) name.trim(),
        ].toSet().take(20).toList(),
        originalTitle:
            (data[tv ? 'original_name' : 'original_title'] ?? '').toString(),
        overview: (data['overview'] ?? '').toString(),
        date: (data[tv ? 'first_air_date' : 'release_date'] ?? '').toString(),
        ratings: [
          ContentRating('TMDB', (data['vote_average'] as num? ?? 0).toDouble(),
              votes: (data['vote_count'] as num? ?? 0).toInt())
        ],
        poster: image(data['poster_path']),
        backdrop: image(data['backdrop_path'], size: 'w780'),
        alternatePosters: [
          if (defaultPoster != null &&
              defaultPoster != image(data['poster_path']))
            defaultPoster
        ],
        genres: (data['genres'] as List? ?? const [])
            .map((genre) => genre is Map
                ? (genre['name'] ?? '').toString()
                : genre.toString())
            .where((name) => name.trim().isNotEmpty)
            .toList(),
        popularity: {'originalLanguage': (data['original_language'] ?? '').toString(),
          // Series completion (detail responses only); decides whether a finished
          // series still needs automatic resource discovery.
          if (tv && data['status'] is String) 'tmdbStatus': data['status'] as String,
          if (tv && data['number_of_seasons'] is int) 'tmdbSeasons': '${data['number_of_seasons']}',
          if (tv && data['number_of_episodes'] is int) 'tmdbEpisodes': '${data['number_of_episodes']}'},
        countries: countries,
        runtimeMinutes: runtime is num && runtime > 0 ? runtime.toInt() : null,
        directors: directors,
        cast: names);
  }

  static const countryNames = {
    'CN': '中国大陆',
    'TW': '中国台湾',
    'HK': '中国香港',
    'MO': '中国澳门',
    'US': '美国',
    'GB': '英国',
    'JP': '日本',
    'KR': '韩国',
    'FR': '法国',
    'DE': '德国',
    'CA': '加拿大',
    'AU': '澳大利亚',
    'IN': '印度',
    'TH': '泰国',
    'ES': '西班牙',
    'IT': '意大利',
    'RU': '俄罗斯',
    'NZ': '新西兰',
    'SG': '新加坡',
    'MY': '马来西亚',
    'BR': '巴西',
    'MX': '墨西哥',
    'SE': '瑞典',
    'DK': '丹麦',
    'NO': '挪威',
    'FI': '芬兰',
    'NL': '荷兰',
    'BE': '比利时',
    'IE': '爱尔兰'
  };
}

