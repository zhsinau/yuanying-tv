import '../playback/playback_priority.dart';
import 'metadata_search.dart';
import '../playback/pooled_transport.dart';
import '../playback/pansou.dart';
import '../playback/resource.dart';
import 'movie_discovery_visibility.dart';
import '../playback/search_trace.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/discovery_media.dart';
import 'tmdb_mapper.dart';
import 'content_match.dart';
import '../playback/season_title.dart';

class DiscoveryFailure implements Exception {
  final String kind;
  const DiscoveryFailure(this.kind);
}

abstract class DiscoveryApi {
  Future<List<ContentItem>> fetch(DiscoveryCategory category, String token);
}

abstract class PaginatedDiscoveryApi {
  Future<List<ContentItem>> fetchPage(
      DiscoveryCategory category, String token, int page);
}

class TmdbApi implements DiscoveryApi, PaginatedDiscoveryApi {
  final Map<String, ContentItem> _localized = {};
  final PooledJsonTransport _transport;
  final Uri _endpoint;
  TmdbApi({PooledJsonTransport? transport,Uri? endpoint})
    : _endpoint=endpoint??Uri.https('api.themoviedb.org'),
      _transport=transport??PooledJsonTransport(timeout:const Duration(seconds:30),
        concurrency:4,clientFactory:HttpClient.new,connectionTimeout:const Duration(seconds:8),
        authenticationStatuses:const{401,403});

  Future<Map<String, dynamic>> _get(String endpoint, String token,
      {Map<String, String> parameters = const {}, MetadataCancellation? cancellation}) async {
    cancellation?.check();
    final operation=Cancellation();
    final detach=cancellation?.attach(operation.cancel);
    try {
    final data=await _transport.request(_endpoint.resolve('/3/$endpoint').replace(queryParameters:{
      'language':'zh-CN','page':'1',...parameters}),
      headers:{HttpHeaders.authorizationHeader:'Bearer $token',HttpHeaders.acceptHeader:'application/json'},
      cancellation:operation);
    if (parameters['append_to_response']?.contains('videos') == true) {
      searchTrace('movieTrailerMetadata', {'endpoint':endpoint,
        'videos': ((data['videos'] as Map?)?['results'] as List? ?? []).length,
        'trailerAvailable':TmdbMapper.trailerId(data) != null,
        'videoEvidence':[((data['videos'] as Map?)?['results'] as List? ?? []).whereType<Map>().map((v)=>{'type':v['type'],'official':v['official'],'language':v['iso_639_1'],'site':v['site']}).toList()]});
    }
    cancellation?.check();
    return data;
    } catch(e) {
      cancellation?.check();
      if(e is PlaybackFailure && e.kind=='AUTH_REQUIRED')throw const DiscoveryFailure('credentials');
      throw const DiscoveryFailure('network');
    } finally {detach?.call();}

  }

  /// Raw TMDB TV endpoint (`tv/<id>` or `tv/<id>/season/<n>`).
  Future<Map<String, dynamic>> tvRaw(String path, String token, {Map<String, String> parameters = const {}}) =>
      _get(path, token, parameters: parameters);

  Future<MetadataPage> searchMetadata(String query,String type,int page,String token,MetadataCancellation cancel) async {
    final endpoint=type=='movie'?'search/movie':type=='all'?'search/multi':'search/tv';
    final data=await _get(endpoint,token,parameters:{'query':query,'include_adult':'false','page':'$page'},cancellation:cancel);
    return mapMetadataSearch(data,type,page);
  }

