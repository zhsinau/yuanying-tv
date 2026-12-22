import '../models/content_item.dart';
import 'resource.dart';

class MovieMatcher {
  static final _excluded = RegExp(
      r'\b(CAM|HDCAM|TC|TS|TELESYNC)\b|枪版|抢先版|预告|解说|花絮|短评|删减片段|\b(EP\d+|S\d+E\d+)\b|第.{1,3}集',
      caseSensitive: false);
  static String normalize(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'[\s\p{P}]', unicode: true), '');
  static bool official(String name) => !_excluded.hasMatch(name);
  static bool matches(ContentItem movie, String name) {
    if (movie.contentType != 'movie' || !official(name) || movie.year.isEmpty)
      return false;
    final normalized = normalize(name);
    final titles = [movie.title, movie.originalTitle]
        .where((t) => normalize(t).length >= 2);
    if (!titles.any((t) => normalized.contains(normalize(t)))) return false;
    final years = RegExp(r'(?<!\d)(19\d{2}|20\d{2})(?!\d)')
        .allMatches(name)
        .map((m) => m.group(0))
        .toSet();
    // A short/common title without a year is not high-confidence evidence.
    return years.contains(movie.year) ||
        (years.isEmpty &&
            titles.any((t) =>
                normalize(t).length >= 5 && normalized.contains(normalize(t))));
  }

  static List<String> queries(ContentItem movie) => {
        // Indexes often omit years in titles. Verify year against the actual
        // file; do not spend the entire search budget on narrow index queries.
        movie.title.trim(),
        if (movie.originalTitle.isNotEmpty) movie.originalTitle.trim(),
        '${movie.title} ${movie.year}'.trim(),
      }.where((q) => q.isNotEmpty).take(3).toList();

  // Queue priority only: a vague collection title must still be inspected,
  // and every actual file retains the same strict title/year/official check.
  static double candidatePriority(ContentItem movie, String title) {
    final name = normalize(title);
    var score = matches(movie, title) ? 100.0 : 0.0;
    for (final alias in [movie.title, movie.originalTitle]) {
      if (normalize(alias).length >= 2 && name.contains(normalize(alias))) {
        score += 30;
        break;
      }
    }
    if (title.contains(movie.year) && movie.year.isNotEmpty) score += 15;
    if (!official(title)) score -= 100;
    return score;
  }
}

class ResourceRanker {
  static String specifications(ShareFile file) {
    final name = file.name.toUpperCase(), parts = <String>[];
    if (name.contains('2160') || RegExp(r'\b4K\b').hasMatch(name))
      parts.add('4K');
    else if (name.contains('1080'))
      parts.add('1080P');
    else if (name.contains('720')) parts.add('720P');
    if (RegExp(r'\bDV\b|DOLBY.VISION').hasMatch(name))
      parts.add('Dolby Vision');
    else if (name.contains('HDR')) parts.add('HDR');
    if (name.contains('ATMOS'))
      parts.add('Atmos');
    else if (name.contains('TRUEHD'))
      parts.add('TrueHD');
    else if (name.contains('DTS')) parts.add('DTS');
    if (name.contains('REMUX'))
      parts.add('REMUX');
    else if (name.contains('WEB-DL'))
      parts.add('WEB-DL');
    else if (name.contains('BLURAY')) parts.add('BluRay');
    if (file.size > 0)
      parts.add(file.size >= 1024 * 1024 * 1024
          ? '${(file.size / 1024 / 1024 / 1024).toStringAsFixed(1)}GB'
          : '${(file.size / 1024 / 1024).toStringAsFixed(0)}MB');
    return parts.isEmpty ? file.name : parts.join(' · ');
  }

  static double score(ShareFile file,
      {int? durationSeconds,
      double recentFailure = 0,
      bool codecIncompatible = false}) {
    final name = file.name.toUpperCase();
    var quality = 0.0;
    if (name.contains('2160') || name.contains('4K'))
      quality += 40;
    else if (name.contains('1080')) quality += 20;
    if (RegExp(r'\bDV\b|DOLBY.VISION').hasMatch(name))
      quality += 12;
    else if (name.contains('HDR')) quality += 6;
    if (name.contains('REMUX'))
      quality += 8;
    else if (name.contains('BLURAY') || name.contains('WEB-DL')) quality += 5;
    if (name.contains('ATMOS'))
      quality += 8;
    else if (name.contains('TRUEHD') || name.contains('DTS')) quality += 4;
    if (durationSeconds != null && durationSeconds > 0 && file.size > 0) {
      final mbps = file.size * 8 / durationSeconds / 1000000;
      if (mbps > 63)
        quality -= 26 + (mbps - 63) * 2;
      else if (mbps > 50) quality -= (mbps - 50) * 2;
    }
    return quality - recentFailure - (codecIncompatible ? 1000 : 0);
  }

  static List<ShareFile> rank(List<ShareFile> files,
      {int? durationSeconds, String? preferredId}) {
    final ranked = List<ShareFile>.of(files)
      ..sort((a, b) => score(b, durationSeconds: durationSeconds)
          .compareTo(score(a, durationSeconds: durationSeconds)));
    final index = ranked.indexWhere((f) => f.identity.id == preferredId);
    if (index > 0) ranked.insert(0, ranked.removeAt(index));
    return ranked;
  }
}
