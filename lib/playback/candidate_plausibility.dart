import '../models/content_item.dart';
import 'context_qualification.dart';
import 'release_semantics.dart';
import 'resource.dart';

class CheapCandidateRank {
  final ShareCandidate candidate;
  final int score;
  final bool archive, credible;
  const CheapCandidateRank(
      this.candidate, this.score, this.archive, this.credible);
}

class CandidatePlausibility {
  static CheapCandidateRank rank(ContentItem target, ShareCandidate candidate) {
    final text = candidate.name;
    final matched = ContextQualifier.titles(target).any((t) =>
        ContextQualifier.titleMatch(t, text) ||
        ContextQualifier.phonetic(t, text) != null);
    final year = int.tryParse(target.year) ?? 0;
    final years = ContextQualifier.years(text)
      ..removeAll(
          ContextQualifier.years('${target.title} ${target.originalTitle}'));
    final conflict = years.isNotEmpty && !years.contains(year);
    final other = ReleaseSemantics.otherMedia(target, text) ||
        ReleaseSemantics.episode(text);
    final capture = ReleaseSemantics.capture(text);
    final extras =
        RegExp(r'trailer|sample|预告|花絮|解说', caseSensitive: false).hasMatch(text);
    final release = RegExp(
            r'web[ ._-]*(?:dl|rip)|bluray|remux|1080p|2160p|4k|uhd|\bdv\b|hdr|流媒体(?:正式)?版',
            caseSensitive: false)
        .hasMatch(text);
    final archive =
        RegExp(r'\.(zip|rar|7z)(?:$|[\s\]])|压缩包', caseSensitive: false)
            .hasMatch(text);
    final size =
        RegExp(r'(\d+(?:\.\d+)?)\s*(kb|mb|gb|tb)', caseSensitive: false)
            .firstMatch(text);
    final tiny = size != null &&
        ((size[2]!.toLowerCase() == 'kb') ||
            size[2]!.toLowerCase() == 'mb' && double.parse(size[1]!) < 50);
    final score = (matched ? 60 : 0) +
        (years.contains(year) ? 20 : 0) -
        (conflict ? 100 : 0) +
        (release ? 20 : 0) -
        (other ? 80 : 0) -
        (capture || extras ? 60 : 0) -
        (tiny ? 40 : 0) +
        (RegExp(r'电影|\bmovie\b|\bfilm\b', caseSensitive: false).hasMatch(text)
            ? 10
            : 0) +
        (size != null && release && !tiny ? 8 : 0) +
        (RegExp(r'\.(mkv|mp4|m2ts|ts)(?:$|\s)', caseSensitive: false)
                .hasMatch(text)
            ? 5
            : 0);
    return CheapCandidateRank(candidate, score, archive,
        matched && !conflict && !other && !capture && !extras && !tiny);
  }

  static List<ShareCandidate> select(
      ContentItem target, Iterable<ShareCandidate> input) {
    final seen = <String>{};
    final order = <String, int>{};
    final rows = input
        .where((c) => seen.add(c.shareId))
        .map((c) {
          order[c.shareId] = order.length;
          return rank(target, c);
        })
        .where((r) => r.credible)
        .toList()
      ..sort((a, b) {
        if (a.archive != b.archive) return a.archive ? 1 : -1;
        final score = b.score.compareTo(a.score);
        if (score != 0) return score;
        final time = (b.candidate.sourceTime?.millisecondsSinceEpoch ?? 0)
            .compareTo(a.candidate.sourceTime?.millisecondsSinceEpoch ?? 0);
        return time != 0
            ? time
            : order[a.candidate.shareId]!
                .compareTo(order[b.candidate.shareId]!);
      });
    final archives = rows.where((r) => r.archive).take(1).toList();
    final directs = rows.where((r) => !r.archive).take(8 - archives.length);
    return [...directs, ...archives].map((r) => r.candidate).toList();
  }
}