  @override
  Future<List<ContentItem>> fetch(DiscoveryCategory category, String token) =>
      fetchPage(category, token, 1);
  @override
  Future<List<ContentItem>> fetchPage(
      DiscoveryCategory category, String token, int page) async {
    final endpoints = switch (category) {
      DiscoveryCategory.trending => ['trending/movie/week', 'trending/tv/week'],
      DiscoveryCategory.topRated => ['movie/top_rated'],
      DiscoveryCategory.nowPlaying => ['movie/now_playing'],
      DiscoveryCategory.popularTv => ['tv/popular'],
    };
    final groups = await Future.wait(endpoints.map((endpoint) async {
      final data = await _get(endpoint, token, parameters: {'page': '$page'});
      return (data['results'] as List)
          .whereType<Map<String, dynamic>>()
          .where(
              (item) => item['adult'] != true && item['poster_path'] is String)
          .map((item) => TmdbMapper.fromJson(item,
              isTv: endpoint.contains('/tv/') || endpoint.startsWith('tv/')))
          .toList();
    }));
    // Interleave movie and TV trending without comparing incompatible popularity scores.
    final media = <ContentItem>[];
    final seen = <String>{};
    for (var index = 0; media.length < 20; index++) {
      var found = false;
      for (final group in groups) {
        if (index < group.length) {
          found = true;
          final item = group[index];
          if (seen.add(item.key)) media.add(item);
        }
      }
      if (!found) break;
    }
    // Bound concurrent requests so localization never floods the TV/network.
    final localized = <ContentItem>[];
    for (var start = 0; start < media.length; start += 4) {
      localized
          .addAll(await Future.wait(media.skip(start).take(4).map((item) async {
        if (_localized.containsKey(item.key)) return _localized[item.key]!;
        try {
          final detail = await _get(
              '${item.isTv ? 'tv' : 'movie'}/${item.providerIds['tmdb']}',
              token,
              parameters: {
                'append_to_response':
                    'translations,alternative_titles,images,credits,videos',
                'include_image_language': 'zh,en,null',
                'include_video_language': 'zh,cn,en,null'
              });
          final enriched =
              TmdbMapper.fromJson(localizeTmdbDetail(detail), isTv: item.isTv);
          _localized[item.key] = enriched;
          if (_localized.length > 100) _localized.remove(_localized.keys.first);
          return enriched;
        } catch (_) {
          return item; // Chinese list metadata remains usable during partial outages.
        }
      })));
    }
    return localized;
  }

  Future<ContentItem> enrich(ContentItem item, String token) async {
    if (item.year.isEmpty || item.title.isEmpty) return item;
    final kind = item.isTv ? 'tv' : 'movie';
    Map? match;
    final queries = <String>{item.title,
      if (item.originalTitle.isNotEmpty) item.originalTitle};
    for (final query in queries) {
      final data = await _get('search/$kind', token, parameters: {
        'query': query, 'include_adult': 'false',
        item.isTv ? 'first_air_date_year' : 'year': item.year,
      });
      match = highConfidenceTmdbMatch(
          item, (data['results'] as List? ?? []).whereType<Map>());
      if (match != null) break;
    }
    searchTrace('movieTrailerIdentityLookup', {'movie':item.title,'year':item.year,'matched':match!=null});
    if (match == null) return item;
    final detail = await _get('$kind/${match['id']}', token, parameters: {
      'append_to_response': 'translations,alternative_titles,images,credits,videos',
      'include_image_language': 'zh,en,null',
                'include_video_language': 'zh,cn,en,null',
    });
    return item.fillMissing(
        TmdbMapper.fromJson(localizeTmdbDetail(detail), isTv: item.isTv));
  }

  Future<List<ContentItem>> channel(String kind, String token,
      {bool quality = false,
      bool american = false,
      int page = 1,
      DateTime? after,
      DateTime? before}) async {
    final data = await _get('discover/$kind', token, parameters: {
      'page': '$page',
      'sort_by': quality ? 'vote_average.desc' : 'popularity.desc',
      'include_adult': 'false',
      if (quality) 'vote_average.gte': '7',
      if (quality) 'vote_count.gte': '20',
      if (american) 'with_origin_country': 'US',
      if (after != null)
        '${kind == 'movie' ? 'primary_release_date' : 'first_air_date'}.gte':
            after.toIso8601String().substring(0, 10),
      if (before != null)
        '${kind == 'movie' ? 'primary_release_date' : 'first_air_date'}.lte':
            before.toIso8601String().substring(0, 10),
    });
    final items = (data['results'] as List? ?? [])
        .whereType<Map>()
        .where((d) => d['adult'] != true)
        .map((d) => TmdbMapper.fromJson(Map<String, dynamic>.from(d),
            isTv: kind == 'tv'))
        .toList();
    // A list response may omit a Chinese alternative that detail metadata has.
    // Enrich only untranslated movies, bounded to four; preserve all identities.
    if (kind == 'movie')
      for (var start = 0; start < items.length; start += 4) {
        final group = items.skip(start).take(4).toList();
        final enriched = await Future.wait(group.map((item) async {
          if ([item.title, ...item.trustedAliases].any(usableChineseMovieTitle))
            return item;
          if (_localized.containsKey(item.key)) return _localized[item.key]!;
          try {
            final value = await detail(item, token);
            _localized[item.key] = value;
            if (_localized.length > 100)
              _localized.remove(_localized.keys.first);
            return value;
          } catch (_) {
            return item;
          }
        }));
        for (var i = 0; i < enriched.length; i++)
          items[start + i] = enriched[i];
      }
    return items;
  }

