import 'dart:convert';
import 'episodic_parser.dart';

/// Programme identity is retained separately from the short presentation label.
class VarietyEpisode {
  final String original, key, base, label, category;
  final int order, partOrder;
  final bool known, whole;
  const VarietyEpisode(this.original, this.key, this.base, this.label,
      this.category, this.order, this.partOrder, this.known, this.whole);
  /// [title] is the programme's own name: a segment carrying it (星光大赏（上）
  /// of 腾讯视频星光大赏) is the main programme, other named segments of the
  /// same day (红毯, 嘉宾直拍A) are listed apart from it.
  static VarietyEpisode parse(String original, {String title = ''}) {
    final name = original.replaceAll(
        RegExp(r'\.(zip|mkv|mp4|ts|avi)$', caseSensitive: false), '');
    var variant =
        RegExp(r'陪看|陪你看|加更|纯享|花絮|先导|预告|彩蛋|未播|幕后|抢先|抢鲜|沉浸版|真心话|会员版|精编|特别篇|旅行|周末|精选|精华|看点|片段|速看|reaction|clip|cut',
                    caseSensitive: false)
                .firstMatch(name)
                ?.group(0) ??
            '正片';
    // 第N期 / 第N集 / S01E03 / EP03 / E03 (overseas shows use episode naming).
    final issueMatch = RegExp(
            r'第\s*([0-9一二三四五六七八九十百]+)\s*[期集]|(?<![a-z0-9])S\d{1,2}[ ._-]*E(\d{1,3})(?!\d)|(?:\bEP|\bE)(\d{1,3})(?!\d)|^\s*(\d{1,3})\s*$',
            caseSensitive: false)
        .firstMatch(name);
    final issue = issueMatch == null
        ? null
        : EpisodicParser.number(issueMatch[1] ?? issueMatch[2] ?? issueMatch[3] ?? issueMatch[4]!);
    if (issueMatch != null && variant == '正片') {
      // 回顾特辑第1期, 福利篇第1期 and 限定企划第1期 count their own issues. Only the
      // words right before the number tell: a subtitle after it may say 回顾 too.
      // 全景声 is mostly a sound format, so it names a programme (2026.12.08_
      // 无损全景声第1期, a concert recording) only between the date and the number.
      final sideMatch = RegExp(r'((?:回顾|福利|特辑|番外|衍生|(?:限定|特别)?企划)[特辑篇版]{0,3})[\s._·:：\-–—]*$'
              r'|20\d{2}[-._]?[01]\d[-._]?[0-3]\d[\s._\-–—]*((?:无损)?全景声)$')
          .firstMatch(name.substring(0, issueMatch.start));
      final side = sideMatch?[1] ?? sideMatch?[2];
      if (side != null && !_plain(title).contains(side)) variant = side;
    }
    final dm = RegExp(r'(?<!\d)(20\d{2})[-._]?([01]\d)[-._]?([0-3]\d)(?!\d)')
        .firstMatch(name);
    String? date;
    if (dm != null) {
      final d =
          DateTime(int.parse(dm[1]!), int.parse(dm[2]!), int.parse(dm[3]!));
      if (d.year == int.parse(dm[1]!) &&
          d.month == int.parse(dm[2]!) &&
          d.day == int.parse(dm[3]!)) date = '${dm[1]}-${dm[2]}-${dm[3]}';
    }
    final tail = issueMatch != null
        ? name.substring(issueMatch.end)
        : dm != null
            ? name.substring(dm.end)
            : name;
    final pm = RegExp(
            r'^(?:\s*期)?(?:陪看|加更|纯享|完整版|正片)?\s*[（(【\[]?([上中下])(?:[（(]([上下])[）)])?|[（(]([上中下])[）)]')
        .firstMatch(tail);
    final part = pm == null ? null : '${pm[1] ?? pm[3]}${pm[2] ?? ''}';
    if (pm != null && pm[3] != null && variant == '正片') {
      final segment = _segment(tail.substring(0, pm.start));
      if (segment != null && !_withinTitle(segment, title)) variant = segment;
    }
    if (variant == '正片') {
      final after = pm != null && pm[1] != null ? tail.substring(pm.end) : tail;
      variant = _sideSegment(after, issue: issue != null, part: part != null, title: title) ?? variant;
    }
    final known =
        (issue != null || date != null) && !RegExp(r'^(?:-\d|\.\d{1,2}(?![\dpPkK]))').hasMatch(tail);
    final base = issue != null
        ? 'issue:$issue'
        : date != null
            ? 'date:$date'
            : 'raw:$original';
    final key = jsonEncode([
      'variety',
      issue == null ? date : null,
      issue?.toString(),
      part,
      variant == '正片' ? null : variant
    ]);
    final label = known
        ? '${issue != null ? '第$issue期' : date}${part ?? ''}${variant == '正片' ? '' : ' · $variant'}'
        : original;
    final safeKey = known
        ? key
        : jsonEncode(['variety', null, null, null, 'raw:$original']);
    final partOrder = part == null
        ? 0
        : part.startsWith('上')
            ? 1
            : part.startsWith('中')
                ? 2
                : 3;
    return VarietyEpisode(
        original,
        safeKey,
        base,
        label,
        variant,
        issue ??
            (date == null ? 99999999 : int.parse(date.replaceAll('-', ''))),
        partOrder,
        known,
        known && variant == '正片' && part == null);
  }

