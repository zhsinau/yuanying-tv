// Deterministic preparation planning. Network/cloud effects stay in existing services.
import 'dart:convert';
import 'quality_preference.dart';

// Compiled once. These getters run inside candidate sort comparators, so a
// per-call RegExp was recompiled thousands of times per discovery merge.
final _qualityToken = RegExp(r'4k|2160|1080|720|hdr|sdr|\bdv\b|dovi|杜比|高码|低码', caseSensitive: false);
final _rangeToken = RegExp(r'hdr|sdr|\bdv\b|dovi|杜比', caseSensitive: false);
final _dvToken = RegExp(r'\bdv\b|dovi|杜比',caseSensitive:false);
final _hdrToken = RegExp(r'hdr',caseSensitive:false);
final _sdrToken = RegExp(r'sdr',caseSensitive:false);
// Word-bounded: 'Yellowstone' must not read as low, nor 'Highlander' as high.
final _highToken = RegExp(r'高码|\bhigh\b|\bhq\b|remux',caseSensitive:false);
final _lowToken = RegExp(r'低码|\blow\b',caseSensitive:false);

/// 4K SDR counts as high bitrate by measurement, not only by a label.
const smartHighMbps = 20.0;
/// Without a duration only the file size can speak: about 20 Mbps over 45 minutes.
const smartHighBytesWithoutDuration = 6 * 1024 * 1024 * 1024;
// maxp / maxplus: Tencent's 4K HDR tier in release names.
final _uhdToken = RegExp(r'4k|2160|(?<![a-z])maxp(?:lus)?(?![a-z])', caseSensitive: false);
final _fhdToken = RegExp(r'1080', caseSensitive: false);

/// What a label says about quality. Sorting asks for this many times per
/// candidate and a label never changes, so it is worked out once.
final _labelFacts = Expando<_LabelFacts>();
class _LabelFacts {
  final String label;
  _LabelFacts(this.label);

  /// A mixed share title is not evidence that every child directory is Dolby Vision.
  late final String declaration = _declaration();
  String _declaration() {
    final segments = label.split('/');
    final quality = _qualityToken;
    final file = segments.last;
    // Explicit file specifications override a broad/mixed share title. A
    // dedicated immediate quality directory can supplement a generic file.
    if (quality.hasMatch(file)) {
      final parent = segments.length > 2 ? segments[segments.length - 2] : '';
      final range = _rangeToken;
      return !range.hasMatch(file) && range.hasMatch(parent)
          ? '$parent $file' : file;
    }
    return segments.reversed.skip(1).where(quality.hasMatch).firstOrNull ?? file;
  }

  late final Set<String> ranges = Set.unmodifiable({
    if (_dvToken.hasMatch(declaration)) 'dv',
    if (_hdrToken.hasMatch(declaration)) 'hdr',
    if (_sdrToken.hasMatch(declaration)) 'sdr',
  });
  late final bool hdr = ranges.length == 1 && !ranges.contains('sdr');
  late final bool dv = ranges.length == 1 && ranges.contains('dv');
  late final bool high = _highToken.hasMatch(declaration);
  late final bool low = _lowToken.hasMatch(declaration);
  late final int resolution = _uhdToken.hasMatch(declaration)
      ? 3840
      : _fhdToken.hasMatch(declaration)
          ? 1920
          : 0;
}

enum EvidenceState { verified, unverified, temporary, invalid }

/// Canonical identities come from the parser; labels are presentation only.
class SmartSlots {
  static List<String> ordered(Iterable<String> slots) =>
      slots.toList()..sort(compare);
  static int compare(String a, String b) {
    List<String> parts(String s) => s.startsWith('[')
        ? (jsonDecode(s) as List)
            .skip(1)
            .map((v) => v?.toString() ?? '')
            .toList()
        : s.split(':');
    final x = parts(a), y = parts(b);
    for (var i = 0; i < x.length && i < y.length; i++) {
      final xn = int.tryParse(x[i]), yn = int.tryParse(y[i]);
      final order = xn != null && yn != null
          ? xn.compareTo(yn)
          : const {'上': 0, '中': 1, '下': 2}.containsKey(x[i]) &&
                  const {'上': 0, '中': 1, '下': 2}.containsKey(y[i])
              ? const {'上': 0, '中': 1, '下': 2}[x[i]]!
                  .compareTo(const {'上': 0, '中': 1, '下': 2}[y[i]]!)
              : x[i].compareTo(y[i]);
      if (order != 0) return order;
    }
    return x.length.compareTo(y.length);
  }