  Future<ContentItem> detail(ContentItem item, String token) async {
    final data = await _get(
        '${item.isTv ? 'tv' : 'movie'}/${item.providerIds['tmdb']}', token,
        parameters: {
          'append_to_response':
              'translations,alternative_titles,images,credits,videos',
          'include_image_language': 'zh,en,null',
                'include_video_language': 'zh,cn,en,null'
        });
    return TmdbMapper.fromJson(localizeTmdbDetail(data), isTv: item.isTv)
        .fillMissing(item);
  }

  /// Historic regional theatrical releases, including titles no longer showing.
  /// Discover only supplies candidates: /release_dates is the authoritative gate.
  Stream<ContentItem> mainlandTheatricalHistory(
      String token, DateTime after, DateTime now) async* {
    after = DateTime(after.year, after.month, after.day);
    now = DateTime(now.year, now.month, now.day);
    for (var page = 1; page <= 500; page++) {
      final data = await _get('discover/movie', token, parameters: {
        'page': '$page',
        'region': 'CN',
        'with_release_type': '2|3',
        'release_date.gte': after.toIso8601String().substring(0, 10),
        'release_date.lte': now.toIso8601String().substring(0, 10),
        'include_adult': 'false',
        'sort_by': 'popularity.desc'
      });
      for (final raw in (data['results'] as List? ?? []).whereType<Map>()) {
        final id = raw['id'];
        final regional = await _get('movie/$id/release_dates', token);
        final dates = <DateTime>[];
        for (final region
            in (regional['results'] as List? ?? []).whereType<Map>()) {
          if (region['iso_3166_1'] != 'CN') continue;
          for (final release
              in (region['release_dates'] as List? ?? []).whereType<Map>()) {
            if (![2, 3].contains(release['type'])) continue;
            final value = DateTime.tryParse('${release['release_date']}');
            if (value != null)
              dates.add(DateTime(value.year, value.month, value.day));
          }
        }
        if (dates.isEmpty) continue;
        dates.sort();
        final date = dates.first; // Later reissue never launders an old title.
        if (date.isBefore(after) || date.isAfter(now)) continue;
        final movie =
            TmdbMapper.fromJson(Map<String, dynamic>.from(raw), isTv: false);
        yield ContentItem.fromJson({
          ...movie.toJson(),
          'popularity': {
            ...movie.popularity,
            'chinaReleaseDate': date.toIso8601String().substring(0, 10),
            'chinaReleaseEvidence': 'tmdb:CN:theatrical:earliest',
            'heat': '${raw['popularity'] ?? 0}'
          }
        });
      }
      if (page >= ((data['total_pages'] as num?)?.toInt() ?? 1)) break;
    }
  }

  void close() => _transport.close();
}

