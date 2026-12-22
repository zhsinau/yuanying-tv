import 'daily_refresh_policy.dart';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/widgets.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/content_item.dart';

/// All product thresholds/weights live here, independently of UI/providers.
class RecommendationConfig {
  static const minimumRating = 7.0,
      qualityWeight = 2.5,
      seedWeight = 6.0,
      behaviorWeight = 4.0,
      explorationBonus = 1.0,
      diversityPenalty = 2.5;
  static const meaningfulSeconds = 120,
      highCompletion = .8,
      completed = .94,
      maximumSampleGapSeconds = 45,
      minimumCompletionSeconds = 300;
  static const count = 10, maxHistory = 10, maxBatches = 50;
  static const minimumVotes = 20,
      behaviorRampViews = 12,
      fullGridCount = 80,
      freshnessYears = 3;
  static const highRatingQualityBonus = .8,
      freshnessBonus = .5,
      previousBatchPenalty = 4.0,
      actorPenalty = 1.0,
      seriesPenalty = 3.0,
      highCompletionWeight = 2.0,
      maximumPlaybackSpeed = 2.0,
      seekToleranceSeconds = 2.0;
}

class ViewerProfile {
  final String id, name;
  final List<String> movieSeeds, tvSeeds, favorites;
  final List<String> contentTypes;
  final bool highRating;
  const ViewerProfile(this.id, this.name,
      {this.movieSeeds = const [],
      this.tvSeeds = const [],
      this.favorites = const [],
      this.contentTypes = const [],
      this.highRating = false});
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'movieSeeds': movieSeeds,
        'tvSeeds': tvSeeds,
        'favorites': favorites,
        'contentTypes': contentTypes,
        'highRating': highRating
      };
  factory ViewerProfile.fromJson(Map d) =>
      ViewerProfile('${d['id']}', '${d['name']}',
          movieSeeds: List<String>.from(d['movieSeeds'] ?? []),
          tvSeeds: List<String>.from(d['tvSeeds'] ?? []),
          favorites: List<String>.from(d['favorites'] ?? []),
          contentTypes: List<String>.from(d['contentTypes'] ?? []),
          highRating: d['highRating'] == true);
}

class RankedContent {
  final ContentItem item;
  final double score;
  final String reason;
  const RankedContent(this.item, this.score, this.reason);
}

String normalizedTitle(String title) =>
    title.toLowerCase().replaceAll(RegExp(r'[\s\p{P}]', unicode: true), '');
String logicalKey(ContentItem item) => item.year.isNotEmpty &&
        item.title.isNotEmpty
    ? '${item.isTv ? 'tv' : 'movie'}:${normalizedTitle(item.title)}:${item.year}'
    : item.key;
Set<String> confirmedIdentityKeys(ContentItem item) => {
      item.key,
      if (item.providerIds['douban'] != null)
        'douban:${item.providerIds['douban']}',
      if (item.providerIds['tmdb'] != null)
        'tmdb:${item.isTv ? 'tv' : 'movie'}:${item.providerIds['tmdb']}',
    };

/// Source identity remains intact; merge only exact title, year and content type.
List<ContentItem> mergeCandidates(Iterable<ContentItem> candidates) {
  final result = <String, ContentItem>{};
  for (final item in candidates) {
    final key = logicalKey(item), existing = result[logicalKey(item)];
    if (existing == null) {
      result[key] = item;
      continue;
    }
    final differentIds = item.providerIds.entries.any((e) =>
        existing.providerIds.containsKey(e.key) &&
        existing.providerIds[e.key] != e.value);
    final differentOriginals = item.originalTitle.isNotEmpty &&
        existing.originalTitle.isNotEmpty &&
        normalizedTitle(item.originalTitle) !=
            normalizedTitle(existing.originalTitle);
    if (differentIds ||
        differentOriginals ||
        item.contentType != existing.contentType) {
      result[item.key] = item;
      continue;
    }
    result[key] = item.providerIds.containsKey('douban')
        ? item.fillMissing(existing)
        : existing.fillMissing(item);
  }
  return result.values.toList();
}

class Personalization extends ChangeNotifier with WidgetsBindingObserver {
  final SharedPreferences preferences;
  static const platform = MethodChannel('ltv/content');
  List<ViewerProfile> profiles = [];
  String activeId = 'default';
  final Map<String, Map<String, dynamic>> _data = {};
  // Session-only rotation. Browsing another batch is not negative feedback.
  final _shown = <String, Map<String, int>>{};
  final _rotationSnapshot = <String, Map<String, int>>{};
  bool _disposed = false;
  Future<void> _writes = Future.value();