  static String label(String slot) {
    if (slot == 'movie') return '电影';
    if (slot.startsWith('[')) {
      final v = jsonDecode(slot) as List;
      return [
        if (v[1] != null) v[1] else if (v[2] != null) '第${v[2]}期',
        if (v[1] != null && v[2] != null) '第${v[2]}期',
        v[3],
        v[4]
      ].where((x) => x != null && x.toString().isNotEmpty).join(' · ');
    }
    final v = slot.split(':');
    return '第${v.first}季 第${v.last}集';
  }

  // A missing resume target stays visible; it must never silently become episode 1.
  static String? initial(Iterable<String> slots,
          {String? resume, String? saved}) =>
      resume ?? saved ?? ordered(slots).firstOrNull;
}

class SmartCandidate {
  final String source, file, slot, label, codec;
  final int bytes, width, seconds;
  final bool zip, complete, identityValid;
  final EvidenceState state;
  const SmartCandidate(
      {required this.source,
      required this.file,
      required this.slot,
      required this.label,
      required this.bytes,
      this.width = 0,
      this.seconds = 0,
      this.codec = '',
      this.zip = false,
      this.complete = true,
      this.identityValid = true,
      this.state = EvidenceState.unverified});
  bool get usable =>
      identityValid && bytes > 0 && state == EvidenceState.verified;
  SmartCandidate withWidth(int value) => SmartCandidate(source: source, file: file,
      slot: slot, label: label, bytes: bytes, width: value, seconds: seconds,
      codec: codec, zip: zip, complete: complete, identityValid: identityValid,
      state: state);
  _LabelFacts get _facts => _labelFacts[this] ??= _LabelFacts(label);
  String get qualityDeclaration => _facts.declaration;
  Set<String> get dynamicRangeDeclarations => _facts.ranges;
  bool get hdr => _facts.hdr;
  bool get dv => _facts.dv;
  /// Dolby Vision alone, on a device that cannot decode it.
  bool get unplayable => dv && !QualityPreference.dolbyVision;
  bool get high => _facts.high;
  bool get low => _facts.low;
  /// Measured average bitrate; 0 when the duration or size is unknown.
  double get mbps => seconds > 0 && bytes > 0 ? bytes * 8 / seconds / 1e6 : 0;
  bool get measuredHigh => seconds > 0
      ? mbps >= smartHighMbps
      : bytes >= smartHighBytesWithoutDuration;
  // Acceptable: 4K DV/HDR, or 4K SDR that is high bitrate by label or by size/bitrate.
  bool get satisfactory => unplayable ? false : QualityPreference.fhd
      ? !low && preferenceFit == 6
      : !low && resolution >= 3840 && (high || hdr || measuredHigh);
  int get preferenceFit => QualityPreference.fit(
      height: resolution >= 3840 ? 2160 : resolution >= 1920 ? 1080 : resolution > 0 ? 720
          // Unlabelled: a file this large or this dense is 4K-sized, not a
          // 1080p fit (a 9 GB programme must not win a data-saving pick).
          : (mbps <= 0 && bytes >= smartHighBytesWithoutDuration) || mbps >= 10 ? 2160 : 0,
      mbps: mbps, dv: dv, dvOnly: dv);
  int get resolution => width > 0
      ? width
      : _facts.resolution;
  Map<String, dynamic> toJson() => {
        'source': source,
        'file': file,
        'slot': slot,
        'label': label,
        'codec': codec,
        'bytes': bytes,
        'width': width,
        'seconds': seconds,
        'zip': zip,
        'complete': complete,
        'identityValid': identityValid,
        'state': state.name
      };
  factory SmartCandidate.fromJson(Map x) => SmartCandidate(
      source: x['source'],
      file: x['file'],
      slot: x['slot'],
      label: x['label'],
      codec: x['codec'] ?? '',
      bytes: x['bytes'],
      width: x['width'] ?? 0,
      seconds: x['seconds'] ?? 0,
      zip: x['zip'] ?? false,
      complete: x['complete'] ?? false,
      identityValid: x['identityValid'] ?? false,
      state: EvidenceState.values.byName(x['state']));
}