  /// The broadcast date written in a file name.
  static DateTime? dateOf(String name) {
    final m = RegExp(r'(?<!\d)(20\d{2})[-._]?([01]\d)[-._]?([0-3]\d)(?!\d)').firstMatch(name);
    if (m == null) return null;
    final d = DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
    return d.month == int.parse(m[2]!) && d.day == int.parse(m[3]!) ? d : null;
  }

  static String _plain(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fff]'), '');

  /// The named segment written right before a （上）/（中）/（下） marker.
  static String? _segment(String prefix) {
    final s = prefix
        .replaceAll(RegExp(r'^[\s._\-–—:：|·,，、]+|[\s._\-–—:：|·,，、]+$'), '')
        .replaceAll(RegExp(r'^期'), '');
    if (s.isEmpty || s.length > 12 || !RegExp(r'[\u4e00-\u9fff]').hasMatch(s) ||
        RegExp(r'^(?:正片|完整版|版|期)$').hasMatch(s)) return null;
    return s;
  }

  /// Words that say how a copy is made, or where in the season it stands.
  static final _neutral = RegExp(r'完整|正片|正式|高清|超清|蓝光|删减|原画|原版|国语|粤语|杜比|臻彩|全景声|码率|高码|内嵌|'
      r'中字|双语|字幕|水印|卫视|网络|电视|导演|剧场|版本|结局|收官|决赛|首播|开播|首期|更新|大结局');
  static final _sideEnding = RegExp(r'(?:版|室|聚会|时间|特辑|合集|日记|直拍|专访|采访|游戏)$');

  /// 第1期喜人聚会：… is a side programme of issue 1, not issue 1: a name written
  /// right against the number. 第1期：… and 第1期 … go on with the issue's own title.
  static String? _sideSegment(String tail, {required bool issue, required bool part, required String title}) {
    final m = RegExp(issue ? r'^([\u4e00-\u9fff]{2,12})(\s*[：:]|\s*$)' : r'^[\s._\-–—]*([\u4e00-\u9fff]{2,12})(\s*[：:])').firstMatch(tail);
    final s = m?[1];
    if (s == null || _neutral.hasMatch(s) || _withinTitle(s, title)) return null;
    // A colon after such a name closes it; otherwise only the words themselves tell.
    final named = issue && !part && m![2]!.isNotEmpty && m[2]!.trim().isNotEmpty;
    return named || (issue ? _sideEnding : RegExp(r'(?:特辑|合集)$')).hasMatch(s) ? s : null;
  }

  /// Categories [parse] knows by a word; others were read from the name's shape.
  static final _listed = RegExp(r'^(?:陪看|陪你看|加更|纯享|花絮|先导|预告|彩蛋|未播|幕后|抢先|抢鲜|沉浸版|真心话|会员版|精编|特别篇|旅行|周末|精选|精华|看点|片段|速看|reaction|clip|cut|未核实日期)$', caseSensitive: false);

  static bool _withinTitle(String segment, String title) {
    final t = _plain(title), s = _plain(segment);
    return s.isNotEmpty && t.isNotEmpty && (t.contains(s) || s.contains(t));
  }

  /// A date-only programme takes the TMDB programme aired that exact day
  /// ([airLabels]: yyyy-MM-dd -> 第N期上). With TMDB dates available, a date
  /// matching no programme is moved out of the main list (category 未核实日期).
  /// Without TMDB dates the episode is unchanged.
  static VarietyEpisode dated(VarietyEpisode e, Map<String, String> airLabels) {
    if (airLabels.isEmpty || !e.known) return e;
    final k = jsonDecode(e.key) as List;
    final date = k[1] as String?;
    if (date == null || k[2] != null) return e;
    final label = airLabels[date];
    if (label == null) {
      return VarietyEpisode(e.original, e.key, e.base, e.label, e.category == '正片' ? '未核实日期' : e.category,
          e.order, e.partOrder, e.known, false);
    }
    var m = parse('$label${e.category == '正片' ? '' : ' ${e.category}'}');
    if (e.category != '正片' && m.category == '正片') {
      // A named segment (红毯) is not a listed variant word; keep it apart.
      final k = jsonDecode(m.key) as List..[4] = e.category;
      m = VarietyEpisode(m.original, jsonEncode(k), m.base, '${m.label} · ${e.category}',
          e.category, m.order, m.partOrder, m.known, false);
    }
    return VarietyEpisode(e.original, m.key, m.base, m.label, m.category, m.order, m.partOrder, m.known, m.whole);
  }

