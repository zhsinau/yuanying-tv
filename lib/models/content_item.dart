/// Provider-independent movie/TV metadata. No provider response parsing in UI.
class ContentRating {
  final String provider;
  final double value;
  final int votes;
  const ContentRating(this.provider, this.value, {this.votes = 0});
  Map<String, dynamic> toJson() =>
      {'provider': provider, 'value': value, 'votes': votes};
  factory ContentRating.fromJson(Map<String, dynamic> data) => ContentRating(
      data['provider'] as String, (data['value'] as num).toDouble(),
      votes: (data['votes'] as num? ?? 0).toInt());
}

class ContentItem {
  final String id;
  final String? originatingProvider;
  // Old caches retain ownership in their provider-prefixed logical ID. Never
  // infer ownership from secondary provider IDs acquired during enrichment.
  String? get originProvider =>
      originatingProvider ??
      (id.startsWith('douban:')
          ? 'douban'
          : id.startsWith('tmdb:')
              ? 'tmdb'
              : null);
  ContentRating? get nativeRating {
    final owner = originProvider;
    if (owner == null || (providerIds[owner] ?? '').isEmpty) return null;
    return ratings
        .where((rating) =>
            rating.provider.toLowerCase() == owner &&
            rating.value.isFinite &&
            rating.value > 0 &&
            rating.value <= 10)
        .firstOrNull;
  }

  ContentItem nativeRatingsOnly() => ContentItem.fromJson({
        ...toJson(),
        'ratings': ratings
            .where((rating) => rating.provider.toLowerCase() == originProvider)
            .map((rating) => rating.toJson())
            .toList()
      });
  final bool isTv;
  final String? kind;
  String get contentType => kind ?? (isTv ? 'tv' : 'movie');
  final String title;
  final String originalTitle;
  /// Same-work aliases supplied only by trusted structured metadata.
  final List<String> trustedAliases;
  final String overview;
  final String date;
  final List<String> genres;
  final List<String> countries;
  final int? runtimeMinutes;
  final List<String> directors;
  final List<String> cast;
  final List<ContentRating> ratings;
  final Map<String, String> providerIds;
  final Uri? poster;
  final Uri? backdrop;
  final List<Uri> alternatePosters;
  final Map<String, String> popularity;
  // Feedback is recorded by For You for the active local profile.
  bool get supportsNotInterested => [
        'movie',
        'tv',
        'variety',
        'animation',
        'documentary'
      ].contains(contentType);

  const ContentItem(
      {required this.id,
      this.originatingProvider,
      required this.isTv,
      this.kind,
      required this.title,
      required this.overview,
      required this.date,
      this.originalTitle = '',
      this.trustedAliases = const [],
      this.genres = const [],
      this.countries = const [],
      this.runtimeMinutes,
      this.directors = const [],
      this.cast = const [],
      this.ratings = const [],
      this.providerIds = const {},
      this.poster,
      this.backdrop,
      this.alternatePosters = const [],
      this.popularity = const {}});
  String get key => id;
  String get year => date.length >= 4 ? date.substring(0, 4) : '';
  double get rating => ratings.isEmpty ? 0 : ratings.first.value;
  int get voteCount => ratings.isEmpty ? 0 : ratings.first.votes;

  Map<String, dynamic> toJson() => {
        'contentId': id,
        'originatingProvider': originProvider,
        'type': contentType,
        'isTv': isTv,
        'title': title,
        'originalTitle': originalTitle,
        'trustedAliases': trustedAliases,
        'description': overview,
        'date': date,
        'genres': genres,
        'countries': countries,
        'runtimeMinutes': runtimeMinutes,
        'directors': directors,
        'cast': cast,
        'ratings': ratings.map((rating) => rating.toJson()).toList(),
        'providerIds': providerIds,
        'popularity': popularity,
        'poster': poster?.toString(),
        'backdrop': backdrop?.toString(),
        'alternatePosters':
            alternatePosters.map((uri) => uri.toString()).toList(),
      };
  factory ContentItem.fromJson(Map<String, dynamic> data) {
    List<String> strings(String field) =>
        (data[field] as List? ?? const []).whereType<String>().toList();
    Uri? uri(String field) =>
        data[field] is String ? Uri.tryParse(data[field]) : null;
    return ContentItem(
        id: data['contentId'] as String,
        originatingProvider: data['originatingProvider'] as String?,
        isTv: data['isTv'] as bool? ?? data['type'] == 'tv',
        kind: data['type'] as String?,
        title: data['title'] as String? ?? '',
        originalTitle: data['originalTitle'] as String? ?? '',
        trustedAliases: strings('trustedAliases'),
        overview: data['description'] as String? ?? '',
        date: data['date'] as String? ?? '',
        genres: strings('genres'),
        countries: strings('countries'),
        runtimeMinutes: (data['runtimeMinutes'] as num?)?.toInt(),
        directors: strings('directors'),
        cast: strings('cast'),
        ratings: (data['ratings'] as List? ?? const [])
            .map((value) =>
                ContentRating.fromJson(Map<String, dynamic>.from(value)))
            .toList(),
        providerIds:
            Map<String, String>.from(data['providerIds'] as Map? ?? const {}),
        popularity:
            Map<String, String>.from(data['popularity'] as Map? ?? const {}),
        poster: uri('poster'),
        backdrop: uri('backdrop'),
        alternatePosters: strings('alternatePosters').map(Uri.parse).toList());
  }

  /// Native fields win. Enrichment may only add fields or additional sources.
  ContentItem fillMissing(ContentItem other) => ContentItem(
        id: id,
        originatingProvider: originProvider,
        isTv: isTv,
        kind: kind ?? (isTv == other.isTv ? other.kind : null),
        title: title.isEmpty ? other.title : title,
        originalTitle:
            originalTitle.isEmpty ? other.originalTitle : originalTitle,
        trustedAliases: {...trustedAliases,...other.trustedAliases}.toList(),
        overview: overview.isEmpty ? other.overview : overview,
        date: date.isEmpty ? other.date : date,
        genres: genres.isEmpty ? other.genres : genres,
        countries: countries.isEmpty ? other.countries : countries,
        runtimeMinutes: runtimeMinutes ?? other.runtimeMinutes,
        directors: directors.isEmpty ? other.directors : directors,
        cast: cast.isEmpty ? other.cast : cast,
        poster: poster ?? other.poster,
        backdrop: backdrop ?? other.backdrop,
        alternatePosters: alternatePosters,
        ratings: [
          ...ratings,
          ...other.ratings.where((rating) =>
              !ratings.any((native) => native.provider == rating.provider))
        ],
        providerIds: {...other.providerIds, ...providerIds},
        popularity: {...other.popularity, ...popularity},
      );
}
