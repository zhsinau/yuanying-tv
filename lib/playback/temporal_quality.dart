import '../models/content_item.dart';
import '../providers/personalization.dart';
import 'recent_releases.dart';

/// Rating floor never falls; empty slots move only to an older time bucket.
List<ContentItem> temporalQuality(Iterable<ContentItem> candidates,
    {DateTime? now, int limit = 10}) {
  final today = now ?? DateTime.now(),
      buckets = List.generate(4, (_) => <ContentItem>[]);
  final unique = mergeCandidates(candidates)
      .where((c) => c.rating >= 7 && c.year.isNotEmpty);
  for (final item in unique) {
    final date = DateTime.tryParse(
        item.date.length == 4 ? '${item.date}-01-01' : item.date);
    if (date == null || date.isAfter(today)) continue;
    final bucket = date.isAfter(addCalendarMonths(today, -12))
        ? 0
        : date.isAfter(addCalendarMonths(today, -36))
            ? 1
            : date.isAfter(addCalendarMonths(today, -60))
                ? 2
                : 3;
    buckets[bucket].add(item);
  }
  for (final b in buckets) {
    b.sort((a, b) => b.rating.compareTo(a.rating));
  }
  final result = <ContentItem>[];
  final quotas = [
    (limit * .4).round(),
    (limit * .3).round(),
    (limit * .2).round()
  ];
  quotas.add(limit - quotas.fold<int>(0, (a, b) => a + b));
  var overflow = 0;
  for (var i = 0; i < 4; i++) {
    final wanted = quotas[i] + overflow,
        take = buckets[i].take(wanted).toList();
    result.addAll(take);
    overflow = wanted - take.length;
  }
  return result;
}