/// Apply field-by-field Simplified Chinese priority, independently of ratings.
Map<String, dynamic> localizeTmdbDetail(Map<String, dynamic> detail) {
  final result = Map<String, dynamic>.from(detail);
  result['fallback_poster_path'] = detail['poster_path'];
  final translations =
      (detail['translations'] as Map?)?['translations'] as List? ?? const [];
  Map dataFor(String language, [String? country]) {
    for (final entry in translations.whereType<Map>()) {
      if (entry['iso_639_1'] == language &&
          (country == null || entry['iso_3166_1'] == country)) {
        return entry['data'] as Map? ?? const {};
      }
    }
    return const {};
  }

  final chinese = dataFor('zh', 'CN');
  final original = dataFor((detail['original_language'] ?? '').toString());
  final english =
      dataFor('en', 'US').isNotEmpty ? dataFor('en', 'US') : dataFor('en');
  for (final field in ['title', 'name', 'overview']) {
    final candidates = [
      chinese[field],
      result[field],
      original[field],
      english[field],
      if (field != 'overview') detail['original_$field']
    ];
    result[field] = candidates
        .whereType<String>()
        .firstWhere((value) => value.trim().isNotEmpty, orElse: () => '');
  }
  final posters = (detail['images'] as Map?)?['posters'] as List? ?? const [];
  for (final language in ['zh', detail['original_language'], 'en', null]) {
    final matches = posters.whereType<Map>().where((poster) =>
        poster['iso_639_1'] == language && poster['file_path'] is String);
    if (matches.isNotEmpty) {
      result['poster_path'] = matches.first['file_path'];
      break;
    }
  }
  return result;
}

abstract class DiscoveryStorage {
  Future<String?> readToken();
  Future<void> writeToken(String? token);
  Future<Map<String, dynamic>?> readCache(DiscoveryCategory category);
  Future<void> writeCache(
      DiscoveryCategory category, Map<String, dynamic> data);
}

abstract class DailyRefreshStorage {
  Future<String?> readRefreshDay([DiscoveryCategory? category]);
  Future<void> writeRefreshDay(String day, [DiscoveryCategory? category]);
}

class FileDiscoveryStorage implements DiscoveryStorage, DailyRefreshStorage {
  @override
  Future<String?> readRefreshDay([DiscoveryCategory? category]) async {
    final file = await _file(
        'refresh-day${category == null ? '' : '-${category.name}'}');
    return await file.exists() ? file.readAsString() : null;
  }

  @override
  Future<void> writeRefreshDay(String day,
          [DiscoveryCategory? category]) async =>
      (await _file('refresh-day${category == null ? '' : '-${category.name}'}'))
          .writeAsString(day, flush: true);
  Future<Directory> _directory() async {
    final root = await getApplicationSupportDirectory();
    return Directory('${root.path}/discovery').create(recursive: true);
  }

  Future<File> _file(String name) async =>
      File('${(await _directory()).path}/$name');
  @override
  Future<String?> readToken() async {
    final file = await _file('credential');
    return await file.exists() ? (await file.readAsString()).trim() : null;
  }

  @override
  Future<void> writeToken(String? token) async {
    final file = await _file('credential');
    // Empty persisted value explicitly disables the bundled personal-build token.
    await file.writeAsString(token ?? '', flush: true);
  }

