import 'serial_mp3_eligibility.dart';
import 'resource.dart';

enum EpisodeConfidence { high, medium, low, unknown }

class EpisodeLocator {
  final EpisodeConfidence confidence;
  final String scheme, reason;
  final int? season;
  final List<int> episodes;
  final String? date, issue, part, variant;
  const EpisodeLocator(
      {this.confidence = EpisodeConfidence.unknown,
      this.scheme = 'unknown',
      this.reason = 'NO_RELIABLE_LOCATOR',
      this.season,
      this.episodes = const [],
      this.date,
      this.issue,
      this.part,
      this.variant});
  bool get structured =>
      confidence == EpisodeConfidence.high ||
      confidence == EpisodeConfidence.medium;
  String get key => [
        scheme,
        season,
        episodes.join(','),
        date,
        issue,
        part,
        variant
      ].join(':');
  String get label => scheme == 'date'
      ? '${date!.substring(5)}${part == null ? '' : ' $part'}${variant == null ? '' : ' · $variant'}'
      : scheme == 'issue'
          ? '第$issue期${part == null ? '' : ' $part'}${variant == null ? '' : ' · $variant'}'
          : scheme == 'special'
              ? '${variant ?? '特别篇'}${issue ?? ''}'
              : episodes.isNotEmpty
                  ? '${episodes.length > 1 ? '${episodes.join('、')}集（合并文件）' : '第${episodes.single}集'}${part == null ? '' : ' $part'}'
                  : '原始文件';
}

class EpisodicParser {
  static int? number(String s) {
    final n = int.tryParse(s);
    if (n != null) return n;
    const digits = {
      '零': 0,
      '〇': 0,
      '一': 1,
      '二': 2,
      '两': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9
    };
    var total = 0, current = 0;
    for (final c in s.split('')) {
      if (digits.containsKey(c)) {
        current = digits[c]!;
      } else if (c == '十' || c == '百') {
        total += (current == 0 ? 1 : current) * (c == '十' ? 10 : 100);
        current = 0;
      } else {
        return null;
      }
    }
    return total + current;
  }

  static int? parentSeason(String path) {
    final values = <int>{};
    for (final m in RegExp(
            r'(?:^|/)(?:Season[ ._-]*|S)(\d{1,2})(?=/|$)|第([0-9零〇一二两三四五六七八九十百]+)季',
            caseSensitive: false)
        .allMatches(path)) {
      final v = number(m[1] ?? m[2]!);
      if (v != null) values.add(v);
    }
    return values.length == 1 ? values.single : null;
  }

