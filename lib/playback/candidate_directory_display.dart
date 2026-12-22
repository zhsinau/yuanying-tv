import 'episode_binding.dart';

/// Display projection only. No additional traversal, no persisted binding loss.
/// A fully observed single-folder wrapper may point at a known deeper binding.
List<EpisodeSourceBinding> compactDirectoryCandidates(
    List<EpisodeSourceBinding> candidates) {
  final byId = {for (final b in candidates) b.identity: b};
  EpisodeSourceBinding destination(EpisodeSourceBinding b) {
    final seen = <String>{};
    while (!b.extracted && !b.confirmed && b.complete &&
        seen.add(b.identity)) {
      final rows = b.snapshot.where((r) => r.available).toList();
      if (rows.length != 1 || !rows.single.file.directory) break;
      final child = byId['${b.share.shareId}:${rows.single.file.id}'];
      if (child == null || child.identity == b.identity ||
          child.snapshot.isEmpty || !child.complete) break;
      b = child;
    }
    return b;
  }
  final shown = <String>{};
  return [for (final b in candidates)
    if (shown.add(destination(b).identity)) destination(b)];
}