  /// An explicit title containing BOTH date and issue is the only date-to-issue bridge.
  /// Ambiguous dates and different variants/parts remain separate. Original keys stay intact.
  static Map<String,List<T>> groups<T>(Iterable<T> rows,VarietyEpisode Function(T) parse) {
    final all=rows.toList(), anchors=<String,Set<String>>{};
    String? signature(VarietyEpisode e) {
      final m=RegExp(r'(?<!\d)(20\d{2})[-._]?([01]\d)[-._]?([0-3]\d)(?!\d)').firstMatch(e.original);
      if(m==null)return null;
      final date=DateTime(int.parse(m[1]!),int.parse(m[2]!),int.parse(m[3]!));
      if(date.year!=int.parse(m[1]!)||date.month!=int.parse(m[2]!)||date.day!=int.parse(m[3]!))return null;
      final k=jsonDecode(e.key) as List;
      return jsonEncode(['${m[1]}-${m[2]}-${m[3]}',k[3],k[4]]);
    }
    for(final row in all){final e=parse(row),k=jsonDecode(parse(row).key) as List;
      final sig=signature(e);
      if(e.known&&k[2]!=null&&sig!=null)anchors.putIfAbsent(sig,()=>{}).add(e.key);
    }
    final out=<String,List<T>>{};
    for(final row in all){final e=parse(row),k=jsonDecode(e.key) as List;
      final mapped=anchors[signature(e)];
      final key=!e.known?'${e.key}#unresolved:${out.length}':k[1]!=null&&k[2]==null&&mapped?.length==1?mapped!.single:e.key;
      out.putIfAbsent(key,()=>[]).add(row);
    }
    return out;
  }

  static List<T> visible<T>(Iterable<T> rows, VarietyEpisode Function(T) parse,
      {required bool more, Set<String> failedWhole = const {}}) {
    final all = rows.toList();
    // A whole programme whose only copies failed no longer hides its parts.
    final parsed = all.map(parse).toList();
    // A programme split into 上 and 下 (as broadcast and as TMDB lists it) shows
    // its parts; a whole copy of it moves to 更多内容. A single part alone does
    // not cover the programme, so the whole copy stays in front then.
    final halves = <String, Set<String>>{};
    for (final r in parsed) {
      if (!r.known || r.whole || r.category != '正片') continue;
      final half = RegExp(r'[上下]$').firstMatch(r.label)?[0];
      if (half != null) halves.putIfAbsent(r.base, () => {}).add(half);
    }
    final split = {for (final e in halves.entries) if (e.value.length == 2) e.key};
    final whole = parsed.where((r) => r.whole).map((r) => r.base).toSet()
      ..removeAll(failedWhole)
      ..removeAll(split);
    // An issue known only by a named segment still shows, under that name: the
    // name may be its title after all.
    final main = parsed.where((r) => r.known && r.category == '正片').map((r) => r.base).toSet();
    final shown = all.where((v) {
      final e = parse(v);
      return more ||
          e.known && e.base.startsWith('issue:') && !main.contains(e.base) &&
              !_listed.hasMatch(e.category) && RegExp(r'第\s*[0-9一二三四五六七八九十百]+\s*[期集](?:' + RegExp.escape(e.category) + r')').hasMatch(e.original) ||
          e.known && e.category == '正片' &&
              (e.whole ? !split.contains(e.base) : !whole.contains(e.base));
    }).toList();
    shown.sort((a, b) {
      final x = parse(a), y = parse(b);
      var c = x.order.compareTo(y.order);
      // The main programme of a day comes before its named segments.
      if (c == 0) c = (x.category == '正片' ? 0 : 1).compareTo(y.category == '正片' ? 0 : 1);
      if (c == 0) c = x.category.compareTo(y.category);
      if (c == 0) c = x.partOrder.compareTo(y.partOrder);
      if (c == 0) c = x.label.compareTo(y.label);
      return c;
    });
    return shown;
  }
}