class SmartChoice {
  final SmartCandidate selected;
  final List<SmartCandidate> backups;
  final bool awaitingUpgrade;
  final String reason;
  const SmartChoice(
      this.selected, this.backups, this.awaitingUpgrade, this.reason);
}

class SmartSelector {
  /// Complete only against a unique explicit episode-count declaration and
  /// actual continuous directory coverage, never the word "全集" alone.
  static bool completeSatisfied(String kind, Map<String, SmartChoice> choices) {
    if (choices.isEmpty ||
        choices.values
            .any((c) => !c.selected.complete || !c.selected.satisfactory))
      return false;
    if (kind == 'movie') return true;
    if (kind != 'tv') return false;
    final counts = {
      for (final c in choices.values)
        for (final m
            in RegExp(r'(?:全|共)(\d{1,3})集').allMatches(c.selected.label))
          int.parse(m[1]!)
    };
    if (counts.length != 1 || counts.single < 1) return false;
    // Slots carry their own season ("2:1"); a later season must not be
    // compared against hard-coded season-1 keys.
    final seasons = choices.keys.map((k) => k.split(':').first).toSet();
    if (seasons.length != 1) return false;
    final season = seasons.single;
    final expected = {for (var i = 1; i <= counts.single; i++) '$season:$i'};
    return choices.length == expected.length &&
        choices.keys.every(expected.contains);
  }

  static int _range(SmartCandidate c) => c.dv ? 3 : c.hdr ? 2 :
      c.dynamicRangeDeclarations.contains('sdr') ? 1 : 0;

  // A context-free comparator never switches dimensions for a particular pair.
  static int _compareSignals(SmartCandidate a, SmartCandidate b) {
    for (final value in [a.resolution.compareTo(b.resolution),
      (b.low ? 1 : 0).compareTo(a.low ? 1 : 0),
      _range(a).compareTo(_range(b)), a.bytes.compareTo(b.bytes),
      (a.codec.isNotEmpty ? 1 : 0).compareTo(b.codec.isNotEmpty ? 1 : 0),
      (a.high ? 1 : 0).compareTo(b.high ? 1 : 0)]) {
      if (value != 0) return value;
    }
    return 0;
  }

  // Compatibility API without a candidate-set context: one transitive size-first
  // key. Production selection MUST use compareIn with immutable cohort bands.
  static int compare(SmartCandidate a, SmartCandidate b) {
    for(final value in [a.resolution.compareTo(b.resolution),
      (b.low?1:0).compareTo(a.low?1:0),a.bytes.compareTo(b.bytes)]) {
      if(value!=0)return value;
    }
    return _compareSignals(a,b);
  }

  /// One immutable volume-band assignment for the WHOLE logical episode.
  /// Unknown durations conservatively retain dynamic-range ordering.
  static Map<SmartCandidate, int> volumeBands(Iterable<SmartCandidate> input) {
    final cohorts = <String, List<SmartCandidate>>{};
    for (final c in input) {
      cohorts.putIfAbsent('${c.resolution}:${c.low}', () => []).add(c);
    }
    final bands = <SmartCandidate, int>{};
    for (final rows in cohorts.values) {
      final durations=rows.map((c)=>c.seconds).toList()..sort();
      final comparable=durations.first>0 && durations.last-durations.first<=30;
      rows.sort((a,b)=>b.bytes.compareTo(a.bytes));
      var band=0, anchor=rows.first.bytes;
      for(final c in rows) {
        if(comparable && c.bytes*13<anchor*10){band++;anchor=c.bytes;}
        bands[c]=comparable?band:0;
      }
    }
    return bands;
  }

