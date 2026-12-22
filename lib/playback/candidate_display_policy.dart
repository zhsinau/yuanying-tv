import 'package:shared_preferences/shared_preferences.dart';
import '../models/content_item.dart';
import 'candidate_qualification.dart';
import 'context_qualification.dart';
import 'release_semantics.dart';
import 'resource.dart';

enum CandidateDisplayPreset { strict, standard, wide }

extension CandidateDisplayLabel on CandidateDisplayPreset {
  String get label => ['严格', '标准', '宽松'][index];
}

class CandidateDisplayPreferences {
  static String key(String type) => 'candidate.display.$type.v1';
  static CandidateDisplayPreset load(SharedPreferences prefs, String type) =>
      CandidateDisplayPreset.values.firstWhere(
          (p) => p.name == prefs.getString(key(type)),
          orElse: () => CandidateDisplayPreset.standard);
  static Future<bool> save(
          SharedPreferences prefs, String type, CandidateDisplayPreset p) =>
      prefs.setString(key(type), p.name);
}

/// Display only. No scheduler, auto qualification or default-selection caller
/// may consume these presets. STANDARD delegates to the unchanged classifier.
class MovieCandidateDisplayPolicy {
  static CandidateDisposition classify(ContentItem m, ShareFile f,
      List<ShareFile> siblings, Qualification q, CandidateDisplayPreset preset,
      {Iterable<double> confirmedDurations = const []}) {
    final old = CandidateQualification.classify(m, f, siblings, q,
        confirmedDurations: confirmedDurations);
    if (preset == CandidateDisplayPreset.standard) return old;
    if (preset == CandidateDisplayPreset.strict)
      return old == CandidateDisposition.confirmed
          ? old
          : CandidateDisposition.rejected;
    if (old != CandidateDisposition.rejected) return old;
    if (hardConflict(m, f, q)) return CandidateDisposition.rejected;
    final titles = ContextQualifier.titles(m);
    final exactFile = titles.any((t) => ContextQualifier.titleMatch(t, f.name));
    final parents = f.path.split('/').where((s) => s.isNotEmpty).toList();
    if (parents.isNotEmpty) parents.removeLast();
    final exactParent = parents
        .any((p) => titles.any((t) => ContextQualifier.titleMatch(t, p)));
    final source = CandidateQualification.sourceMatches(m, f.share.name);
    final physical = CandidateQualification.physicalMain(f, siblings);
    // Strong acquired file/parent identity may compensate a weak source label.
    if (q.identity >= 70 && physical >= 70 && (exactFile || exactParent))
      return CandidateDisposition.suspected;
    // Missing duration is not conflicting duration. A neutral short filename
    // needs both parent and source proof; arbitrary foreign titles do not inherit.
    if (f.duration == 0 &&
        f.size >= 1000000000 &&
        (exactFile ||
            exactParent && source && !ContextQualifier.descriptive(f.name)))
      return CandidateDisposition.suspected;
    return CandidateDisposition.rejected;
  }

  static bool hardConflict(ContentItem m, ShareFile f, Qualification q) {
    if (!f.isVideo ||
        q.confidence == 'REJECT' ||
        q.reasons.contains('INCOMPATIBLE_FEATURE_DURATION') ||
        ContextQualifier.foreignTitleConflict(m, f) ||
        ReleaseSemantics.episode(f.path) ||
        ContextQualifier.extras.hasMatch(f.path) ||
        ReleaseSemantics.capture(f.path) ||
        ContextQualifier.version.hasMatch(f.path) ||
        ReleaseSemantics.otherMedia(m, f.share.name)) return true;
    final parts = f.path.split('/').where((s) => s.isNotEmpty).toList();
    var years = ContextQualifier.years(f.name);
    if (years.isEmpty) {
      for (final p in parts.reversed.skip(1)) {
        years = ContextQualifier.years(p);
        if (years.isNotEmpty) break;
      }
    }
    if (years.isNotEmpty && !years.contains(int.tryParse(m.year))) return true;
    final ts = ContextQualifier.series('${m.title} ${m.originalTitle}'),
        cs = ContextQualifier.series(
            parts.skip(parts.length > 1 ? parts.length - 2 : 0).join('/'));
    return ts.isNotEmpty && cs.isNotEmpty && ts.intersection(cs).isEmpty;
  }
}

/// TV and variety policies are deliberately separate. An episode/date locator
/// is recognition evidence, not proof of which show owns the directory.
class TvCandidateDisplayPolicy {
  static bool admit(CandidateDisplayPreset p,
          {required bool titleEvidence,
          required bool episodeEvidence,
          required bool conflict}) =>
      !conflict &&
      (p == CandidateDisplayPreset.strict
          ? titleEvidence && episodeEvidence
          : p == CandidateDisplayPreset.standard
              ? titleEvidence || episodeEvidence
              : true);
}

class VarietyCandidateDisplayPolicy {
  static bool admit(CandidateDisplayPreset p,
          {required bool titleEvidence,
          required bool issueEvidence,
          required bool conflict}) =>
      !conflict &&
      (p == CandidateDisplayPreset.strict
          ? titleEvidence && issueEvidence
          : p == CandidateDisplayPreset.standard
              ? titleEvidence || issueEvidence
              : true);
}

/// Manual browsing admission only. An archive is never a media/READY object.
class RecoverableArchivePolicy {
  static bool supported(ShareFile f) => !f.directory &&
      RegExp(r'\.(zip|rar|7z)$', caseSensitive: false).hasMatch(f.name);
  static bool admit(ContentItem target, ShareFile f) {
    if (!supported(f)) return false;
    final text = '${f.share.name}\n${f.path}';
    final titles = ContextQualifier.titles(target);
    if (!titles.any((t) => ContextQualifier.titleMatch(t, text) ||
        ContextQualifier.provenanceParentMatch(t, text))) return false;
    final year = int.tryParse(target.year);
    final titleYears = ContextQualifier.years('${target.title} ${target.originalTitle}');
    var years = ContextQualifier.years(f.name)..removeAll(titleYears);
    if (years.isEmpty) years = ContextQualifier.years(f.path)..removeAll(titleYears);
    if (years.isEmpty) years = ContextQualifier.years(f.share.name)..removeAll(titleYears);
    if (year != null && years.isNotEmpty && !years.contains(year)) return false;
    final expected = target.providerIds['imdb'];
    final ids = RegExp(r'\btt\d{6,10}\b', caseSensitive: false)
        .allMatches(text).map((m) => m[0]!.toLowerCase()).toSet();
    if (expected != null && ids.isNotEmpty && !ids.contains(expected.toLowerCase())) return false;
    final ts = ContextQualifier.series('${target.title} ${target.originalTitle}');
    final cs = ContextQualifier.series(text);
    return !(ts.isNotEmpty && cs.isNotEmpty && ts.intersection(cs).isEmpty) &&
        !(target.contentType == 'movie' && ReleaseSemantics.episode(text)) &&
        !ReleaseSemantics.otherMedia(target, text) &&
        !ReleaseSemantics.capture(text) && !ContextQualifier.extras.hasMatch(text);
  }
}
