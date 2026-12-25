import 'release_semantics.dart';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/services.dart';
import '../models/content_item.dart';
import 'resource.dart';
import 'quality_preference.dart';

/// Android port of the frozen Phase8 context qualifier. Identity, main feature
/// and quality are separate; quality never repairs missing identity evidence.
class Qualification {
  final int identity, main, qualityScore;
  final String confidence, tier;
  final int? resolution;
  final double? bitrate;
  final List<String> tags, reasons;
  const Qualification(
      this.identity,
      this.main,
      this.confidence,
      this.tier,
      this.qualityScore,
      this.resolution,
      this.bitrate,
      this.tags,
      this.reasons);
  bool get confirmed => confidence == 'CONFIRMED';
  bool get hq => confirmed && (tier == 'HQ-A' || tier == 'HQ-B');
  bool get dv => tags.any((t) => RegExp(r'^(DV|DOVI|DOLBY[ ._-]*VISION)$', caseSensitive: false).hasMatch(t));
  /// Dolby Vision without a picture other devices can show. A disc copy always
  /// has one.
  bool get dvOnly => dv && !tags.any((t) => RegExp(r'HDR|HLG|blu[ ._-]?ray|remux', caseSensitive: false).hasMatch(t));
  int get preferenceFit => QualityPreference.fit(height: resolution ?? 0, mbps: bitrate ?? 0, dv: dv, dvOnly: dvOnly);
  // In a 1080p mode the search may stop at the best-fitting 1080p file.
  bool get goodEnough => QualityPreference.fhd
      ? confirmed && preferenceFit == 6
      : hq && resolution == 2160;
}

class ContextQualifier {
  static const confirmedIdentity = 90, probableIdentity = 70;
  static bool foreignTitleConflict(ContentItem target, ShareFile f) {
    // A different unrecognized English string is not a recognized different work.
    // Structured identity printed in a path can establish an explicit conflict.
    final imdb = target.providerIds['imdb'];
    final candidateIds = RegExp(r'(?<![a-z0-9])tt[0-9]{6,10}(?![0-9])', caseSensitive: false).allMatches(f.path).map((m) => m[0]!.toLowerCase()).toSet();
    return imdb != null && candidateIds.isNotEmpty && !candidateIds.contains(imdb.toLowerCase());
  }
  /// A scene-style file name ("Good.Partner.S02E01...") names its own work.
  /// When that English title is none of the target's known names, the file
  /// belongs to another show even if the share is labelled as this one.
  static bool foreignSceneTitle(ContentItem target, String fileName) {
    final m = RegExp(r"^([A-Za-z][A-Za-z0-9'&]*(?:[._ -]+[A-Za-z0-9'&]+)*?)[._ -]+S\d{1,2}[._ -]?E\d{1,3}",
        caseSensitive: false).firstMatch(fileName);
    if (m == null) return false;
    String latin(String v) => v.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    final words = m[1]!.split(RegExp(r'[._ -]+'))
        .where((w) => !RegExp(r'^(19|20)\d{2}$').hasMatch(w)).toList();
    final key = latin(words.join());
    if (key.length < 3 || !RegExp(r'[a-z]').hasMatch(key)) return false;
    for (final name in [target.title, target.originalTitle, ...target.trustedAliases]) {
      final n = latin(name);
      if (n.length >= 3 && (n.contains(key) || key.contains(n))) return false;
    }
    return true;
  }
  static List<String> _englishTerms(ShareFile f) {
    final stem = f.name
        .replaceFirst(RegExp(r"\.[^.]+$"), "")
        .replaceFirst(RegExp(r"-[A-Za-z0-9]+$"), "");
    final terms = RegExp(r"[a-z]{3,}", caseSensitive: false)
        .allMatches(stem)
        .map((m) => m[0]!.toLowerCase())
        .where((t) => ![
              "web",
              "remux",
              "bluray",
              "blu",
              "ray",
              "hdr",
              "uhd",
              "hevc",
              "atmos",
              "truehd",
              "dolby",
              "vision",
              "dovi",
              "audio",
              "imax",
              "extended",
              "proper",
              "repack",
              "internal",
              "hifi",
              "fps",
              "dts",
              "ddp",
              "sdr",
              "chs",
              "eng",
              "hdr",
              "hfr",
              "aac",
              "ma",
              "webdl",
              "avc",
              "itunes",
              "hkg",
              "audios",
              "vostfr",
              "hdtv",
              "aud",
              "bit",
              "hd",
              "dl"
            ].contains(t))
        .toList();
    return terms;
  }

