import 'release_semantics.dart';
import '../models/content_item.dart';
import 'context_qualification.dart';
import 'resource.dart';

enum CandidateDisposition { confirmed, suspected, rejected }

/// Display evidence never upgrades automatic identity confidence.
class CandidateQualification {
  static bool sourceMatches(ContentItem movie, String source) =>
      ContextQualifier.titles(movie)
          .any((t) => ContextQualifier.titleMatch(t, source));
  static int physicalMain(ShareFile f, List<ShareFile> siblings) {
    if (!f.isVideo) return 0;
    final sizes = siblings.where((v) => v.isVideo).map((v) => v.size).toList()
      ..sort();
    return 20 +
        (f.duration >= 3600
            ? 50
            : f.duration >= 1800
                ? 20
                : 0) +
        (f.size >= 1000000000 ? 15 : 0) +
        (sizes.isNotEmpty && f.size >= sizes.last * .85 ? 15 : 0);
  }

  static CandidateDisposition classify(
      ContentItem movie, ShareFile f, List<ShareFile> siblings, Qualification q,
      {Iterable<double> confirmedDurations = const []}) {
    final parts = f.path.split('/').where((s) => s.isNotEmpty).toList();
    final near = parts.skip(parts.length > 1 ? parts.length - 2 : 0).join('/');
    Set<int> ys = ContextQualifier.years(f.name);
    if (ys.isEmpty)
      for (final p in parts.reversed.skip(1)) {
        ys = ContextQualifier.years(p);
        if (ys.isNotEmpty) break;
      }
    final year = int.tryParse(movie.year) ?? 0;
    final targetSeries =
            ContextQualifier.series('${movie.title} ${movie.originalTitle}'),
        localSeries = ContextQualifier.series(near);
    final durationConflict =
        q.reasons.contains('INCOMPATIBLE_FEATURE_DURATION');
    if (q.confidence == 'REJECT' ||
        durationConflict ||
        q.main == 0 && q.reasons.contains('EXTRA_EPISODE_OR_UNOFFICIAL') ||
        !f.isVideo ||
        physicalMain(f, siblings) < 70 ||
        ys.isNotEmpty && !ys.contains(year) ||
        targetSeries.isNotEmpty &&
            localSeries.isNotEmpty &&
            targetSeries.intersection(localSeries).isEmpty ||
        ContextQualifier.extras.hasMatch(near) ||
        ReleaseSemantics.capture(near) ||
        ContextQualifier.version.hasMatch(near) ||
        ReleaseSemantics.episode(f.path) ||
        ContextQualifier.foreignTitleConflict(movie, f) ||
        ReleaseSemantics.otherMedia(movie, f.share.name))
      return CandidateDisposition.rejected;
    if (q.confirmed) return CandidateDisposition.confirmed;
    if (!sourceMatches(movie, f.share.name))
      return CandidateDisposition.rejected;
    // This is frozen PROBABLE evidence, not a new auto-confirm threshold.
    if (q.identity >= ContextQualifier.probableIdentity)
      return CandidateDisposition.suspected;
    // A correctly labelled source plus actual long movie file is useful to a
    // human even when the folder is abbreviated; keep bounded, never auto-sign.
    if (f.duration >= 3600 &&
        physicalMain(f, siblings) >= 70 &&
        (!ContextQualifier.descriptive(f.name) || q.identity > 0))
      return CandidateDisposition.suspected;
    final durations = [
      ...confirmedDurations,
      if (movie.runtimeMinutes != null) movie.runtimeMinutes! * 60.0
    ];
    if (durations.any((d) =>
        d >= 3600 &&
        (f.duration - d).abs() <= 90 &&
        (f.duration - d).abs() <= d * .015))
      return CandidateDisposition.suspected;
    return CandidateDisposition.rejected;
  }
}