  @override
  Future<Map<String, dynamic>?> readCache(DiscoveryCategory category) async {
    try {
      final file = await _file('${category.name}.json');
      return await file.exists()
          ? jsonDecode(await file.readAsString()) as Map<String, dynamic>
          : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeCache(
      DiscoveryCategory category, Map<String, dynamic> data) async {
    final file = await _file('${category.name}.json');
    final staging = File('${file.path}.tmp');
    await staging.writeAsString(jsonEncode(data), flush: true);
    if (await file.exists()) await file.delete();
    await staging.rename(file.path);
  }
}

class DiscoveryService extends ChangeNotifier {
  final _priorityStop=Cancellation();
  Future<List<ContentItem>> _backgroundFetch(DiscoveryCategory selected,String token) async {
    final release=await PlaybackPriority.shared.inBackground(()=>PlaybackPriority.shared.admit(_priorityStop));
    try {if(_disposed)throw const DiscoveryFailure('cancelled');return await PlaybackPriority.shared.essential(()=>api.fetch(selected,token));}
    finally {release();}
  }
  bool get qualityCurrentToday {
    final d=_updated[DiscoveryCategory.topRated],now=DateTime.now();
    return d!=null && d.toLocal().year==now.year && d.toLocal().month==now.month && d.toLocal().day==now.day;
  }
  String? _refreshDay;
  DateTime? get updatedAt => _updated[category];
  final DiscoveryApi api;
  final DiscoveryStorage storage;
  DiscoveryCategory category = DiscoveryCategory.trending;
  final Map<DiscoveryCategory, List<ContentItem>> _lists = {};
  List<ContentItem> get availableCandidates =>
      _lists.values.expand((items) => items).toList();
  final Map<DiscoveryCategory, DateTime> _updated = {};
  final Map<DiscoveryCategory, int> _pages = {};
  final Map<DiscoveryCategory, bool> _more = {};
  bool get hasMore =>
      api is PaginatedDiscoveryApi && (_more[category] ?? items.length >= 20);
  final Set<DiscoveryCategory> _fetching = {};
  final Set<DiscoveryCategory> _reading = {};
  String? _token;
  String? error;
  bool initialized = false;
  bool cached = false;
  bool _disposed = false;
  int _credentialRevision = 0;

  DiscoveryService({DiscoveryApi? api, DiscoveryStorage? storage})
      : api = api ?? TmdbApi(),
        storage = storage ?? FileDiscoveryStorage();

  List<ContentItem> get items =>
      List.unmodifiable(_lists[category] ?? const []);
  bool get hasCredential => _token?.isNotEmpty == true;
  Future<MetadataPage> searchMetadata(String query,String type,int page,MetadataCancellation cancel) async {
    if(!hasCredential||api is! TmdbApi)throw const MetadataFailure('auth');
    try{return await (api as TmdbApi).searchMetadata(query,type,page,_token!,cancel);}
    on DiscoveryFailure catch(e){throw MetadataFailure(e.kind=='credentials'?'auth':'network');}
  }

  /// TMDB TV detail (status, last_episode_to_air), or null.
  Future<Map<String, dynamic>?> tmdbShow(ContentItem item) async {
    if (!hasCredential || api is! TmdbApi) return null;
    try {
      var id = item.providerIds['tmdb'];
      if (id == null) id = (await enrich(item)).providerIds['tmdb'];
      id ??= await _varietyShowId(api as TmdbApi, item);
      if (id == null) return null;
      return await (api as TmdbApi).tvRaw('tv/$id', _token!);
    } catch (_) {
      return null;
    }
  }

  final _airLabels = <String, (DateTime, Map<String, String>)>{};

  /// Variety: TMDB air date (yyyy-MM-dd) -> programme name such as "第6期上",
  /// for the season this item stands for. Only names that carry 第N期 count;
  /// empty when TMDB has no usable per-programme dates.
  Future<Map<String, String>> varietyAirLabels(ContentItem item) async {
    if (!hasCredential || api is! TmdbApi) {searchTrace('varietyAirDates', {'skip': 'credential'});return const {};}
    final cached = _airLabels[item.key];
    if (cached != null && DateTime.now().difference(cached.$1) < const Duration(hours: 12)) return cached.$2;
    final tmdb = api as TmdbApi;
    try {
      var id = item.providerIds['tmdb'];
      if (id == null) id = (await enrich(item)).providerIds['tmdb'];
      id ??= await _varietyShowId(tmdb, item);
      if (id == null) {searchTrace('varietyAirDates', {'skip': 'no_tmdb_id'});return const {};}
      final show = await tmdb.tvRaw('tv/$id', _token!);
      final seasons = [for (final s in (show['seasons'] as List? ?? []).whereType<Map>())
        if (s['season_number'] is int && s['season_number'] > 0) s];
      int? wanted;
      wanted = titleSeasonNumber(item.title);
      if (wanted == null || !seasons.any((s) => s['season_number'] == wanted)) {
        final year = item.year;
        wanted = seasons.where((s) => '${s['air_date'] ?? ''}'.startsWith(year))
            .map((s) => s['season_number'] as int).fold<int?>(null, (a, b) => a == null || b > a ? b : a);
      }
      if (wanted == null) {searchTrace('varietyAirDates', {'skip': 'no_season', 'seasons': seasons.length});return const {};}
      final season = await tmdb.tvRaw('tv/$id/season/$wanted', _token!);
      final out = <String, String>{};
      final dup = <String>{};
      for (final e in (season['episodes'] as List? ?? []).whereType<Map>()) {
        final date = '${e['air_date'] ?? ''}', name = '${e['name'] ?? ''}';
        if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date)) continue;
        final m = RegExp(r'第\s*([0-9一二三四五六七八九十]+)\s*期\s*([上中下])?').firstMatch(name);
        if (m == null) continue;
        if (out.containsKey(date)) dup.add(date);
        out[date] = '第${m[1]}期${m[2] ?? ''}';
      }
      out.removeWhere((d, _) => dup.contains(d)); // two programmes on one day: ambiguous
      searchTrace('varietyAirDates', {'season': wanted, 'dates': out.length});
      _airLabels[item.key] = (DateTime.now(), out);
      return out;
    } catch (e) {
      searchTrace('varietyAirDates', {'skip': 'error', 'type': e.runtimeType.toString()});
      return const {};
    }
  }