  static String _foreignStem(ShareFile f) => _englishTerms(f).where((t) =>
      !['hq','edr','screener','leaked','clean','chinese','audios','hifi'].contains(t)).join(' ');
  static bool _titlePinyinPrefix(String title, String filename) {
    if (!RegExp(r'^[\u4e00-\u9fff]{4,}$').hasMatch(title)) return false;
    final stem=filename.replaceFirst(RegExp(r'\.[^.]+$'),'').toLowerCase();
    if (!RegExp(r'^[a-z]{6,16}$').hasMatch(stem)) return false;
    final syllables=_syllables(title);
    for(var n=3;n<=syllables.length;n++) {
      if(syllables.take(n).join()==stem) return true;
    }
    return false;
  }
  static Map<String, dynamic> _pinyin = {};
  static Map<String, dynamic> _phrases = {};
  static Future<void>? _loading;
  static bool _ready = false;
  static Future<void> load() => _ready
      ? Future<void>.value()
      : _loading ??= () async {
          _pinyin = jsonDecode(
              await rootBundle.loadString('assets/resolver_pinyin.json'));
          _phrases = jsonDecode(await rootBundle
              .loadString('assets/resolver_pinyin_phrases.json'));
          _ready = true;
        }();
  static String clean(String s) => s
          .replaceAll(RegExp('<[^>]*>'), '')
          .replaceAll('&amp;', '&')
          .replaceAll('&nbsp;', ' ')
          .replaceAll('&quot;', '"')
          .replaceAllMapped(
              RegExp(r'&#(x[0-9a-f]+|[0-9]+);', caseSensitive: false), (m) {
        final text = m[1]!;
        final value = int.tryParse(
            text.toLowerCase().startsWith('x') ? text.substring(1) : text,
            radix: text.toLowerCase().startsWith('x') ? 16 : 10);
        return value != null &&
                value > 0 &&
                value <= 0x10ffff &&
                !(value >= 0xd800 && value <= 0xdfff)
            ? String.fromCharCode(value)
            : m[0]!;
      });
  static String norm(String s) =>
      clean(s).toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fff]'), '');
  static bool titleMatch(String title, String text) {
    // Unsupported-language aliases must not collapse into incidental digits.
    if (!RegExp(r'[a-zA-Z\u4e00-\u9fff]').hasMatch(title) &&
        !RegExp(r'^[0-9\s\p{P}]+$', unicode: true).hasMatch(title))
      return false;
    final needle = norm(title), hay = norm(text);
    if (needle.isEmpty) return false;
    final shortCjk = needle.length <= 3 &&
        RegExp(r'^[\u4e00-\u9fff]+$').hasMatch(needle);
    List<RegExpMatch>? positions;
    String? raw;
    // norm() must not erase an explicit source punctuation boundary.
    bool bounded(int before, int after) {
      raw ??= clean(text).toLowerCase();
      positions ??= RegExp(r'[a-z0-9\u4e00-\u9fff]').allMatches(raw!).toList();
      final gap = raw!.substring(positions![before].end, positions![after].start);
      return RegExp(r'[!?！？.,，。:：;；、()（）\[\]【】《》「」『』]').hasMatch(gap);
    }
    for (final m in RegExp(RegExp.escape(needle)).allMatches(hay)) {
      if (shortCjk &&
          m.end < hay.length &&
          RegExp(r'[\u4e00-\u9fff]').hasMatch(hay[m.end]) &&
          !bounded(m.end - 1, m.end)) continue;
      // A short title glued after another character names a different work
      // (九重紫 is not 重紫); only category words such as 国剧 may lead it.
      if (shortCjk &&
          m.start > 0 &&
          RegExp(r'[\u4e00-\u9fff]').hasMatch(hay[m.start - 1]) &&
          !'剧片漫艺影版'.contains(hay[m.start - 1]) &&
          !bounded(m.start - 1, m.start)) continue;
      return true;
    }
    return false;
  }

  /// A name that only contains one of [titles] glued inside another word,
  /// e.g. 九重紫 for 重紫: a different work, even if an older matcher took it.
  static bool gluedTitle(List<String> titles, String text) {
    final hay = norm(text);
    var contains = false;
    for (final t in titles) {
      final needle = norm(t);
      if (needle.isEmpty || !hay.contains(needle)) continue;
      if (titleMatch(t, text)) return false;
      contains = true;
    }
    return contains;
  }

  static Set<int> years(String s) => RegExp(r'(?<!\d)(?:19|20)\d{2}(?!\d)')
      .allMatches(s)
      .map((m) => int.parse(m[0]!))
      .toSet();
  static List<String> titles(ContentItem m) {
    final base = m.title.split(RegExp('[:：]')).first;
    return [
      m.title,
      m.originalTitle,
      ...m.trustedAliases,
      if (base != m.title && base.length >= 2) base
    ].where((v) => v.isNotEmpty).toList();
  }

  static List<String> _syllables(String s) {
    final text = clean(s).toLowerCase(), result = <String>[];
    for (var i = 0; i < text.length;) {
      var matched = false;
      for (var length = min(16, text.length - i); length >= 2; length--) {
        final phrase = _phrases[text.substring(i, i + length)];
        if (phrase is List) {
          result.addAll(phrase.cast<String>());
          i += length;
          matched = true;
          break;
        }
      }
      if (!matched) {
        result.add((_pinyin[text[i]] ?? text[i]).toString());
        i++;
      }
    }
    return result;
  }

  static String? phonetic(String title, String text) {
    if (!RegExp(r'[\u4e00-\u9fff]').hasMatch(title)) return null;
    final syllables = _syllables(title);
    final pattern = syllables
        .map((s) => s.length > 1 && RegExp('[a-z]').hasMatch(s)
            ? '(?:${RegExp.escape(s)}|${RegExp.escape(s[0])})'
            : RegExp.escape(s))
        .join();
    final found =
        RegExp(pattern).allMatches(norm(_syllables(text).join())).toList();
    if (found.isEmpty) return null;
    if (found.any((m) => m[0] == norm(syllables.join()))) return 'FULL';
    return found.any((m) => m[0]!.length > syllables.length)
        ? 'MIXED'
        : 'INITIALS';
  }

  /// Archive provenance only: a long Chinese directory may contain one dirty
  /// character. Both endpoint syllables and all other syllables must agree.
  /// This is not used as standalone filename identity or a lowered threshold.
  static bool provenanceParentMatch(String title, String path) {
    if (titleMatch(title, path) || phonetic(title, path) != null) return true;
    if (!RegExp(r'^[\u4e00-\u9fff]{6,}$').hasMatch(title)) return false;
    final target = _syllables(title);
    for (final m in RegExp(r'[\u4e00-\u9fff]+').allMatches(path)) {
      final run = m[0]!;
      if (run.length != title.length) continue;
      final observed = _syllables(run);
      if (observed.length != target.length ||
          observed.first != target.first ||
          observed.last != target.last) continue;
      var differences = 0;
      for (var i = 0; i < target.length; i++)
        if (target[i] != observed[i]) differences++;
      if (differences <= 1) return true;
    }
    return false;
  }

  static Set<int> series(String s) {
    const map = {
      '一': 1,
      '二': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
      '十': 10,
      'i': 1,
      'ii': 2,
      'iii': 3,
      'iv': 4,
      'one': 1,
      'two': 2,
      'three': 3
    };
    final rx = RegExp(
        r'第\s*([一二三四五六七八九十123456789])\s*部|\bpart[ ._-]*(one|two|three|iv|iii|ii|i|[1-9])\b|\b[A-Za-z]+[ ._-]+(iii|ii|iv|i)(?=[ .:：_-]|$)',
        caseSensitive: false);
    return {
      for (final m in rx.allMatches(s))
        for (var i = 1; i <= 3; i++)
          if (m[i] != null) map[m[i]!.toLowerCase()] ?? int.tryParse(m[i]!) ?? 0
    };
  }

  static bool descriptive(String name) {
    var stem = name
        .replaceFirst(RegExp(r'\.[^.]+$'), '')
        .replaceFirst(RegExp(r'-[A-Za-z0-9]+$'), '');
    stem = stem.replaceAll(
        RegExp(r'公映|theatrical|\d+分钟', caseSensitive: false), '');
    stem = stem.replaceAll(
        RegExp(
            r'杜比视界|潮汕话|潮汕语|普通话|正式版|\d+帧|国粤英|国粤|中英字|官中|官方中字|简繁|原声|国语|日语|英语|粤语|国英|中英|中字|内嵌|内封|简中|繁中|字幕|双语|双字|硬字幕|高码率|原盘|蓝光'),
        '');
    stem = stem.replaceAll(
        RegExp(
            r'\b(?:\d+[a-z]*|4k|dv|amzn|nf|dsnp|hmax|hulu|atvp|netflix|amazon|ultra|web|dl|bluray|blu|ray|uhd|remux|hdr\d*|dv|dovi|dolby|vision|truehd|atmos|dts|hd|ma|avc|hevc|aac|ddp|dd|hkg|itunes|imax|hifi\d*|audio\w*|x\d+|h\d+|bit|sdr|fps|hq|chs|eng)\b',
            caseSensitive: false),
        ' ');
    return RegExp(r'[A-Za-z]{4,}|[\u4e00-\u9fff]{2,}').hasMatch(stem);
  }

  static final extras = RegExp(
      r'trailer|sample|interview|making[ ._-]*of|behind[ ._-]*the[ ._-]*scenes|featurette|deleted[ ._-]*scene|预告|花絮|幕后|采访|纪录片|解说|短剧|教程',
      caseSensitive: false);
  static final badSource = RegExp(r'短剧|有声|小说|漫画|壁纸|写真|教程|游戏|软件|赛车|音乐|FLAC|虚拟机',
      caseSensitive: false);
  static final badCapture = RegExp(
      r'枪版|抢先|\b(?:cam|hdcam|tc|telesync|telecine)\b|(?<![a-z])ts(?=[ ._-])',
      caseSensitive: false);
  static final version =
      RegExp(r'fan[ ._-]*edit|非官方|拼接|白星', caseSensitive: false);
  static Qualification qualify(
      ContentItem target, ShareFile f, List<ShareFile> siblings,
      {Iterable<double> corroboratingDurations = const []}) {
    final name = clean(f.name),
        path = clean(f.path),
        ancestors = path.split('/').where((p) => p.isNotEmpty).toList();
    if (ancestors.isNotEmpty) ancestors.removeLast();
    final local = [name, ...ancestors.reversed].join('\n'),
        variants = titles(target),
        source = clean(f.share.name);
    final year = int.tryParse(target.year) ?? 0, reasons = <String>[];
    Set<int> nearest(Set<int> Function(String) get) {
      final first = get(name);
      if (first.isNotEmpty) return first;
      for (final p in ancestors.reversed) {
        final v = get(p);
        if (v.isNotEmpty) return v;
      }
      return {};
    }

    final localYears = nearest(years),
        childSeries = nearest(series),
        targetSeries = series('${target.title} ${target.originalTitle}');
    final conflict = (localYears.isNotEmpty && !localYears.contains(year)) ||
        (targetSeries.isNotEmpty &&
            childSeries.isNotEmpty &&
            targetSeries.intersection(childSeries).isEmpty);
    final exact = variants.any((v) => titleMatch(v, name));
    final parentExact =
        ancestors.any((p) => variants.any((v) => titleMatch(v, p)));
    var identity = 0;
    if (exact) {
      identity = 85;
      reasons.add('FILE_EXACT_TITLE');
    } else if (parentExact) {
      identity = 70;
      reasons.add('ANCESTOR_EXACT_TITLE');
    } else {
      final matches = variants.map((v) => (v, phonetic(v, local))).toList();
      final full = matches.where((v) => v.$2 == 'FULL');
      if (full.isNotEmpty)
        identity = full.map((v) => v.$1.length).reduce(max) >= 4 ? 65 : 55;
      else if (matches.any((v) => v.$2 == 'MIXED'))
        identity = 55;
      else if (matches.any((v) => v.$2 == 'INITIALS')) identity = 40;
    }
    if (identity > 0 && variants.any((v) => titleMatch(v, source)))
      identity += 20;
    if (localYears.contains(year))
      identity += 15;
    else if (identity > 0 && years(source).contains(year)) identity += 5;
    identity = min(identity, 100);
    if (parentExact &&
        !exact &&
        phonetic(target.title, name) == null &&
        descriptive(name)) {
      identity = min(identity, 80);
      reasons.add('DESCRIPTIVE_CHILD_IDENTITY_UNRESOLVED');
    }
    if (conflict ||
        foreignTitleConflict(target, f) ||
        ReleaseSemantics.otherMedia(target, source)) {
      identity = 0;
      reasons.add(conflict ? 'CHILD_YEAR_OR_SEQUEL_CONFLICT' : foreignTitleConflict(target, f) ? 'EXPLICIT_FOREIGN_TITLE_CONFLICT' : 'OTHER_MEDIA_CONFLICT');
    }
    final near = path
        .split('/')
        .where((p) => p.isNotEmpty)
        .toList()
        .reversed
        .take(2)
        .join('/');
    final theatrical =
        RegExp(r'公映|\btheatrical\b', caseSensitive: false).hasMatch(near);
    final versionConflict = version.hasMatch('$source $path') &&
        !(theatrical && !version.hasMatch('$source $near'));
    final negative = extras.hasMatch(local) ||
        ReleaseSemantics.episode(local) ||
        ReleaseSemantics.capture(local) ||
        versionConflict;
    var main = 0;
    if (f.isVideo) {
      main = 20 +
          (f.duration >= 3600
              ? 50
              : f.duration >= 1800
                  ? 20
                  : 0) +
          (f.size >= 1000000000 ? 15 : 0);
      final sizes =
          siblings.where((v) => v.isVideo).map((v) => v.size).toList();
      if (sizes.isNotEmpty && f.size >= sizes.reduce(max) * .85) main += 15;
    }
    if (negative) {
      main = 0;
      reasons.add('EXTRA_EPISODE_OR_UNOFFICIAL');
    }
    final referenceDurations = [
      ...corroboratingDurations,
      if (target.runtimeMinutes != null) target.runtimeMinutes! * 60.0
    ];
    final runtimeConsistent = referenceDurations
        .any((d) => d >= 3600 && (f.duration - d).abs() <= min(90, d * .015));
    final mixedLocal = variants.any((v) => phonetic(v, local) == 'MIXED');
    if (!conflict &&
        !foreignTitleConflict(target, f) &&
        !negative &&
        main >= 85 &&
        identity >= probableIdentity &&
        mixedLocal &&
        !RegExp('合集|全集|三部曲').hasMatch(local) &&
        runtimeConsistent &&
        variants.any((v) => titleMatch(v, source))) {
      identity = max(identity, confirmedIdentity);
      reasons.add('MIXED_TITLE_SOURCE_RUNTIME_FUSION');
    }
    final runtimeConflict = target.runtimeMinutes != null &&
        target.runtimeMinutes! >= 60 &&
        f.duration > 0 &&
        (f.duration < target.runtimeMinutes! * 60 * .65 ||
            f.duration > target.runtimeMinutes! * 60 * 1.45);
    final sourceExact = variants.any((v) => titleMatch(v, source));
    final neutralFilename = !descriptive(name);
    final parentPhonetic =
        ancestors.any((p) => variants.any((v) => phonetic(v, p) != null));
    final contextConsistent = referenceDurations
        .any((d) => d >= 3600 && (f.duration - d).abs() <= max(120, d * .04));
    // Multiple encodes/languages of one runtime are not a multi-movie collection.
    final featureVideos = siblings.where((v) => v.isVideo && v.duration >= 3600 &&
        !extras.hasMatch(v.name)).toList();
    final coherentFeatureStructure = featureVideos.isNotEmpty &&
        featureVideos.every((v) => referenceDurations.any((d) => d >= 3600 &&
            (v.duration - d).abs() <= min(90, d * .015)) &&
            !ReleaseSemantics.episode(v.path) &&
            (!descriptive(v.name) || v.name == name ||
                variants.any((t)=>_titlePinyinPrefix(t,v.name)) ||
                _foreignStem(f).split(' ').length >= 2 && _foreignStem(v)==_foreignStem(f) ||
                variants.any((t) => titleMatch(t,v.name) || phonetic(t,v.name)!=null)));
    if (sourceExact && parentExact && runtimeConsistent &&
        coherentFeatureStructure && main >= 70 && !negative && !runtimeConflict &&
        !conflict && !foreignTitleConflict(target,f)) {
      // Measured complete runtime plus exact movie context proves main feature;
      // a small encode stays low quality rather than becoming an identity doubt.
      main = max(main,85);
      reasons.add('EXACT_CONTEXT_COMPLETE_RUNTIME_MAIN_FEATURE');
    }
    final contextIdentityFusion = sourceExact &&
        (years(source).contains(year) || localYears.contains(year) ||
            featureVideos.any((v)=>variants.any((t)=>_titlePinyinPrefix(t,v.name)))) &&
        runtimeConsistent && main >= 85 && !conflict && !negative &&
        !runtimeConflict && !foreignTitleConflict(target,f) &&
        !ReleaseSemantics.collection('$source $path') &&
        coherentFeatureStructure &&
        (neutralFilename || variants.any((t)=>_titlePinyinPrefix(t,name)) || parentPhonetic && RegExp(r'web[ ._-]*(?:dl|rip|screener)|bluray|remux|h[ ._-]?26[45]|x26[45]|hevc|avc', caseSensitive:false).hasMatch(name));
    if (contextIdentityFusion) {
      identity = max(identity, confirmedIdentity);
      reasons.add('SOURCE_YEAR_COHERENT_FEATURE_CONTEXT_FUSION');
    }
    // Independent positive context, not a lower global score threshold.
    // Source label alone / filesize alone never repairs identity.
    if (!conflict &&
        !foreignTitleConflict(target, f) &&
        !negative &&
        !runtimeConflict &&
        main >= 85 &&
        !RegExp('合集|全集|三部曲').hasMatch(near) &&
        (parentExact &&
                sourceExact &&
                (neutralFilename ||
                    variants.any((v) => phonetic(v, name) != null) ||
                    contextConsistent && localYears.contains(year) &&
                        !foreignTitleConflict(target, f)) &&
                (localYears.contains(year) || contextConsistent) ||
            sourceExact &&
                (neutralFilename || parentPhonetic) &&
                localYears.contains(year) &&
                contextConsistent)) {
      identity = max(identity, confirmedIdentity);
      reasons.add(parentExact
          ? 'EXACT_PARENT_SOURCE_FEATURE_FUSION'
          : 'SOURCE_YEAR_RUNTIME_NEUTRAL_FEATURE_FUSION');
    }
    if (runtimeConflict) {
      main = 0;
      reasons.add('INCOMPATIBLE_FEATURE_DURATION');
    }
    // Unknown foreign titles are neutral. Tight independently measured runtime,
    // exact source/year, a single feature and release/language evidence can fuse.
    final sourceFeatureFusion = sourceExact && years(source).contains(year) &&
        localYears.contains(year) && runtimeConsistent && main >= 85 &&
        coherentFeatureStructure &&
        !ReleaseSemantics.collection('$source $path') &&
        RegExp(r'web[ ._-]*(?:dl|rip|screener)|bluray|blu[ ._-]*ray|remux',
            caseSensitive: false).hasMatch(name) &&
        RegExp(r'(?<![a-z])(?:chs|chinese)(?![a-z])|国语|中字|中英|国粤|简中|普通话',
            caseSensitive: false).hasMatch('$name $source') &&
        !conflict && !foreignTitleConflict(target, f) && !negative &&
        !runtimeConflict;
    if (sourceFeatureFusion) {
      identity = max(identity, confirmedIdentity);
      reasons.add('EXACT_SOURCE_YEAR_SINGLE_FEATURE_RUNTIME_FUSION');
    }
    final unresolvedEnglish = _englishTerms(f).length >= 2 &&
        !exact && phonetic(target.title, name) == null && !foreignTitleConflict(target, f);
    if (f.isVideo && unresolvedEnglish && !sourceFeatureFusion && !contextIdentityFusion && !(parentExact && sourceExact && contextConsistent && localYears.contains(year) && !ReleaseSemantics.collection(path) && RegExp(r'web[ ._-]*(?:dl|rip|screener)|bluray|blu[ ._-]*ray|remux', caseSensitive: false).hasMatch(name))) {
      identity = min(identity, 80);
      reasons.add('UNKNOWN_ENGLISH_TITLE_REQUIRES_CONTEXT');
    }
    final confidence = conflict ||
            foreignTitleConflict(target, f) ||
            negative ||
            runtimeConflict ||
            !f.isVideo
        ? 'REJECT'
        : identity >= confirmedIdentity && main >= 85
            ? 'CONFIRMED'
            : identity >= probableIdentity && main >= 70
                ? 'PROBABLE'
                : 'AMBIGUOUS';
    bool has(String pattern, String text) =>
        RegExp(pattern, caseSensitive: false).hasMatch(text);
    int? res = has('2160p|4k', name)
        ? 2160
        : has('1080[pi]', name)
            ? 1080
            : has('2160p|4k', path)
                ? 2160
                : has('1080[pi]', path)
                    ? 1080
                    : null;
    final low = RegExp(r'(720|480)[pi]', caseSensitive: false).firstMatch(name);
    if (low != null) res = int.parse(low[1]!);
    final bitrate = f.duration > 0 ? f.size * 8 / f.duration / 1e6 : null;
    // Product integration policy: actual bitrate corroborates quality; no
    // absolute 20/40/60GB gate. Frozen identity/main thresholds are unchanged.
    final tier = res == 2160 && bitrate != null && bitrate >= 12
        ? (has(r'hdr|\bdv\b|dovi|dolby[ ._-]*vision|blu[ ._-]?ray|remux|web[ ._-]*dl',
                path)
            ? 'HQ-A'
            : 'HQ-B')
        : res == 1080 && bitrate != null && bitrate >= 8
            ? 'HQ-B'
            : res == null || bitrate == null
                ? 'UNKNOWN'
                : res < 1080
                    ? 'LOW'
                    : 'HQ-C';
    final tags = RegExp(
            r'hdr10\+?|hdr|dovi|dolby[ ._-]*vision|\bdv\b|atmos|truehd|dts[ ._-]*hd|dts[ .:_-]*x|bluray|blu[ ._-]*ray|remux|web[ ._-]*dl|hevc|h[ ._-]?265|av1',
            caseSensitive: false)
        .allMatches(name)
        .map((m) => m[0]!.toUpperCase())
        .toSet()
        .toList();
    return Qualification(
        identity,
        main,
        confidence,
        tier,
        {'HQ-A': 100, 'HQ-B': 80, 'HQ-C': 30, 'LOW': 10, 'UNKNOWN': 0}[tier]!,
        res,
        bitrate,
        tags,
        reasons);
  }
}
