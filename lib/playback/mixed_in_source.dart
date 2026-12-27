import 'smart_preparation.dart';

/// Series: which source folders hold another show. A share can carry this
/// show's title and still hold a different one, and uploaders rewrite folder
/// names, so neither tells. The length of each episode does: every copy of an
/// episode runs (almost) the same time.
///
/// A folder is judged against the other shares only where at least two of them
/// agree on an episode's length, and at least twice as many as agree with the
/// folder itself or with any other length. It takes three such episodes. Other
/// cuts of the same show stay: they are all longer or all shorter, often by a
/// fixed amount, while another show is longer here and shorter there.
///
/// Returns true for another show, false for a folder that fits; a folder that
/// cannot be judged is absent.
///
/// This runs on the UI thread several times while a page opens, with hundreds
/// of folders for a popular show, so the work must stay close to the number of
/// files: what an episode's other copies agree on is worked out once per
/// distinct length and once per share, not once per file.
Map<String, bool> mixedInSources(Iterable<SmartCandidate> input) {
  const same = 5, apart = 60;
  final bySlot = <String, _Lengths>{}, bySource = <String, Map<String, SmartCandidate>>{};
  final seen = <String>{};
  for (final c in input) {
    if (c.seconds < 300 || !seen.add('${c.source}:${c.file}:${c.slot}')) continue;
    bySlot.putIfAbsent(c.slot, () => _Lengths(same, apart)).add(c.seconds, c.source.split(':').first);
    bySource.putIfAbsent(c.source, () => {}).putIfAbsent(c.slot, () => c);
  }
  final out = <String, bool>{};
  for (final entry in bySource.entries) {
    final own = entry.key.split(':').first;
    final differences = <int>[], ratios = <double>[];
    for (final row in entry.value.entries) {
      final length = row.value.seconds, usual = bySlot[row.key]!.usualFor(own);
      if (usual == null) continue;
      differences.add(length - usual);
      ratios.add((length - usual).abs() / usual);
    }
    if (differences.length < 3) continue;
    final shift = ([...differences]..sort())[differences.length ~/ 2];
    bool most(Iterable<int> off) => off.length >= 3 && off.length * 3 >= differences.length * 2;
    final off = differences.where((d) => d.abs() > apart).toList();
    ratios.sort();
    out[entry.key] = most(off) && most(differences.where((d) => (d - shift).abs() > apart)) &&
        (off.any((d) => d > 0) && off.any((d) => d < 0) || ratios[ratios.length ~/ 2] >= .25);
  }
  return out;
}

/// The lengths one episode has in all shares.
class _Lengths {
  final int same, apart;
  _Lengths(this.same, this.apart);
  final _shares = <int, Set<String>>{}, _agreeing = <int, Set<String>>{};
  final _usual = <String, int?>{};
  // Of equally common lengths the one seen first counts: per length the first
  // share that has it and when, and when another share had it too.
  final _first = <int, (String, int)>{}, _other = <int, int>{};
  var _count = 0;

  void add(int seconds, String share) {
    _count++;
    _shares.putIfAbsent(seconds, () => {}).add(share);
    if (_first.putIfAbsent(seconds, () => (share, _count)).$1 != share) _other.putIfAbsent(seconds, () => _count);
  }

  Set<String> _agree(int seconds) => _agreeing[seconds] ??= {
    for (var s = seconds - same; s <= seconds + same; s++) ...?_shares[s],
  };

  /// The length the shares other than [own] agree on, or null when fewer than
  /// two do or another length has more than half as many behind it.
  int? usualFor(String own) => _usual.putIfAbsent(own, () {
    var usual = 0, support = 0, seen = 0;
    for (final seconds in _shares.keys) {
      final (share, at) = _first[seconds]!;
      final when = share == own ? _other[seconds] : at;
      if (when == null) continue;
      final all = _agree(seconds), count = all.length - (all.contains(own) ? 1 : 0);
      if (count > support || count == support && when < seen) { support = count; usual = seconds; seen = when; }
    }
    if (support < 2) return null;
    for (final seconds in _shares.keys) {
      if ((seconds - usual).abs() > apart && support < 2 * _agree(seconds).length) return null;
    }
    return usual;
  });
}

/// Series still airing: which folders hold episodes that cannot be out yet.
/// Covers what lengths cannot: a show that has just started, or a folder
/// without an episode in common.
///
/// [aired] is the count Douban gives. It can lag, so an episode two other
/// shares hold is out as well. One or two episodes more are left alone, they
/// may be early; from three on the folder belongs to another show. Nothing is
/// said without three other shares to compare with.
///
/// Returns true for such a folder and false for one within the count.
Map<String, bool> aheadOfAiring(Iterable<SmartCandidate> input, {required int aired, required int season}) {
  final folders = <String, int>{}, holders = <int, Set<String>>{};
  for (final c in input) {
    final parts = c.slot.split(':');
    final n = parts.length == 2 && parts.first == '$season' ? int.tryParse(parts.last) : null;
    if (n == null) continue;
    if ((folders[c.source] ?? -1) < n) folders[c.source] = n;
    holders.putIfAbsent(n, () => {}).add(c.source.split(':').first);
  }
  final shares = {for (final s in folders.keys) s.split(':').first};
  final out = <String, bool>{};
  if (shares.length < 4) return out;
  for (final e in folders.entries) {
    final own = e.key.split(':').first;
    var known = aired;
    for (final h in holders.entries) {
      if (h.key > known && h.value.where((s) => s != own).length >= 2) known = h.key;
    }
    out[e.key] = e.value - known >= 3;
  }
  return out;
}

/// Another show by length or by count. A folder whose lengths fit stays even
/// when it is ahead: that is this show, early.
Map<String, bool> foreignSeriesSources(Iterable<SmartCandidate> input, {int? aired, int season = 1}) {
  final rows = input.toList();
  return {
    if (aired != null) ...aheadOfAiring(rows, aired: aired, season: season),
    ...mixedInSources(rows),
  };
}