  Personalization(this.preferences) {
    WidgetsBinding.instance.addObserver(this);
    try {
      final raw =
          jsonDecode(preferences.getString('personalization.v1') ?? '{}')
              as Map;
      profiles = (raw['profiles'] as List? ?? [])
          .whereType<Map>()
          .map(ViewerProfile.fromJson)
          .toList();
      activeId = '${raw['active'] ?? 'default'}';
      for (final e in (raw['data'] as Map? ?? {}).entries) {
        _data['${e.key}'] = Map<String, dynamic>.from(e.value);
      }
    } catch (_) {/* Corrupt learning data never prevents startup. */}
    if (profiles.isEmpty)
      profiles = const [ViewerProfile('default', '观众 1')];
    if (!profiles.any((p) => p.id == activeId)) activeId = profiles.first.id;
    for (final p in profiles) {
      _state(p.id);
    }
    var trimmed = false;
    for (final state in _data.values) {
      final history = Map<String, dynamic>.from(state['history'] ?? {});
      if (_trimHistory(history)) {
        state['history'] = history;
        trimmed = true;
      }
    }
    if (trimmed) _save().catchError((Object _) {});
    profiles = List<ViewerProfile>.from(profiles);

  }
  ViewerProfile get active => profiles.firstWhere((p) => p.id == activeId);
  int get currentRound => (_state(activeId)['round'] as num? ?? 0).toInt();
  Map<String, dynamic> _state(String id) => _data.putIfAbsent(
      id,
      () => {
            'history': <String, dynamic>{},
            'notInterested': <String>[],
            'watched': <String>[],
            'batches': <dynamic>[],
            'round': 0,
          });
  Future<void> _save() {
    final snapshot = jsonEncode({
      'active': activeId,
      'profiles': profiles.map((p) => p.toJson()).toList(),
      'data': _data
    });
    _writes = _writes.catchError((Object _) {}).then((_) async {
      if (!await preferences.setString('personalization.v1', snapshot))
        throw StateError('Learning data could not be saved');
    });
    return _writes;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> switchProfile(String id) async {
    if (!profiles.any((p) => p.id == id)) return;

    activeId = id;
    await _save();
    _notify();

    // An in-progress observation retains its original profile, never re-attributed.
  }

  Future<void> addProfile(String name) async {
    name = name.trim();
    if (name.isEmpty || name.length > 20) return;
    final id = 'user-${DateTime.now().microsecondsSinceEpoch}';
    profiles.add(ViewerProfile(id, name));
    _state(id);
    await switchProfile(id);
  }

  Future<void> saveInitialPreferences(String profileId,
      {required List<String> genres, required List<String> types}) async {
    final index = profiles.indexWhere((p) => p.id == profileId);
    if (index < 0) return;
    final old = profiles[index];
    profiles[index] = ViewerProfile(old.id, old.name,
        movieSeeds: genres,
        tvSeeds: genres,
        contentTypes: types,
        favorites: old.favorites,
        highRating: old.highRating);
    await _save();
    _notify();
  }

  Future<void> feedback(ContentItem item,
      {required bool watched, String? profileId}) async {
    final state = _state(profileId ?? activeId),
        field = watched ? 'watched' : 'notInterested';
    final values = Set<String>.from(state[field] ?? []);
    values.addAll(confirmedIdentityKeys(item));
    state[field] = values.toList();
    await _save();
    _notify();
  }

  Future<bool> ensureDailyRound({DateTime? now}) async {
    final key='recommendation.daily-round.v1:$activeId',today=localDay(now??DateTime.now());
    if(preferences.getString(key)==today)return false;
    await nextBatch();
    if(!await preferences.setString(key,today))throw StateError('Recommendation day was not saved');
    return true;
  }
  Future<void> nextBatch() async {
    final state = _state(activeId);
    _rotationSnapshot[activeId] = Map.of(_shown[activeId] ?? {});
    state['round'] = (state['round'] as num? ?? 0).toInt() + 1;
    await _save();
    _notify();
  }

  Map<String, double> get learned {
    final learned = <String, double>{};
    for (final value in (_state(activeId)['history'] as Map? ?? {})
        .values
        .whereType<Map>()) {
      final seconds = (value['watchedSeconds'] as num? ?? 0).toDouble();
      if (seconds < RecommendationConfig.meaningfulSeconds) continue;
      final item =
          ContentItem.fromJson(Map<String, dynamic>.from(value['item']));
      final weight =
          ['high_completion', 'completed'].contains(value['engagement'])
              ? RecommendationConfig.highCompletionWeight
              : 1.0;
      for (final genre in item.genres) {
        learned[genre] = (learned[genre] ?? 0) + weight;
      }
    }
    return learned;
  }

  List<RankedContent> rank(Iterable<ContentItem> candidates,
      {int limit = RecommendationConfig.count}) {
    final state = _state(activeId),
        history = state['history'] as Map? ?? {},
        preferences = learned;
    final exclude = {
      ...List<String>.from(state['watched'] ?? []),
      ...List<String>.from(state['notInterested'] ?? [])
    };
    final meaningful = history.values
        .whereType<Map>()
        .where((h) =>
            (h['watchedSeconds'] as num? ?? 0) >=
            RecommendationConfig.meaningfulSeconds)
        .length;
    final seedFactor =
            1 / (1 + meaningful / RecommendationConfig.behaviorRampViews),
        behaviorFactor = 1 - seedFactor;
    final round = (state['round'] as num? ?? 0).toInt();
    final rotation = limit <= RecommendationConfig.count
        ? _rotationSnapshot[activeId] ?? <String, int>{}
        : <String, int>{};
    final scores = <RankedContent>[];
    for (final item in mergeCandidates(candidates)) {
      if (!['movie', 'tv', 'variety', 'animation', 'documentary']
          .contains(item.contentType)) continue;
      final key = logicalKey(item);
      if (confirmedIdentityKeys(item).any(exclude.contains) ||
          (history[key] is Map && history[key]['completed'] == true)) continue;
      final reliable = item.ratings
          .where((r) =>
              r.value >= RecommendationConfig.minimumRating &&
              r.votes >= RecommendationConfig.minimumVotes)
          .toList();
      if (reliable.isEmpty) continue;
      final seeds = item.isTv ? active.tvSeeds : active.movieSeeds;
      final words = '${item.title} ${item.overview} ${item.genres.join(' ')}';
      bool match(String seed) => seed == '恋爱综艺'
          ? item.isTv &&
              RegExp('恋爱|恋综|心动|相亲').hasMatch(words) &&
              RegExp('综艺|真人秀').hasMatch(words)
          : seed == '美食纪录片'
              ? RegExp('美食|饮食|料理|烹饪|食物|舌尖|风味|風味|寻味|尋味').hasMatch(words) &&
                  RegExp('纪录').hasMatch(words)
              : seed == '纪录片'
                  ? item.genres.any((g) => g.contains('纪录'))
                  : item.genres.contains(seed);
      final matched = seeds.where(match).toList();
      final typeMatch = active.contentTypes.any((type) =>
          type == item.contentType ||
          (type == 'animation' && item.genres.contains('动画')) ||
          (type == 'documentary' && item.genres.any((g) => g.contains('纪录'))));
      final adjacent = matched.isEmpty &&
          seeds.any((seed) => seed == '恋爱综艺'
              ? RegExp('爱情|情感|真人秀').hasMatch(words)
              : seed == '美食纪录片'
                  ? RegExp('纪录').hasMatch(words)
                  : seed == '动画'
                      ? RegExp('动画').hasMatch(words)
                      : false);

      final behavior =
          item.genres.fold<double>(0, (sum, g) => sum + (preferences[g] ?? 0)) /
              max(1, meaningful);
      final quality = reliable.map((r) => r.value).reduce(max);
      final age = DateTime.now().year -
          (int.tryParse(item.year) ?? DateTime.now().year - 10);
      // Stable exploration changes by batch without introducing low-quality candidates.
      final exploration = matched.isEmpty && behavior == 0
          ? RecommendationConfig.explorationBonus *
              ((key.codeUnits.fold(0, (a, b) => a + b) + round * 7) % 13) /
              13
          : 0.0;
      final score = quality *
              (RecommendationConfig.qualityWeight +
                  (active.highRating
                      ? RecommendationConfig.highRatingQualityBonus
                      : 0)) +
          matched.length * RecommendationConfig.seedWeight * seedFactor +
          (typeMatch ? RecommendationConfig.seedWeight * .55 * seedFactor : 0) +
          (adjacent ? RecommendationConfig.seedWeight * .35 * seedFactor : 0) +
          behavior * RecommendationConfig.behaviorWeight * behaviorFactor +
          (age >= 0 && age < RecommendationConfig.freshnessYears
              ? RecommendationConfig.freshnessBonus
              : 0) +
          exploration;
      final reason = matched.isNotEmpty
          ? '因为你喜欢${active.highRating ? '高分' : ''}${matched.first == '剧情' ? '文艺 / 剧情' : matched.first}内容'
          : behavior > 0
              ? '根据你最近的实际观看'
              : adjacent
                  ? '与你的偏好相邻 · 高评分'
                  : '高口碑推荐 · 探索';
      scores.add(RankedContent(item, score, reason));
    }
    final selected = <RankedContent>[];
    // Same additive diversity penalties, evaluated once per chosen item rather
    // than repeatedly inside a full sort comparator on every selection.
    final effective = scores.map((r) => r.score).toList();
    while (scores.isNotEmpty && selected.length < limit) {
      var best = 0;
      for (var i = 1; i < scores.length; i++) {
        final recency = rotation[logicalKey(scores[i].item)] ?? -1,
            bestRecency = rotation[logicalKey(scores[best].item)] ?? -1;
        if (recency < bestRecency ||
            (recency == bestRecency && effective[i] > effective[best]))
          best = i;
      }
      final next = scores.removeAt(best);
      effective.removeAt(best);
      // Sparse profiles reduce confidence, never the size of a quality-qualified batch.
      selected.add(next);
      for (var i = 0; i < scores.length; i++) {
        final item = scores[i].item, chosen = next.item;
        effective[i] -= (item.genres.isNotEmpty &&
                    chosen.genres.isNotEmpty &&
                    item.genres.first == chosen.genres.first
                ? RecommendationConfig.diversityPenalty
                : 0) +
            (item.cast.isNotEmpty && chosen.cast.contains(item.cast.first)
                ? RecommendationConfig.actorPenalty
                : 0) +
            (item.providerIds['tmdbCollection'] != null &&
                    item.providerIds['tmdbCollection'] ==
                        chosen.providerIds['tmdbCollection']
                ? RecommendationConfig.seriesPenalty
                : 0);
      }
    }
    return selected;
  }

  Future<void> rememberBatch(List<RankedContent> batch,
      {String? profileId, int? round}) async {
    final owner = profileId ?? activeId;
    final state = _state(owner),
        list = List<dynamic>.from(state['batches'] ?? []);
    final keys = batch.map((r) => logicalKey(r.item)).toList();
    final shown = _shown.putIfAbsent(owner, () => {});
    for (final key in keys) {
      shown[key] = round ?? (state['round'] as num? ?? 0).toInt();
    }
    if (list.isNotEmpty &&
        list.last is Map &&
        list.last['round'] == (round ?? state['round']) &&
        listEquals(List<String>.from(list.last['items']), keys)) return;
    list.add({
      'profileId': owner,
      'round': round ?? state['round'] ?? 0,
      'date': DateTime.now().toIso8601String(),
      'items': keys
    });
    state['batches'] = list
        .skip(max(0, list.length - RecommendationConfig.maxBatches))
        .toList();
    await _save();
  }

  List<Map<String, dynamic>> get continueWatching => const [];
  // Kept as harmless compatibility methods for V1 callers; V2 never polls
  // FongMi or builds movie history from an external foreground application.
  Future<void> observe(int port, ContentItem? item,
      {bool resumeCurrent = false, String? profileId}) async {}
  Future<void> collectObservations({bool refresh = false}) async {}
  void applyObservation(Map raw) {
    final profileId = '${raw['profileId'] ?? ''}';
    if (!profiles.any((p) => p.id == profileId)) return;
    final title = '${raw['title'] ?? ''}'.trim();
    if (title.isEmpty) return;
    final artwork = Uri.tryParse('${raw['artwork'] ?? ''}');
    final poster =
        artwork != null && ['http', 'https', 'content'].contains(artwork.scheme)
            ? artwork
            : null;
    final existing =
        (_state(profileId)['history'] as Map? ?? {}).values.whereType<Map>();
    final matches = existing.where((h) {
      final i = h['item'] as Map? ?? {};
      return i['contentId'] == raw['itemKey'] ||
          normalizedTitle('${i['title'] ?? ''}') == normalizedTitle(title);
    }).toList();
    ContentItem item;
    try {
      item = ContentItem.fromJson(Map<String, dynamic>.from(raw['item'] ??
          (matches.length == 1 ? matches.single['item'] : null)));
    } catch (_) {
      item = ContentItem(
          id: 'fongmi:${normalizedTitle(title)}',
          isTv: false,
          kind: 'unknown',
          title: title,
          poster: poster,
          overview: '',
          date: '');
    }
    // An unrelated title must not inherit the searched item's metadata.
    if (normalizedTitle(title) != normalizedTitle(item.title) &&
        normalizedTitle(title) != normalizedTitle(item.originalTitle)) {
      item = ContentItem(
          id: 'fongmi:${normalizedTitle(title)}',
          isTv: false,
          kind: 'unknown',
          title: title,
          poster: poster,
          overview: '',
          date: '');
    }
    final history =
            Map<String, dynamic>.from(_state(profileId)['history'] ?? {}),
        key = logicalKey(item);
    final previous = Map<String, dynamic>.from(history[key] ?? {});
    if ((raw['time'] as num? ?? 0) <= (previous['sampleTime'] as num? ?? -1))
      return;
    final now = (raw['time'] as num?)?.toInt() ?? 0,
        position = (raw['position'] as num?)?.toInt() ?? 0,
        duration = (raw['duration'] as num?)?.toInt() ?? 0,
        artist = '${raw['artist'] ?? ''}';
    // A released/idle player cannot erase the last valid unfinished position.
    if (duration <= 0 ||
        position < 0 ||
        (raw['state'] == 1 &&
            position == 0 &&
            (previous['position'] as num? ?? 0) > 0)) return;
    var watched = (previous['watchedSeconds'] as num? ?? 0).toDouble();
    var episodeWatched = artist == previous['artist']
        ? (previous['episodeWatchedSeconds'] as num? ?? 0).toDouble()
        : 0.0;
    final gap = (now - (previous['sampleTime'] as num? ?? now)) / 1000;
    final delta =
        (position - (previous['position'] as num? ?? position)) / 1000;
    if (raw['state'] == 3 &&
        previous['state'] == 3 &&
        artist == previous['artist'] &&
        gap > 0 &&
        gap <= RecommendationConfig.maximumSampleGapSeconds &&
        delta > 0 &&
        delta <=
            gap * RecommendationConfig.maximumPlaybackSpeed +
                RecommendationConfig.seekToleranceSeconds) {
      watched += min(delta, gap);
      episodeWatched += min(delta, gap);
    }
    final completed = duration > 0 &&
        position / duration >= RecommendationConfig.completed &&
        episodeWatched >= RecommendationConfig.minimumCompletionSeconds &&
        episodeWatched >= duration / 1000 * RecommendationConfig.highCompletion;
    history[key] = {
      'profileId': profileId,
      'item': item.toJson(),
      'artist': artist,
      'position': position,
      'duration': duration,
      'state': raw['state'],
      'sampleTime': now,
      'watchedSeconds': watched,
      'episodeWatchedSeconds': episodeWatched,
      'engagement': completed
          ? 'completed'
          : duration > 0 &&
                  episodeWatched >=
                      duration / 1000 * RecommendationConfig.highCompletion
              ? 'high_completion'
              : watched >= RecommendationConfig.meaningfulSeconds
                  ? 'substantial'
                  : 'brief',
      'completed': completed,
      'updated': DateTime.fromMillisecondsSinceEpoch(now).toIso8601String(),
      'episodes': {
        ...List<String>.from(previous['episodes'] ?? []),
        if (artist.isNotEmpty) artist
      }.toList()
    };
    _trimHistory(history);
    _state(profileId)['history'] = history;
  }

  static bool _trimHistory(Map<String, dynamic> history) {
    if (history.length <= RecommendationConfig.maxHistory) return false;
    final sorted = history.keys.toList()
      ..sort((a, b) =>
          '${history[a]['updated']}'.compareTo('${history[b]['updated']}'));
    for (final key
        in sorted.take(history.length - RecommendationConfig.maxHistory)) {
      history.remove(key);
    }
    return true;
  }

  Future<void> resetLearning() async {

    _data.remove(activeId);
    _shown.remove(activeId);
    _rotationSnapshot.remove(activeId);
    _state(activeId);
    await _save();
    _notify();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Movie sessions report player results through MovieWatchStateStore.
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}