  static int compareIn(Map<SmartCandidate,int> bands, SmartCandidate a, SmartCandidate b) {
    final fit=a.preferenceFit.compareTo(b.preferenceFit);
    if(fit!=0)return fit;
    final resolution=a.resolution.compareTo(b.resolution);
    if(resolution!=0)return resolution;
    if(a.low!=b.low)return a.low?-1:1;
    // Saving data: between equal fits the smaller copy wins, never the larger.
    if(QualityPreference.mode==QualityMode.fhdSaver&&a.bytes>0&&b.bytes>0&&a.bytes!=b.bytes)return b.bytes.compareTo(a.bytes);
    final band=(bands[b]??0).compareTo(bands[a]??0);
    return band!=0?band:_compareSignals(a,b);
  }

  static bool materialUpgrade(SmartCandidate candidate, SmartCandidate current,
      {Map<SmartCandidate,int>? bands}) {
    final context=bands??volumeBands([candidate,current]);
    if(!candidate.usable || !candidate.complete || compareIn(context,candidate,current)<=0)return false;
    // In a 1080p mode only a better fit is worth a new save; a bigger file is not.
    if(QualityPreference.fhd)return !current.satisfactory || candidate.preferenceFit>current.preferenceFit;
    if(!current.satisfactory || candidate.resolution>current.resolution || (candidate.hdr&&!current.hdr))return true;
    return candidate.seconds>0 && current.seconds>0 &&
      (candidate.seconds-current.seconds).abs()<=30 && candidate.bytes*10>current.bytes*13;
  }

  static Map<String, SmartChoice> select(Iterable<SmartCandidate> input,
      {Map<String, SmartCandidate> existing = const {}, Set<String> excludedSources = const {}}) {
    final groups = <String, List<SmartCandidate>>{};
    final seen = <String>{}, copies = <String>{};
    final rows = input.toList();
    // Mirrors of one upload share its name and size, so one measurement covers
    // them all, including listings from another profile that never opened it.
    final measured = <String, int>{};
    String upload(SmartCandidate c) => '${c.slot}|${c.bytes}|${c.zip}|${c.label.split('/').last.trim()}';
    for (final c in [...rows, ...existing.values]) {
      if (c.width > 0 && c.bytes > 0) measured[upload(c)] = c.width;
    }
    for (final raw in rows) {
      // The prepared copy carries its measured quality; its unopened listing must not outrank it.
      final kept = existing[raw.slot];
      final c = kept != null && kept.file == raw.file && kept.source == raw.source ? kept
          : raw.width == 0 && raw.bytes > 0 && measured[upload(raw)] != null ? raw.withWidth(measured[upload(raw)]!)
          : raw;
      // The same file reached through two folders of one share is one copy.
      final copy = '${c.slot}|${c.source.split(':').first}|${c.bytes}|${c.zip}|${c.label.split('/').last.trim()}';
      if (c.usable && seen.add('${c.source}:${c.file}') && (c.bytes <= 0 || copies.add(copy)))
        groups.putIfAbsent(c.slot, () => []).add(c);
    }
    final out = <String, SmartChoice>{};
    for (final entry in groups.entries) {
      final rows = entry.value;
      final previous = existing[entry.key];
      final bands = volumeBands([...rows, if(previous!=null && !rows.contains(previous)) previous]);
      rows.sort((a, b) {
        final q = compareIn(bands, b, a);
        if (q != 0) return q;
        final old = existing[entry.key];
        if (old != null) {
          final ao=a.file==old.file && a.source==old.source, bo=b.file==old.file && b.source==old.source;
          if(ao!=bo)return ao?-1:1;
        }
        if (a.zip != b.zip) return a.zip ? 1 : -1;
        return '${a.source}:${a.file}'.compareTo('${b.source}:${b.file}');
      });
      final old = existing[entry.key];
      final eligible=rows.where((c)=>!excludedSources.contains(c.source)).toList();
      if(eligible.isEmpty && old==null)continue;
      var best = eligible.isNotEmpty?eligible.first:old!;
      // A satisfactory prepared version is sticky; never replace it for mux-size noise.
      if (old != null &&
          old.usable && !excludedSources.contains(old.source) &&
          !old.low &&
          !materialUpgrade(best,old,bands:bands)) best = old;
      out[entry.key] = SmartChoice(
          best,
          [...rows,if(old!=null && !rows.any((c)=>c.file==old.file&&c.source==old.source))old]
              .where((c) => c.file != best.file || c.source != best.source)
              .toList(),
          !best.satisfactory,
          '${best.resolution} / ${best.label}; packaging only breaks quality ties');
    }
    for (final e in existing.entries) {
      out.putIfAbsent(
          e.key,
          () => SmartChoice(e.value, [], e.value.low,
              'retain existing while discovery is incomplete'));
    }
    return out;
  }
}

