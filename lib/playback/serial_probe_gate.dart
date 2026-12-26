import 'dart:convert';

import '../models/content_item.dart';
import 'season_title.dart';
import 'smart_preparation.dart';

/// Whether a TV series has finished airing, and how many episodes it has.
///
/// Only explicit evidence counts. Unknown stays unknown, and an unknown or
/// airing series keeps the existing automatic discovery behaviour.
class SerialCompletion {
  /// true: finished airing; false: still airing; null: unknown.
  final bool? finished;
  final int? total;
  final String source;
  const SerialCompletion(this.finished, this.total, this.source);
  static const unknown = SerialCompletion(null, null, 'unknown');
  @override
  String toString() => 'SerialCompletion($finished,$total,$source)';
}

final _finishedInfo = RegExp(r'^\s*(?:(\d{1,4})\s*集全|全\s*(\d{1,4})\s*集)\s*$');
final _airingInfo = RegExp(r'更新|更至|连载|播出中');
final _declaredTotal = RegExp(r'(?:全|共)(\d{1,3})集');

/// Season for slot keys `season:episode`. The discovered slots win when they
/// agree on one season; otherwise the title's "第N季" (default 1) is used.
int serialSlotSeason(String title, Iterable<String> slots) {
  final seasons = <int>{};
  for (final slot in slots) {
    final parts = slot.split(':');
    if (parts.length != 2) continue;
    final s = int.tryParse(parts.first);
    if (s != null) seasons.add(s);
  }
  if (seasons.length == 1) return seasons.single;
  return titleSeasonNumber(title) ?? 1;
}

bool _acceptable(SmartChoice? choice) =>
    choice != null &&
    [choice.selected, ...choice.backups].any((c) => c.usable && c.satisfactory);

/// Episodes out so far, from Douban's "更新至11集" for this very entry. Null for
/// a finished series and wherever Douban gives no count.
int? doubanAired(ContentItem item) {
  final p = item.popularity, douban = item.providerIds['douban'];
  if (douban == null || item.key != 'douban:$douban' || p['episodesInfoSubject'] != douban) return null;
  final n = int.tryParse(RegExp(r'^\s*(?:更新至?|更至)\s*(?:第\s*)?(\d{1,4})\s*集').firstMatch(p['episodesInfo'] ?? '')?[1] ?? '');
  return n == null || n < 1 ? null : n;
}

/// Combines trusted metadata with resource declarations.
///
/// Order: explicit Douban detail text ("24集全" / "更新至11集"), TMDB status for
/// single-season entries, a unique share declaration ("全24集"), then a
/// verified Douban planned count whose every episode already has a usable
/// candidate (episodes cannot be found before they air).
SerialCompletion serialCompletion(ContentItem item, Map<String, SmartChoice> choices, int season) {
  final p = item.popularity;
  final douban = item.providerIds['douban'];
  final doubanVerified = douban != null && item.key == 'douban:$douban';
  if (doubanVerified && p['episodesInfoSubject'] == douban) {
    final info = p['episodesInfo'] ?? '';
    final done = _finishedInfo.firstMatch(info);
    if (done != null) {
      final n = int.tryParse(done[1] ?? done[2]!);
      if (n != null && n > 0) return SerialCompletion(true, n, 'douban:episodes_info');
    }
    if (_airingInfo.hasMatch(info)) return const SerialCompletion(false, null, 'douban:episodes_info');
  }
  final tmdbStatus = p['tmdbStatus'];
  if (tmdbStatus != null && item.providerIds['tmdb'] != null) {
    if (tmdbStatus == 'Returning Series' || tmdbStatus == 'In Production') {
      // A multi-season entry may still have a finished season; stay unknown.
      if (p['tmdbSeasons'] == '1') return const SerialCompletion(false, null, 'tmdb:status');
    } else if ((tmdbStatus == 'Ended' || tmdbStatus == 'Canceled') && p['tmdbSeasons'] == '1') {
      final n = int.tryParse(p['tmdbEpisodes'] ?? '');
      if (n != null && n > 0) return SerialCompletion(true, n, 'tmdb:status');
    }
  }
  final declared = <int>{
    for (final c in choices.values)
      for (final m in _declaredTotal.allMatches(c.selected.label)) int.parse(m[1]!)
  };
  if (declared.length == 1 && declared.single > 0) {
    return SerialCompletion(true, declared.single, 'resource:declared');
  }
  if (doubanVerified && p['episodeCountSubject'] == douban &&
      p['episodeCountSource'] == 'douban-detail:episodes_count') {
    final n = int.tryParse(p['totalEpisodes'] ?? '');
    if (n != null && n > 0 && n <= 5000 &&
        [for (var i = 1; i <= n; i++) choices['$season:$i']].every((c) =>
            c != null && [c.selected, ...c.backups].any((r) => r.usable))) {
      return SerialCompletion(true, n, 'douban:episodes_count+coverage');
    }
  }
  return SerialCompletion.unknown;
}

/// The first episode the profile has not finished, from its last played
/// episode. Null when nothing was played or the episode identity is not a plain
/// episode of this season (callers then treat every episode as ahead).
int? serialResumeEpisode({required String? lastEpisodeKey, required bool lastWatched, required int season}) {
  if (lastEpisodeKey == null) return null;
  try {
    final key = jsonDecode(lastEpisodeKey);
    if (key is! List || key.length != 4 || key[2] != 'tv') return null;
    final slot = key[3];
    if (slot is! List || slot.length != 5 || slot[0] != 'episode' || slot[3] != null || slot[4] != null) return null;
    final s = slot[1] ?? 1, e = slot[2];
    if (s is! int || e is! int || e < 1 || s != season) return null;
    return lastWatched ? e + 1 : e;
  } catch (_) {
    return null;
  }
}

/// Why automatic discovery may be skipped for a TV series, or null to keep the
/// existing schedule. Manual "重新探查" never consults this gate.
///
/// - `watched`: the series finished airing and the profile has finished every
///   episode. Rewatching an earlier episode moves the resume point back, which
///   re-enables discovery for the episodes ahead of it.
/// - `satisfied`: the series finished airing and every episode still ahead of
///   the resume point already has a usable 4K high-bitrate candidate
///   (the unchanged [SmartCandidate.satisfactory] rule).
String? serialProbeSkip({required SerialCompletion completion,
    required Map<String, SmartChoice> choices, required int season, int? resumeEpisode}) {
  final total = completion.total;
  if (completion.finished != true || total == null || total < 1) return null;
  final start = resumeEpisode == null || resumeEpisode < 1 ? 1 : resumeEpisode;
  if (start > total) return 'watched';
  for (var i = start; i <= total; i++) {
    if (!_acceptable(choices['$season:$i'])) return null;
  }
  return 'satisfied';
}
