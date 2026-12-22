import '../models/content_item.dart';
import 'context_qualification.dart';
import 'release_semantics.dart';
import 'resource.dart';

class ProvenanceQualification {
  static Qualification qualify(
      ContentItem movie, ShareFile file, List<ShareFile> siblings,
      {Iterable<double> corroboratingDurations = const []}) {
    final q = ContextQualifier.qualify(movie, file, siblings,
        corroboratingDurations: corroboratingDurations);
    final p = file.provenance;
    // Explicit child conflicts are vetoes, never repaired by inherited context.
    if (q.confidence == 'REJECT' || q.reasons.contains('UNKNOWN_ENGLISH_TITLE_REQUIRES_CONTEXT')) return q;
    if (p == null ||
        !file.accountOwned ||
        !p.continuous ||
        p.movieKey != movie.key ||
        p.movieYear != movie.year ||
        p.shareId != file.share.shareId ||
        !file.isVideo ||
        !file.ancestorFids.contains(p.generatedFid)) return q;
    final variants = ContextQualifier.titles(movie);
    // Long, unrelated descriptive Chinese child titles are conflicts. Short
    // abbreviations can inherit only through the remaining single-feature proof.
    var child = file.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
    if (!variants.any((t) =>
        ContextQualifier.titleMatch(t, child) ||
        ContextQualifier.phonetic(t, child) != null)) {
      child = child.replaceAll(
          RegExp(
              r'国语|中字|内封|国英双语|官中|外挂字幕|人工字幕|简体|繁体|精校|无水印|原画|正片|片源|主视频|视频文件|高清|超清|压制'),
          '');
      final targetChars = variants.join().split('').toSet();
      final unrelated = RegExp(r'[\u4e00-\u9fff]{4,}').allMatches(child).any(
          (m) =>
              m[0]!.split('').where(targetChars.contains).length <
              m[0]!.length / 2);
      if (unrelated)
        return Qualification(
            0,
            q.main,
            'REJECT',
            q.tier,
            q.qualityScore,
            q.resolution,
            q.bitrate,
            q.tags,
            [...q.reasons, 'ARCHIVE_DESCRIPTIVE_CHILD_CONFLICT']);
    }
    final sourceMatch =
        variants.any((t) => ContextQualifier.titleMatch(t, p.sourceTitle));
    final parentMatch = variants
        .any((t) => ContextQualifier.provenanceParentMatch(t, p.movieParent));
    final context = '${p.sourceTitle}\n${p.movieParent}\n${file.path}';
    final years = ContextQualifier.years(context)
      ..removeAll(
          ContextQualifier.years('${movie.title} ${movie.originalTitle}'));
    final ts = ContextQualifier.series('${movie.title} ${movie.originalTitle}');
    final cs = ContextQualifier.series(context);
    final conflict =
        years.isNotEmpty && !years.contains(int.tryParse(movie.year)) ||
            ts.isNotEmpty && cs.isNotEmpty && ts.intersection(cs).isEmpty ||
            ContextQualifier.foreignTitleConflict(movie, file) ||
            ReleaseSemantics.collection(context) ||
            ReleaseSemantics.episode(context) ||
            ReleaseSemantics.capture(context) ||
            ReleaseSemantics.otherMedia(movie, context) ||
            ContextQualifier.extras.hasMatch(file.path) ||
            ContextQualifier.version.hasMatch(context) ||
            q.main < 85 ||
            q.reasons.contains('INCOMPATIBLE_FEATURE_DURATION');
    final mains = siblings
        .where((f) =>
            f.isVideo &&
            f.duration >= 3600 &&
            !ContextQualifier.extras.hasMatch(f.name))
        .toList();
    if (!sourceMatch ||
        !parentMatch ||
        conflict ||
        mains.length != 1 ||
        mains.single.id != file.id) return q;
    return Qualification(
        90,
        q.main,
        'CONFIRMED',
        q.tier,
        q.qualityScore,
        q.resolution,
        q.bitrate,
        q.tags,
        [...q.reasons, 'CONTINUOUS_ARCHIVE_SINGLE_FEATURE_PROVENANCE']);
  }
}