  /// TMDB lists a variety show once with seasons ("现在就出发"), while Douban
  /// lists each season ("现在就出发 第四季", "喜人奇妙夜3"). Search the base
  /// title and accept only an exact name match.
  Future<String?> _varietyShowId(TmdbApi tmdb, ContentItem item) async {
    final base = seasonBaseTitle(item.title) ?? item.title.trim();
    if (base.isEmpty) return null;
    final found = await tmdb.tvRaw('search/tv', _token!, parameters: {'query': base});
    final rows = [for (final r in (found['results'] as List? ?? []).whereType<Map>())
      if (r['name'] == base || r['original_name'] == base) r];
    return rows.length == 1 ? '${rows.single['id']}' : null;
  }

  Future<ContentItem> detail(ContentItem item) async {
    if (!hasCredential || api is! TmdbApi || item.providerIds['tmdb'] == null)
      return item;
    try {
      return await (api as TmdbApi).detail(item, _token!);
    } catch (e) {
      searchTrace('movieTrailerLookupFailure',{'movie':item.title,'type':e.runtimeType.toString()});
      return item;
    }
  }

  Future<ContentItem> enrich(ContentItem item) async {
    searchTrace('movieTrailerLookup', {'movie':item.title,'credentialConfigured':hasCredential,'tmdbIdentity':item.providerIds['tmdb']!=null});
    if (!hasCredential || api is! TmdbApi) return item;
    try {
      return item.providerIds['tmdb'] != null ? await (api as TmdbApi).detail(item, _token!) : await (api as TmdbApi).enrich(item, _token!);
    } catch (e) {
      searchTrace('movieTrailerLookupFailure',{'movie':item.title,'type':e.runtimeType.toString()});
      return item;
    }
  }

  // Only append validated trailer identity; preserve the native detail and ratings.
  Future<ContentItem> trailerDetail(ContentItem item) async {
    if (item.providerIds['youtubeTrailer'] != null || !hasCredential) return item;
    final enriched = await enrich(item);
    final trailer = enriched.providerIds['youtubeTrailer'];
    if (trailer == null) return item;
    return ContentItem.fromJson({...item.toJson(),
      'providerIds': {...item.providerIds, 'youtubeTrailer': trailer}});
  }

  Future<List<ContentItem>> channel(String kind,
      {bool quality = false,
      bool american = false,
      int page = 1,
      DateTime? after,
      DateTime? before}) async {
    if (!hasCredential || api is! TmdbApi) return [];
    return (api as TmdbApi).channel(kind, _token!,
        quality: quality,
        american: american,
        page: page,
        after: after,
        before: before);
  }