/// Eligibility only, never a final ranking or bitstream-format claim.
class EarlyDvPreparation {
  static const minimumBytes=5000000000; // decimal GB, not directory or season size
  static bool qualifies(SmartCandidate c,String target) =>
    !QualityPreference.fhd && !c.unplayable && c.slot==target && c.usable && c.complete && c.resolution>=3840 && c.dv &&
    c.bytes>=minimumBytes && !RegExp(r'全集|合集|整季|预告|花絮|加更|陪看').hasMatch(c.label);
}

class SmartWatch {
  int activeMs = 0;
  bool confirmed = false;
  final Map<String, int> totals = {};
  bool record(
      {required String session, required int total, required bool valid}) {
    if (!valid || total < 0) return false;
    final previous = totals[session] ?? 0;
    if (total < previous) return false;
    totals[session] = total;
    activeMs += total - previous;
    if (!confirmed && activeMs >= 300000) {
      confirmed = true;
      return true;
    }
    return false;
  }

  Map<String, dynamic> toJson() =>
      {'activeMs': activeMs, 'confirmed': confirmed, 'totals': totals};
  SmartWatch();
  SmartWatch.restore(Map x) {
    activeMs = x['activeMs'];
    confirmed = x['confirmed'];
    totals.addAll(Map<String, int>.from(x['totals']));
  }
}

/// A durable read-only recovery window; total execution attempts stay intact.
class PrecheckRecovery {
  int attemptBase = 0, failures = 0;
  DateTime nextCheck;
  DateTime? lastFailure, lastCheck;
  String state = 'waiting';
  PrecheckRecovery(DateTime now) : nextCheck = now;
  void defer(DateTime now) {
    failures++;
    nextCheck = now.add(Duration(minutes: failures == 1 ? 5 : failures == 2 ? 15 : 60));
  }
  void failed(DateTime now) {
    lastFailure = now;
    state = 'waiting';
    defer(now);
  }
  void checked(DateTime now, {required bool healthy, required int total}) {
    lastCheck = now;
    if (healthy) {
      attemptBase = total;
      state = 'recovered';
    } else {
      state = 'unavailable';
      defer(now);
    }
  }
  Map<String, dynamic> toJson() => {
    'attemptBase': attemptBase, 'failures': failures, 'state': state,
    'nextCheck': nextCheck.toUtc().toIso8601String(),
    'lastFailure': lastFailure?.toUtc().toIso8601String(),
    'lastCheck': lastCheck?.toUtc().toIso8601String(),
  };
  factory PrecheckRecovery.fromJson(Map row) => PrecheckRecovery(DateTime.parse(row['nextCheck']))
    ..attemptBase = row['attemptBase'] as int
    ..failures = row['failures'] as int
    ..state = row['state'] as String
    ..lastFailure = DateTime.tryParse(row['lastFailure'] ?? '')
    ..lastCheck = DateTime.tryParse(row['lastCheck'] ?? '');
}

