import 'smart_preparation.dart';

/// Files of short clips named E00, which would be listed as "第 0 集". Only a
/// clip clearly much smaller than the episodes beside it counts; a real
/// episode 0 stays, and so does one there is nothing to compare with.
Set<String> episodeZeroClips(Iterable<SmartCandidate> candidates) {
  final rows = candidates.where((c) => !c.zip && c.bytes > 0).toList();
  final clips = <String>{};
  for (final zero in rows.where((c) => c.slot.endsWith(':0'))) {
    if (zero.seconds >= 20 * 60) continue;
    final season = zero.slot.split(':').first;
    List<int> sizes(bool Function(SmartCandidate) same) => [
          for (final c in rows)
            if (!c.slot.endsWith(':0') && c.slot.split(':').first == season && same(c)) c.bytes
        ]..sort();
    final beside = sizes((c) => c.source == zero.source);
    // Other shares may hold another quality: compare with their small copies.
    final all = beside.length >= 3 ? beside : sizes((_) => true);
    if (all.length < 3) continue;
    final usual = all[beside.length >= 3 ? all.length ~/ 2 : all.length ~/ 4];
    if (zero.bytes * 4 < usual) clips.add(zero.file);
  }
  return clips;
}

List<SmartCandidate> withoutEpisodeZeroClips(Iterable<SmartCandidate> candidates) {
  final clips = episodeZeroClips(candidates);
  return candidates.where((c) => !clips.contains(c.file)).toList();
}