  bool get loading =>
      _fetching.contains(category) || _reading.contains(category);
  Stream<ContentItem> mainlandTheatricalHistory(
      DateTime after, DateTime now) async* {
    if (!hasCredential || api is! TmdbApi) return;
    yield* (api as TmdbApi).mainlandTheatricalHistory(_token!, after, now);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> initialize() async {
    try {
      if (storage is DailyRefreshStorage) {
        _refreshDay = await (storage as DailyRefreshStorage).readRefreshDay();
      }
      final saved=await storage.readToken();
      const bundled = String.fromEnvironment('TMDB_READ_TOKEN');
      _token = saved == null ? bundled : saved.trim();
      // Kept on the device, so a later build without the token keeps working.
      if (saved == null && bundled.isNotEmpty) await storage.writeToken(bundled);
    } catch (_) {
      error = 'storage';
    }
    if (_disposed) return;
    initialized = true;
    await select(category);
  }

  /// Warm a quality pool without changing the selected tab or its focus layer.
  Future<void>? _qualityWork;
  Future<void> prepareQualityCandidates({bool force=false}) {
    if(_qualityWork!=null)return _qualityWork!;
    late final Future<void> work;
    work=_prepareQualityCandidates(force:force).whenComplete((){if(identical(_qualityWork,work))_qualityWork=null;});
    _qualityWork=work;return work;
  }
  Future<void> _prepareQualityCandidates({bool force=false}) async {
    const selected = DiscoveryCategory.topRated;
    if (_disposed || !hasCredential || !_fetching.add(selected)) return;
    final revision = _credentialRevision;
    String day(DateTime d) => '${d.year}-${d.month}-${d.day}';
    final today = day(DateTime.now());
    try {
      if (!_lists.containsKey(selected)) {
        final cached = await storage.readCache(selected);
        if (_disposed || revision != _credentialRevision) return;
        if (cached != null && cached['schema'] == 2) {
          _lists[selected] = (cached['items'] as List)
              .map((i) => ContentItem.fromJson(Map<String, dynamic>.from(i)))
              .toList();
          _updated[selected] = DateTime.parse(cached['updated'] as String);
          _pages[selected] = (cached['page'] as num?)?.toInt() ?? 1;
          _more[selected] = cached['hasMore'] == true;
          _notify();
        }
      }
      if (!force && _updated[selected] != null && day(_updated[selected]!.toLocal()) == today)
        return;
      if (_disposed || revision != _credentialRevision) return;
      final result = await _backgroundFetch(selected, _token!);
      if (_disposed || revision != _credentialRevision) return;
      _lists[selected] = result;
      _pages[selected] = 1;
      _more[selected] = result.length >= 20;
      _updated[selected] = DateTime.now();
      await storage.writeCache(selected, {
        'schema': 2,
        'page': 1,
        'hasMore': _more[selected],
        'updated': _updated[selected]!.toIso8601String(),
        'items': result.map((i) => i.toJson()).toList()
      });
      if(storage is DailyRefreshStorage)await (storage as DailyRefreshStorage).writeRefreshDay(today,selected);
    } catch (_) {
      /* A quality-pool outage cannot replace the current page/error. */
    } finally {
      _fetching.remove(selected);
      _notify();
    }
  }

  Future<void> select(DiscoveryCategory selected, {bool force = false}) async {
    category = selected;
    error = null;
    if (!_lists.containsKey(selected)) {
      _reading.add(selected);
      _notify();
      try {
        final data = await storage.readCache(selected);
        if (data != null) {
          _lists[selected] = (data['items'] as List).map((item) {
            final map = Map<String, dynamic>.from(item as Map);
            return map.containsKey('contentId')
                ? ContentItem.fromJson(map)
                : TmdbMapper.fromJson(map);
          }).toList();
          _updated[selected] = DateTime.parse(data['updated'] as String);
          _pages[selected] = (data['page'] as num?)?.toInt() ?? 1;
          if (data['hasMore'] is bool) _more[selected] = data['hasMore'];
          if (data['schema'] != 2) _updated[selected] = DateTime(1970);
        }
      } catch (_) {
        _lists.remove(selected);
        _updated.remove(selected);
      } finally {
        _reading.remove(selected);
      }
    }
    if (_disposed || category != selected) return;
    cached = items.isNotEmpty;
    _notify();
    final now = DateTime.now();
    String day(DateTime date) => '${date.year}-${date.month}-${date.day}';
    final today = day(now);
    final currentDate = _updated[selected];
    if (!force && items.isEmpty && storage is DailyRefreshStorage) {
      try {
        final attempt =
            await (storage as DailyRefreshStorage).readRefreshDay(selected);
        if (_disposed || category != selected) return;
        if (attempt == today) {
          error = 'network';
          _notify();
          return;
        }
      } catch (_) {}
    }
    if (!hasCredential ||
        (!force && currentDate != null && day(currentDate) == today) ||
        (!force && items.isNotEmpty && _refreshDay == today) ||
        !_fetching.add(selected)) return;
    final revision = _credentialRevision;
    _notify();
    try {
      _refreshDay = today;
      try {
        if (storage is DailyRefreshStorage) {
          await (storage as DailyRefreshStorage).writeRefreshDay(today);
          await (storage as DailyRefreshStorage)
              .writeRefreshDay(today, selected);
        }
      } catch (_) {}
      final result = await api.fetch(selected, _token!);
      if (_disposed || revision != _credentialRevision) return;
      _lists[selected] = result;
      _pages[selected] = 1;
      _more[selected] = result.length >= 20;
      _updated[selected] = DateTime.now();
      if (category == selected) {
        cached = false;
        error = null;
      }
      try {
        await storage.writeCache(selected, {
          'schema': 2,
          'page': 1,
          'hasMore': _more[selected],
          'updated': _updated[selected]!.toIso8601String(),
          'items': result.map((item) => item.toJson()).toList(),
        });
      } catch (_) {/* Keep successful network data usable if disk is full. */}
    } catch (failure) {
      if (category == selected && revision == _credentialRevision) {
        error = failure is DiscoveryFailure ? failure.kind : 'network';
        cached = items.isNotEmpty;
      }
    } finally {
      _fetching.remove(selected);
      _notify();
    }
  }

  Future<void> loadMore() async {
    if (!hasCredential || !hasMore || loading || api is! PaginatedDiscoveryApi)
      return;
    final selected = category, revision = _credentialRevision;
    final nextPage = (_pages[selected] ?? 1) + 1;
    _fetching.add(selected);
    _notify();
    try {
      final result = await (api as PaginatedDiscoveryApi)
          .fetchPage(selected, _token!, nextPage);
      if (_disposed || revision != _credentialRevision) return;
      final merged = [..._lists[selected] ?? <ContentItem>[]];
      final seen = merged.map((item) => item.key).toSet();
      for (final item in result) {
        if (seen.add(item.key)) merged.add(item);
      }
      _lists[selected] = merged;
      _pages[selected] = nextPage;
      _more[selected] = result.length >= 20;
      if (category == selected) error = null;
      try {
        await storage.writeCache(selected, {
          'schema': 2,
          'page': nextPage,
          'hasMore': _more[selected],
          'updated': (_updated[selected] ?? DateTime.now()).toIso8601String(),
          'items': merged.map((item) => item.toJson()).toList()
        });
      } catch (_) {}
    } catch (_) {
      if (!_disposed && category == selected && revision == _credentialRevision)
        error = 'network';
    } finally {
      _fetching.remove(selected);
      _notify();
    }
  }

  Future<void> setCredential(String input) async {
    final token = input
        .trim()
        .replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');
    if (token.isEmpty || token.contains(RegExp(r'\s')))
      throw const DiscoveryFailure('credentials');
    // Validate without saving or logging an invalid token.
    final result = await api.fetch(DiscoveryCategory.trending, token);
    if (_disposed) throw const DiscoveryFailure('cancelled');
    await storage.writeToken(token);
    _credentialRevision++;
    _token = token;
    _lists[DiscoveryCategory.trending] = result;
    _pages[DiscoveryCategory.trending] = 1;
    _more[DiscoveryCategory.trending] = result.length >= 20;
    _updated[DiscoveryCategory.trending] = DateTime.now();
    try {
      await storage.writeCache(DiscoveryCategory.trending, {
        'schema': 2,
        'page': 1,
        'hasMore': _more[DiscoveryCategory.trending],
        'updated': DateTime.now().toIso8601String(),
        'items': result.map((item) => item.toJson()).toList(),
      });
    } catch (_) {/* A cache failure must not invalidate a saved token. */}
    await select(category);
  }

  Future<void> disconnect() async {
    await storage.writeToken(null);
    _credentialRevision++;
    _token = null;
    error = null;
    _notify();
  }

  @override
  void dispose() {
    _priorityStop.cancel();
    _disposed = true;
    if (api is TmdbApi) (api as TmdbApi).close();
    super.dispose();
  }
}