class SmartPreparationPlan {
  final String id, account, content;
  int revision;
  String target;
  bool preparing = false, cancelled = false;
  SmartWatch watch;
  final Map<String, String> tasks, media;
  final Map<String, String> inputs = {};
  final Map<String, int> attempts = {};
  /// When each copy last failed (epoch ms): failures cool down instead of
  /// barring a copy for good.
  final Map<String, int> failedAt = {};
  final Set<String> fallbackUsed = {};
  final Set<String> excludedSources = {};
  final Map<String,String> manualChoices = {};
  /// Sizes of copies that turned out broken while playing, by slot.
  final Map<String,List<int>> brokenSizes = {};
  /// Series: the episodes of each source that this device could not play, by
  /// what was wrong with them. Playing one of its episodes clears the source.
  final Map<String,Map<String,Set<String>>> formatFailures = {};
  /// Two episodes with the same problem: the rest was made the same way.
  Set<String> get unplayableSources => {for(final e in formatFailures.entries)
      if(e.value.values.any((slots)=>slots.length>=2))e.key};
  /// Saved files that were deleted from the drive; never shown as prepared again.
  final Set<String> goneMedia = {};
  SmartPreparationPlan(
      {required this.id,
      required this.account,
      required this.content,
      required this.target,
      this.revision = 1,
      SmartWatch? watch,
      Map<String, String>? tasks,
      Map<String, String>? media})
      : watch = watch ?? SmartWatch(),
        tasks = tasks ?? {},
        media = media ?? {};
  List<String> pending(Iterable<String> slots) => slots
      .where((s) => !media.containsKey(s) && !tasks.containsKey(s))
      .toList();
  bool accepts(String a, int r) => a == account && r == revision && !cancelled;
  void switchSource() {
    revision++;
    cancelled = false;
  }

  void cancelFuture() {
    cancelled = true;
    revision++;
  }

  Map<String, dynamic> toJson() => {
        'schema': 1,
        'id': id,
        'account': account,
        'content': content,
        'target': target,
        'revision': revision,
        'watch': watch.toJson(),
        'tasks': tasks,
        'media': media,
        'cancelled': cancelled,
        'inputs': inputs,
        'attempts': attempts,
        'failedAt': failedAt,
        'fallbackUsed': fallbackUsed.toList(),
        'manualChoices':manualChoices,
        if(brokenSizes.isNotEmpty)'brokenSizes':brokenSizes,
        if(formatFailures.isNotEmpty)'formatFailures':{for(final s in formatFailures.entries)s.key:{for(final e in s.value.entries)e.key:e.value.toList()}},
        if(goneMedia.isNotEmpty)'goneMedia':goneMedia.toList(),
        'excludedSources': excludedSources.toList()
      };
  factory SmartPreparationPlan.fromJson(Map x) {
    if (x['schema'] != 1)
      throw const FormatException('Unknown preparation schema');
    final p = SmartPreparationPlan(
        id: x['id'],
        account: x['account'],
        content: x['content'],
        target: x['target'],
        revision: x['revision'],
        watch: SmartWatch.restore(x['watch']),
        tasks: Map<String, String>.from(x['tasks']),
        media: Map<String, String>.from(x['media']));
    p.cancelled = x['cancelled'];
    p.inputs.addAll(Map<String, String>.from(x['inputs'] ?? {}));
    p.attempts.addAll(Map<String, int>.from(x['attempts'] ?? {}));
    p.failedAt.addAll(Map<String, int>.from(x['failedAt'] ?? {}));
    p.fallbackUsed.addAll(List<String>.from(x['fallbackUsed'] ?? []));
    p.excludedSources.addAll(List<String>.from(x['excludedSources'] ?? []));
    p.manualChoices.addAll(Map<String,String>.from(x['manualChoices']??{}));
    for(final e in (x['brokenSizes'] as Map? ?? const {}).entries)p.brokenSizes[e.key as String]=List<int>.from(e.value as List);
    for(final s in (x['formatFailures'] as Map? ?? const {}).entries)p.formatFailures[s.key as String]={for(final e in (s.value as Map).entries)e.key as String:Set<String>.from(e.value as List)};
    p.goneMedia.addAll((x['goneMedia'] as List? ?? const []).whereType<String>());
    return p;
  }
  String encode() => jsonEncode(toJson());
}

class SmartRefresh {
  static bool due(
          {required DateTime now,
          DateTime? checked,
          bool running = false,
          bool complete = false,
          bool satisfied = false,
          bool serial = true,
          bool missing = false,
          bool upgrade = false,
          bool incomplete = false}) =>
      !running &&
      !(complete && satisfied && !missing && !upgrade && !incomplete) &&
      (serial || missing || upgrade || incomplete) &&
      (checked == null ||
          now.difference(checked) >=
              Duration(minutes: missing ? 2 : incomplete ? 10 : 30));
}
