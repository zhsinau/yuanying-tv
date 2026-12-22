import 'smart_preparation.dart';

/// A declaration alone never caps episodes. Quarantine requires a disconnected
/// tail, contradictory progress, one upstream and independent lower coverage.
Map<String, List<String>> episodeAnomalies(Iterable<SmartCandidate> input, {Map<String,List<String>> previous=const {}}) {
  final rows = input.toList(), out = <String, List<String>>{};
  final observed=rows.map((c)=>c.slot).toSet();
  for(final entry in previous.entries)if(!observed.contains(entry.key))out[entry.key]=entry.value;
  int? n(SmartCandidate c) => int.tryParse(c.slot.split(':').last);
  final claims = <int>{
    for (final c in rows)
      for (final m in RegExp(r'(?:更新至?|更至|更)\s*(\d{1,3})集').allMatches(c.label))
        int.parse(m[1]!)
  };
  if (claims.isEmpty) return out;
  final declared = claims.reduce((a, b) => a > b ? a : b);
  final lowerShares = rows
      .where((c) => (n(c) ?? 999) <= declared)
      .map((c) => c.source.split(':').first)
      .toSet();
  if (lowerShares.length < 2) return out;
  final numbers = rows.map(n).whereType<int>().toSet();
  var frontier = declared;
  while (numbers.contains(frontier + 1)) frontier++;
  for (final c in rows) {
    final ep = n(c);
    if (ep == null || ep <= declared + 1) continue;
    final supporters = rows
        .where((r) => r.slot == c.slot)
        .map((r) => r.source.split(':').first)
        .toSet();
    var start = ep;
    while (numbers.contains(start - 1)) start--;
    if (supporters.length == 1 && start - frontier > 2) {
      out[c.slot] = [
        'SINGLE_UPSTREAM_TAIL',
        'GAP_AFTER_DECLARED_PROGRESS',
        'INDEPENDENT_LOWER_COVERAGE',
        'DECLARED_$declared',
        'TAIL_START_$start'
      ];
    }
  }
  return out;
}