  static EpisodeLocator parse(ShareFile f,
      {String kind = 'tv',
      bool verifiedVideo = false,
      bool directoryMp3Eligible = false,
      bool showConfirmed = false,
      int? confirmedSeason,
      List<ShareFile> siblings = const []}) {
    if (!f.isVideo && !verifiedVideo && !(directoryMp3Eligible && directoryMp3Shape(f))) return const EpisodeLocator(reason: 'NON_VIDEO');
    final name = f.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
    final parent = f.path.contains('/')
        ? f.path.substring(0, f.path.lastIndexOf('/'))
        : '';
    final season = parentSeason(parent) ?? (showConfirmed ? confirmedSeason : null);
    String? variant;
    for (final v in [
      '加更',
      '纯享',
      '会员版',
      'Plus版',
      '精编版',
      '完整版',
      '先导',
      '花絮',
      '特别篇'
    ]) {
      if (name.toLowerCase().contains(v.toLowerCase())) {
        variant = v;
        break;
      }
    }
    final pm = RegExp(r'(?:^|[（(\s._-])([上中下])(?=$|[）)\s._-])|([上中下])(?:集|期|篇)')
        .firstMatch(name);
    final part = pm?[1] ?? pm?[2];
    if (RegExp(r'(?<![a-z])(?:sample|trailer|interview|making[ ._-]*of)(?![a-z])|预告|幕后|采访',
                caseSensitive: false)
            .hasMatch(name) ||
        kind != 'variety' && RegExp(r'先导|花絮').hasMatch(name))
      return const EpisodeLocator(scheme: 'extra', reason: 'EXTRA_OR_PREVIEW');
    final markers = RegExp(r'(?<![a-z0-9])S(\d{1,2})[ ._-]*E(\d{1,3})(?!\d)',
            caseSensitive: false)
        .allMatches(name)
        .toList();
    if (markers.isNotEmpty) {
      final seasons = markers.map((m) => int.parse(m[1]!)).toSet();
      if (seasons.length != 1 || season != null && season != seasons.single)
        return const EpisodeLocator(
            confidence: EpisodeConfidence.low, reason: 'SEASON_CONFLICT');
      var eps = markers.map((m) => int.parse(m[2]!)).toSet();
      final tail = name.substring(markers.first.end);
      final range = RegExp(r'^-[ ._-]*E(\d{1,3})(?!\d)', caseSensitive: false)
          .firstMatch(tail);
      if (range != null) {
        final end = int.parse(range[1]!);
        final start = eps.first;
        if (end < start || end - start > 20)
          return const EpisodeLocator(
              confidence: EpisodeConfidence.low, reason: 'INVALID_RANGE');
        eps = List.generate(end - start + 1, (i) => start + i).toSet();
      } else if (RegExp(r'^-\d').hasMatch(tail))
        return const EpisodeLocator(
            confidence: EpisodeConfidence.low, reason: 'UNLABELLED_RANGE');
      else
        eps.addAll(RegExp(r'E(\d{1,3})(?!\d)', caseSensitive: false)
            .allMatches(tail)
            .map((m) => int.parse(m[1]!)));
      final ordered = eps.toList()..sort();
      return EpisodeLocator(
          confidence: EpisodeConfidence.high,
          scheme: 'season_episode',
          season: seasons.single,
          episodes: ordered,
          part: part,
          variant: variant,
          reason: 'EXPLICIT_S_E');
    }
    final cross = RegExp(r'(?<![a-z0-9])(\d{1,2})x(\d{2})(?![a-z0-9])',
            caseSensitive: false)
        .firstMatch(name);
    if (cross != null) {
      final s = int.parse(cross[1]!);
      if (season != null && season != s)
        return const EpisodeLocator(
            confidence: EpisodeConfidence.low, reason: 'SEASON_CONFLICT');
      return EpisodeLocator(
          confidence: EpisodeConfidence.high,
          scheme: 'season_episode',
          season: s,
          episodes: [int.parse(cross[2]!)],
          reason: 'EXPLICIT_CROSS');
    }
    final dm = RegExp(r'(?<!\d)(20\d{2})[-._]?([01]\d)[-._]?([0-3]\d)(?!\d)')
        .firstMatch(name);
    if (dm != null) {
      final y = int.parse(dm[1]!), m = int.parse(dm[2]!), d = int.parse(dm[3]!);
      final dt = DateTime(y, m, d);
      if (dt.year != y || dt.month != m || dt.day != d)
        return const EpisodeLocator(
            confidence: EpisodeConfidence.low, reason: 'INVALID_DATE');
      if (kind != 'variety')
        return const EpisodeLocator(
            confidence: EpisodeConfidence.low, reason: 'DATE_NOT_EPISODE');
      return EpisodeLocator(
          confidence: EpisodeConfidence.high,
          scheme: 'date',
          date: '${dm[1]}-${dm[2]}-${dm[3]}',
          part: part,
          variant: variant,
          reason: 'VARIETY_DATE');
    }
    if (RegExp(
            r'(?:EP|Episode)[ ._-]*\d+[ ._-]*-[ ._-]*(?:EP)?\d+|第\d+[-~]\d+集',
            caseSensitive: false)
        .hasMatch(name))
      return const EpisodeLocator(
          confidence: EpisodeConfidence.low, reason: 'AMBIGUOUS_MULTI_EPISODE');
    final cn = RegExp(r'第\s*([0-9零〇一二两三四五六七八九十百]+)\s*(集|话|期)').firstMatch(name);
    final ep = RegExp(
            r'(?<![a-z0-9])(?:Episode[ ._-]*|EP[ ._-]*|E[ ._-]*)(\d{1,3})(?![a-z0-9])',
            caseSensitive: false)
        .firstMatch(name);
    if (cn != null || ep != null) {
      final n = number(cn?[1] ?? ep![1]!);
      if (n != null) {
        if (cn?[2] == '期')
          return EpisodeLocator(
              confidence: kind == 'variety'
                  ? EpisodeConfidence.high
                  : EpisodeConfidence.medium,
              scheme: 'issue',
              issue: '$n',
              part: part,
              variant: variant,
              reason: 'EXPLICIT_ISSUE');
        return EpisodeLocator(
            confidence: season != null && showConfirmed
                ? EpisodeConfidence.high
                : EpisodeConfidence.medium,
            scheme: 'episode',
            season: season,
            episodes: [n],
            part: part,
            variant: variant,
            reason: 'EXPLICIT_EP');
      }
    }
    final sp = RegExp(
            r'(?<![a-z])(?:SP|OVA|Special)(?:[ ._-]*(\d{1,3}))?(?![a-z])|特别篇|特別篇',
            caseSensitive: false)
        .firstMatch(name);
    if (sp != null || kind == 'variety' && variant != null)
      return EpisodeLocator(
          confidence: EpisodeConfidence.medium,
          scheme: 'special',
          issue: sp?[1],
          variant: variant,
          reason: 'LOCAL_SPECIAL');
    final bare = RegExp(
            r'^(\d{1,3})(?:v[2-9]\d*)?(?:[ ._-]+(?:1080p|2160p|720p|WEB-DL|HDR|DV))*$',
            caseSensitive: false)
        .firstMatch(name);
    if (bare != null) {
      final nums = siblings
          .map((v) =>
              RegExp(r'^(\d{1,3})\.(?:mp4|mkv|ts|avi|zip)$', caseSensitive: false)
                  .firstMatch(v.name)?[1])
          .whereType<String>()
          .map(int.parse)
          .toSet()
          .toList()
        ..sort();
      var sequence = false;
      for (var i = 0; i + 2 < nums.length; i++) {
        if (nums[i + 1] == nums[i] + 1 && nums[i + 2] == nums[i] + 2)
          sequence = true;
      }
      if (showConfirmed && season != null && sequence)
        return EpisodeLocator(
            confidence: EpisodeConfidence.medium,
            scheme: 'episode',
            season: season,
            episodes: [int.parse(bare[1]!)],
            reason: 'BARE_WITH_CONTEXT');
      return const EpisodeLocator(
          confidence: EpisodeConfidence.low, reason: 'AMBIGUOUS_BARE_NUMBER');
    }
    return const EpisodeLocator();
  }
}
