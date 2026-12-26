import 'playback_priority.dart';
import 'season_title.dart' as season_title;
import 'page_discovery.dart';
import 'preparation_metrics.dart';
import 'preparation_progress.dart';
import 'variety_catalogue.dart';
import 'episode_anomalies.dart';
import 'mixed_in_source.dart';
import 'search_trace.dart';
import 'candidate_display_policy.dart';
import 'release_semantics.dart';
import 'serial_archive_attempts.dart';
import 'dart:convert';
import 'smart_zip_cleanup.dart';
import 'context_qualification.dart';
import 'quark_workspace.dart';
import 'dart:async';
import 'network_health.dart';
import 'package:flutter/foundation.dart';
import '../models/content_item.dart';
import '../widgets/serial_manual_rescue.dart';
import 'playback_controller.dart';
import 'serial_content_controller.dart';
import 'serial_content_identity.dart';
import 'serial_transfer_batch.dart';
import 'serial_video_save.dart';
import 'episode_binding.dart';
import 'episodic_parser.dart';
import 'search_provider.dart';
import 'resource.dart';
import 'pansou.dart';
import 'movie_watch_state.dart';
import 'quality_preference.dart';
import 'smart_preparation.dart';
import 'episode_zero.dart';
import 'serial_probe_gate.dart';

String? smartEpisodeSlot(EpisodeLocator loc, String kind) {
  if (kind == 'movie') return 'movie';
  if (!loc.structured) return null;
  if (kind == 'variety')
    return loc.date != null || loc.issue != null || loc.episodes.length == 1
        ? jsonEncode([
            'variety',
            loc.date,
            loc.issue ?? loc.episodes.singleOrNull?.toString(),
            loc.part,
            loc.variant
          ])
        : null;
  return loc.episodes.length == 1
      ? '${loc.season ?? 1}:${loc.episodes.single}'
      : null;
}

/// Owns intent/selection only. All side effects run on the original serial batch.
class SmartPreparationService extends ChangeNotifier {
  final PlaybackController service;
  final ContentItem target;
  final EpisodeBindingStore store;
  final DateTime Function() _now;
  SmartPreparationService(this.service, this.target, this.store, {DateTime Function()? now})
      : _now = now ?? DateTime.now;
  static final _qualityHint = RegExp(r'高码|HDR|DV|杜比|HQ|4K|2160', caseSensitive: false);
  static final _dvHint = RegExp(r'(?<![a-z])DV(?![a-z])|杜比视界|Dolby ?Vision|DoVi', caseSensitive: false);
  static final _hdrHint = RegExp(r'HDR', caseSensitive: false);
  static final _completeHint = RegExp(r'完结|全\d+集|全集|已完结');
  /// Shares inspected at once during discovery; the Quark pool caps sockets.
  static const _discoveryWorkers = 8;
  /// Directory reads per share; one huge multi-season share must not use up
  /// the whole discovery budget.
  static const _perShareDirectories = 8;
  /// Season named in the work title ("…第四季", Douban's "五十公里桃花坞6"), or
  /// null for a whole-series entry such as most TMDB shows. A movie's trailing
  /// number is a sequel, not a season.
  int? get titleSeason => target.contentType == 'movie'
      ? season_title.cnSeasonNumber(target.title)
      : season_title.titleSeasonNumber(target.title);
  /// Title without its season marker, for a fallback search.
  String? get seasonBaseTitle => season_title.seasonBaseTitle(target.title,
      trailingNumber: target.contentType != 'movie');
  static String? stripSeason(String title) => season_title.seasonBaseTitle(title);
  /// Season the user picked in the episode picker for a whole-series entry.
  /// Discovery then reads only that season's folders.
  int? focusSeason;
  /// Season a folder name declares: 第三季, Season 3, S03, The.Show.S03.1080p.
  static int? folderSeason(String name) {
    final values = <int>{};
    for (final m in RegExp(
            r'第([0-9零〇一二两三四五六七八九十百]+)季|Season[ ._-]*(\d{1,2})(?!\d)|(?<![a-z0-9])S(\d{1,2})(?![\dE])',
            caseSensitive: false)
        .allMatches(name)) {
      final v = EpisodicParser.number(m[1] ?? m[2] ?? m[3]!);
      if (v != null) values.add(v);
    }
    return values.length == 1 ? values.single : null;
  }
  final _precheckRecovery = <String, PrecheckRecovery>{};
  int _attemptCount(String? file) => file == null ? 0 :
      ((plan?.attempts[file] ?? 0) - (_precheckRecovery[file]?.attemptBase ?? 0)).clamp(0, 1 << 30);
  /// A copy that failed waits 2 h, then 6 h, then 24 h before an upgrade tries
  /// it again: a failure may be passing, a dead share leaves the search results.
  @visibleForTesting
  static Duration upgradeCooldown(int failures) => failures <= 0 ? Duration.zero
      : failures == 1 ? const Duration(hours: 2)
      : failures == 2 ? const Duration(hours: 6) : const Duration(hours: 24);
  bool _cooling(String file) {
    final p = plan, n = _attemptCount(file);
    if (p == null || n == 0) return false;
    final now = NetworkHealth.shared.now();
    // A failure recorded before failure times were kept starts its wait now.
    final at = p.failedAt.putIfAbsent(file, () => now);
    return now - at < upgradeCooldown(n).inMilliseconds;
  }
  /// The copy behind a prepared, playable slot: a fallback that succeeded is
  /// the slot's main copy from then on, not a recovery to hold on to.
  bool _preparedFrom(String slot, String file) =>
      plan?.inputs[slot] == file && plan?.media[slot] != null;
  late final PageDiscovery pageDiscovery = PageDiscovery('${store.profile}:${target.key}');
  bool _loaded = false;
  int catalogueRevision=0;
  int? _earlyEpisode; String? _earlySlot;
  int _earlyIntent=0; int? _earlyClaim;
  SmartPreparationPlan? _earlyPlan; int? _earlyRevision;
  /// Callers of [discover] waiting for the episode list. They are released as
  /// soon as every episode has a trustworthy copy (see `readyNow` in
  /// [_discover]); the run itself keeps looking for backups and upgrades.
  final _readyWaiters = <Completer<void>>[];
  String? _earlyListAccount;
  void _releaseReadyWaiters() {
    for (final w in _readyWaiters) {
      if (!w.isCompleted) w.complete();
    }
    _readyWaiters.clear();
  }
  /// Stops a run still searching in the background (another season was picked).
  void cancelBackgroundDiscovery() { if (discovering) pageDiscovery.cancel(); }
  Future<void>? _earlyWork;
  PreparationMetrics? _metrics;

  SmartPreparationPlan? plan;
  String? _account;
  Future<void>? _restoring;
  int _persisting=0, _queueRuns=0, _persistVersion=0;
  bool _durable=false, _watchDirty=false;
  Future<void>? _watchWriting;
  Map<String,dynamic>? _pendingWatch;
  String get _watchKey=>'smart-watch:v1:${plan!.account}:${store.profile}:${target.key}';
  /// Open pages, visible or not: a menu or the player over a page must not let
  /// its plan be dropped, or watching would no longer prepare what follows.
  final _pages = <Object>{};
  void holdPage(Object page) => _pages.add(page);
  void releasePage(Object page) => _pages.remove(page);
  bool get safeIdle => _pages.isEmpty && _views.isEmpty && !pageDiscovery.hasConsumers && !discovering &&
    _discovery==null && _restoring==null && _persisting==0 && _queueRuns==0 &&
    _earlyWork==null && _watchWriting==null && !_watchDirty && batch?.running!=true && !_hasWorkSession &&
    (_durable || (files.isEmpty && plan==null));
  void releaseIdle() { assert(safeIdle); onPublished=null; super.dispose(); }
  Future<void> _saveWatch() {
    final p=plan!;
    _watchDirty=true;
    _pendingWatch={'storageKey':_watchKey,'plan':p.id,'revision':p.revision,'watch':jsonDecode(jsonEncode(p.watch.toJson()))};
    if(_watchWriting!=null)return _watchWriting!;
    return _watchWriting=_drainWatch().whenComplete(() {
      _watchWriting=null; service.scheduleSmartTrim();
    });
  }
  Future<void> _drainWatch() async {
    while(_pendingWatch!=null){final row=_pendingWatch!;_pendingWatch=null;final storageKey=row.remove('storageKey') as String;await service.discoveryStorage.write(storageKey,row);}
    _watchDirty=false;
  }

  Map<String, SmartChoice> choices = {};
  final files = <String, ShareFile>{};
  /// Share files playing before their save finished: share file id -> slot.
  final directPlays = <String, String>{};

  /// The selected copy of [slot] when it can play straight from the share
  /// while its save runs: a verified, non-zip video that is not saved yet.
  /// A zip copy is never swapped for a lower one; it waits for its save.
  ShareFile? directPlayable(String slot) {
    if (target.contentType != 'tv' || selectedMedia.containsKey(slot)) return null;
    final c = choices[slot]?.selected, f = c == null ? null : files[c.file];
    if (c == null || f == null || !c.usable || c.zip || f.accountOwned || !f.isVideo ||
        f.name.toLowerCase().endsWith('.zip')) return null;
    return f;
  }

  /// Whether [slot]'s chosen copy is an archive that must be saved first.
  bool waitsForArchive(String slot) =>
      !selectedMedia.containsKey(slot) && choices[slot]?.selected.zip == true;
  final sourceStates = <String, String>{};
  bool discoveryComplete = false;
  bool _discoveryPartial = false;
  Map<String,List<String>> quarantined = {};
  List<SmartCandidate> quarantinedCandidates = [];
  Cancellation? _discovery;
  SerialTransferBatch? batch;
  String get queueStatus {
    final job=service.serialTransfers['${store.profile}:${target.key}'];
    if(job?.running==true)return job!.executing?'后台准备中 · 已完成 ${job.finished} 项':job.waiting?'排队中 · 等待当前任务':'后台准备中';
    if(plan?.cancelled==true)return '后续准备已停止';
    if(job?.outcomes.values.contains('PAUSED')==true)return '准备已暂停 · 返回作品后恢复';
    final blocked = plan?.tasks.entries.where((e) =>
        e.value == 'ARCHIVE_PRECHECK_NETWORK' && !selectedMedia.containsKey(e.key)).toList() ?? [];
    if (blocked.isNotEmpty) {
      final episodes = blocked.take(6).map((e) => e.key.split(':').last).join('、');
      return '第$episodes集准备受阻：ZIP提交前网络检查失败，可重试或选择其他来源';
    }
    return '';
  }
  bool get discovering => pageDiscovery.running;
  // Set only while a dead variety programme asks for a fresh cross-source search.
  bool _forceSearch = false;
  String? discoveryFailure;
  String discoveryStatus = '探查新资源中';
  void _setDiscoveryStatus(String status) {
    discoveryStatus = status;
    notifyListeners();
  }
  bool _suspended = false;
  String phase = '尚未准备', error = '';
  DateTime? checked;
  final selectedMedia = <String, ShareFile>{};
  final preparedCandidates=<String,SmartCandidate>{};
  final upgradeStates=<String,String>{};
  DateTime? preparationStarted;
  Map<String,dynamic>? _publication;
  String upgradeStatus(String slot) {
    if(!selectedMedia.containsKey(slot))return '';
    if (upgradeStates[slot] == 'ready') return '已升级，原资源保留在回执中';
    if (plan?.inputs[slot] == choices[slot]?.selected.file) return '';
    return switch(upgradeStates[slot]){'preparing'=>'正在准备高质量升级','failed'=>'升级暂未成功，保留原可播放资源',_=>'已发现更优候选，等待安全升级'};
  }
  /// Source folder named after another work that merely contains this title.
  /// Or a series folder whose episodes are another show's under this title.
  bool _foreignSource(SmartCandidate c) => target.contentType != 'variety' &&
      (ContextQualifier.gluedTitle(ContextQualifier.titles(target), c.label.split('/').first) || _mixedInCopy(c));
  final _mixedIn = <String>{};
  /// A copy the user pointed at stays theirs.
  bool _mixedInCopy(SmartCandidate c) => _mixedIn.contains(c.source) && plan?.manualChoices[c.slot] != c.file;
  /// The verdict on a folder stands until later evidence can judge it again.
  void _judgeSources(Iterable<SmartCandidate> rows) {
    if (target.contentType != 'tv') return;
    for (final e in foreignSeriesSources(rows, aired: _allSeasons ? null : doubanAired(_metadata ?? target),
        season: titleSeason ?? focusSeason ?? 1).entries) {
      if (!e.value) { _mixedIn.remove(e.key); }
      else if (_mixedIn.add(e.key)) { searchTrace('smartSourceMixedIn', {'title': target.title, 'source': e.key}); }
    }
  }
  /// Episodes already prepared from such a folder are taken back: each is
  /// prepared again from a right source, or leaves the episode list.
  void _dropMixedIn() {
    if (_mixedIn.isEmpty || target.contentType != 'tv' || batch?.running == true) return;
    final ids = <String>{};
    for (final slot in selectedMedia.keys.toList()) {
      final c = _prepared(slot), media = selectedMedia[slot]!;
      if (c == null || !_mixedInCopy(c) || service.smartMediaPlaying(media.identity.id)) continue;
      ids.add(media.identity.id);
      selectedMedia.remove(slot);
      preparedCandidates.remove(slot);
      upgradeStates.remove(slot);
      plan?.inputs.remove(slot);
      plan?.media.remove(slot);
      plan?.fallbackUsed.remove(slot);
      _localBeforeFamily.remove(slot);
      _published.remove(slot);
    }
    if (ids.isEmpty) return;
    searchTrace('smartMixedInDropped', {'title': target.title, 'episodes': ids.length});
    unawaited(store.dropPrepared(target.key, ids).catchError((Object _) {}));
  }
  SmartCandidate? _prepared(String slot) => _measured(preparedCandidates[slot] ?? [if(choices[slot]!=null)choices[slot]!.selected,...?choices[slot]?.backups].where((c)=>c.file==plan?.inputs[slot]).firstOrNull, selectedMedia[slot]);
  /// A ZIP or unlabelled file is ranked by the folder's claim until it is
  /// opened; once the prepared copy is measured, its real width counts, so a
  /// "4K HDR" folder that held 1080p can still be upgraded.
  static SmartCandidate? _measured(SmartCandidate? c, ShareFile? media) {
    final w = media?.videoWidth ?? 0;
    if (c == null || w <= 0 || w == c.width) return c;
    return c.withWidth(w);
  }
  final _published = <String>{};
  Future<void> Function(EpisodeSourceBinding)? onPublished;
  String get key =>
      'smart-prepare:v2:${plan?.account ?? _account ?? 'anonymous'}:${store.profile}:${target.key}';
  bool get sampleReady =>
      plan != null &&
      _account == plan!.account &&
      _published.contains(plan!.target) &&
      selectedMedia.containsKey(plan!.target);
  bool get satisfiedComplete =>
      SmartSelector.completeSatisfied(target.contentType, choices) && choices.entries.every((e)=>selectedMedia.containsKey(e.key)&&plan?.inputs[e.key]==e.value.selected.file);
  int get progress => PreparationProgress.estimate(preparationStarted,DateTime.now(),ready:sampleReady);
  bool get estimating => !sampleReady && preparationStarted!=null && error.isEmpty && plan?.cancelled!=true &&
    (discovering || batch?.running==true) && !_suspended;
  String get progressText=>error.isNotEmpty?error:plan?.cancelled==true?'后续准备已停止':batch?.running==true?phase:discovering?discoveryStatus:'准备观看';
  Future<void> _persist() async {
    _persisting++;
    final version=++_persistVersion;_durable=false;
    try {
    final current = plan;
    final account = current?.account ?? _account;
    if (account == null) return;
    final storageKey = 'smart-prepare:v2:$account:${store.profile}:${target.key}';
    final planJson = current?.toJson();
    final inputs = <String, String>{...?current?.inputs};
    final media = <String, String>{...?current?.media};
    final evidence = Map<String, SmartCandidate>.of(preparedCandidates);
    for (final entry in _localBeforeFamily.entries) {
      final (file, candidate, input, mediaId) = entry.value;
      if (candidate == null) { evidence.remove(entry.key); }
      else { evidence[entry.key] = candidate; }
      if (input == null) { inputs.remove(entry.key); }
      else { inputs[entry.key] = input; }
      if (mediaId == null || file == null) { media.remove(entry.key); }
      else { media[entry.key] = mediaId; }
    }
    if (planJson != null) { planJson['inputs'] = inputs; planJson['media'] = media; }
    await service.discoveryStorage.write(storageKey, {
      'plan': planJson,
      'account': account,
      'preparedCandidates':{for(final e in evidence.entries)e.key:e.value.toJson()},
      'upgradeStates':upgradeStates,
      'precheckRecovery': {for (final e in _precheckRecovery.entries) e.key: e.value.toJson()},
      'preparationStarted':preparationStarted?.toUtc().toIso8601String(),
      'publication':_publication,
      'files': [for (final f in files.values) serializeSerialFile(f)],
      'chosen': {for (final e in choices.entries) e.key: e.value.selected.file},
      'candidates': [
        for (final e in choices.values) ...[
          e.selected.toJson(),
          ...e.backups.map((c) => c.toJson())
        ]
      ],
      'media': {
        for (final e in _localMedia().entries)
          e.key: serializeSerialFile(e.value)
      },
      'quarantine': quarantined,
      'quarantinedCandidates':quarantinedCandidates.map((c)=>c.toJson()).toList(),
      'discoveryComplete': !_discoveryPartial && discoveryComplete,
      'sourceStates': sourceStates,
      'checked': checked?.toUtc().toIso8601String()
    });
    // A read-only catalogue is not a resumable cloud-preparation intent.
    if (current == null) { if(version==_persistVersion)_durable=true; return; }
    final index = Map<String, dynamic>.from(service.preferences
                .getString('smart.prepare.index') ==
            null
        ? {}
        : jsonDecode(service.preferences.getString('smart.prepare.index')!));
    index[storageKey] = {
      'profile': store.profile,
      'content': target.toJson(),
      'account': account
    };
    if (!await service.preferences
        .setString('smart.prepare.index', jsonEncode(index)))
      throw StateError('Preparation index persistence failed');
    if(version==_persistVersion)_durable=true;
    } catch (_) { _durable=false; rethrow; } finally { _persisting--; service.scheduleSmartTrim(); }
  }

  String? get account => _account ?? plan?.account;
  final _familyPrepared = <(String, String), ShareFile>{};
  final _familyOutputs = <(String, String), ShareFile>{};
  final _localBeforeFamily = <String, (ShareFile?, SmartCandidate?, String?, String?)>{};

  Map<String, ShareFile> _localMedia() {
    final local = Map<String, ShareFile>.of(selectedMedia);
    for (final entry in _localBeforeFamily.entries) {
      final previous = entry.value.$1;
      if (previous == null) { local.remove(entry.key); }
      else { local[entry.key] = previous; }
    }
    return local;
  }

  EpisodeSourceBinding? get familyBinding {
    final account = _account;
    if (account == null || _familyPrepared.isEmpty || selectedMedia.isEmpty) return null;
    final rows = {for (final media in selectedMedia.values) media.identity.id: media};
    final slots = {for (final entry in selectedMedia.entries) entry.value.identity.id: entry.key};
    for (final entry in _familyOutputs.entries) {
      rows.putIfAbsent(entry.value.identity.id, () => entry.value);
      slots.putIfAbsent(entry.value.identity.id, () => entry.key.$1);
    }
    return EpisodeSourceBinding(
      contentKey: target.key, kind: target.contentType,
      share: const ShareCandidate(shareId: 'owned', name: '智能准备', source: 'save-only'),
      directoryFid: 'smart:${target.key}', directoryPath: '智能准备',
      accountScope: account, confirmed: true, active: true, extracted: true,
      preparedSlots: slots,
      snapshot: rows.values.map(EpisodeSnapshotFile.new).toList(),
    );
  }

  // Build a disposable account/work projection from intact legacy records.
  // Plans, manual selections, checkpoints and submission journals remain at their original keys.
  Future<void> _mergeFamily(String account) async {
    if (batch?.running == true || discovering) return;
    final recovering = _recoveringSelections;
    final ownerPlan = plan;
    final revision = ownerPlan?.revision;
    final profiles = <String>{'dad', 'mom', 'daughter', 'default'};
    try {
      final people = jsonDecode(store.prefs.getString('personalization.v1') ?? '{}') as Map;
      for (final row in (people['profiles'] as List? ?? []).whereType<Map>()) {
        if (row['id'] is String) profiles.add(row['id'] as String);
      }
    } on FormatException { /* Recover from binding keys below. */ }
      on TypeError { /* Older settings can use a different schema. */ }
    final suffix = ':${target.key}';
    const prefix = 'serial.bindings.v1:';
    for (final key in store.prefs.getKeys()) {
      if (key.startsWith(prefix) && key.endsWith(suffix)) {
        profiles.add(key.substring(prefix.length, key.length - suffix.length));
      }
    }
    final records = <(String, String)>{
      for (final profile in profiles) (profile, target.key),
      ...familySerialRecords(target, store, service.watch, account),
    }..remove((store.profile, target.key));
    final peerFiles = <String, ShareFile>{};
    final peerCandidates = <SmartCandidate>[];
    final prepared = <(String, String), ShareFile>{};
    final preparedEvidence = <SmartCandidate>[];
    final outputs = <(String, String), ShareFile>{};
    DateTime? latest;
    final ordered = records.toList()..sort((a, b) {
      final profile = a.$1.compareTo(b.$1);
      return profile != 0 ? profile : a.$2.compareTo(b.$2);
    });
    for (final (profile, contentKey) in ordered) {
      final peer = EpisodeBindingStore(store.prefs, profile: profile);
      final data = await service.discoveryStorage.readCritical(
          'smart-prepare:v2:$account:$profile:$contentKey');
      if (data == null || data['account'] != account) continue;
      final peerPlan = data['plan'];
      if (peerPlan is Map && (peerPlan['account'] != account || peerPlan['content'] != contentKey)) continue;
      final scoped = <String, ShareFile>{};
      for (final row in (data['files'] as List? ?? []).whereType<Map>()) {
        final file = deserializeSerialFile(row, const ShareCandidate(shareId: '', name: ''));
        if (file.accountOwned) continue;
        scoped[file.identity.id] = file;
      }
      peerFiles.addAll(scoped);
      final peerStart = peerCandidates.length;
      for (final row in (data['candidates'] as List? ?? []).whereType<Map>()) {
        final c = SmartCandidate.fromJson(row);
        final source = scoped[c.file];
        if (source != null && c.usable) {
          peerCandidates.add(target.contentType == 'variety'
              ? SmartCandidate.fromJson({...c.toJson(), 'slot': VarietyEpisode.parse(source.name, title: target.title).key})
              : c);
        }
      }
      if (peerCandidates.length > peerStart && data['checked'] is String) {
        final time = DateTime.tryParse(data['checked'] as String);
        if (time != null && (latest == null || time.isAfter(latest))) latest = time;
      }
      final bindings = peer.load(contentKey).where((b) =>
          b.confirmed && b.extracted && b.accountScope == account &&
          b.contentKey == contentKey && b.kind == target.contentType &&
          b.directoryFid == 'smart:$contentKey');
      final evidenceRows = <Object?, Object?>{...?data['preparedCandidates'] as Map?};
      if (peerPlan is Map && peerPlan['inputs'] is Map) {
        for (final entry in (peerPlan['inputs'] as Map).entries) {
          final old = (data['candidates'] as List? ?? []).whereType<Map>()
              .where((row) => row['slot'] == entry.key && row['file'] == entry.value).firstOrNull;
          if (old != null) evidenceRows.putIfAbsent(entry.key, () => old);
        }
      }
      final pending = data['publication'] is Map ? data['publication'] as Map : const {};
      final pendingMedia = pending['media'] is Map
          ? deserializeSerialFile(pending['media'] as Map, const ShareCandidate(shareId: 'owned', name: ''))
          : null;
      final verifiedPending = peerPlan is Map && pendingMedia != null &&
          pending['verified'] == true && pending['revision'] == peerPlan['revision'] &&
          pending['candidate'] is Map && pending['slot'] is String &&
          bindings.any((b) => b.preparedSlots[pendingMedia.identity.id] == pending['slot'] &&
              b.snapshot.any((r) => r.available && r.file.accountOwned && r.file.identity.id == pendingMedia.identity.id));
      if (verifiedPending) evidenceRows[pending['slot']] = pending['candidate'];
      final gone = {...?plan?.goneMedia,
        if (peerPlan is Map) ...(peerPlan['goneMedia'] as List? ?? const []).whereType<String>()};
      for (final row in evidenceRows.entries) {
        if (row.key is! String || row.value is! Map) continue;
        final slot = row.key as String;
        final candidate = SmartCandidate.fromJson(row.value as Map);
        final usePending = verifiedPending && pending['slot'] == slot;
        final mediaId = usePending
            ? deserializeSerialFile(pending['media'] as Map, const ShareCandidate(shareId: 'owned', name: '')).identity.id
            : (peerPlan is Map && peerPlan['media'] is Map ? (peerPlan['media'] as Map)[slot] : null);
        final input = usePending ? pending['input']
            : (peerPlan is Map && peerPlan['inputs'] is Map ? (peerPlan['inputs'] as Map)[slot] : null);
        if (input != candidate.file || candidate.slot != slot || !scoped.containsKey(candidate.file)) continue;
        for (final binding in bindings) {
          final snapshot = binding.snapshot.where((r) => r.available &&
              r.file.accountOwned && r.file.identity.id == mediaId && !gone.contains(mediaId) &&
              binding.preparedSlots[r.file.identity.id] == slot).firstOrNull;
          if (snapshot == null) continue;
          final normalized = target.contentType == 'variety'
              ? SmartCandidate.fromJson({...candidate.toJson(), 'slot': VarietyEpisode.parse(scoped[candidate.file]!.name, title: target.title).key})
              : candidate;
          prepared.putIfAbsent((normalized.slot, normalized.file), () => snapshot.file);
          outputs[(normalized.slot, snapshot.file.identity.id)] = snapshot.file;
          preparedEvidence.add(normalized);
          break;
        }
      }
    }
    if (account != await service.quark.workspaceAccount() || _account != account ||
        !identical(plan, ownerPlan) || plan?.revision != revision ||
        batch?.running == true || discovering) return;
    if (peerCandidates.isEmpty && prepared.isEmpty && _familyPrepared.isEmpty) return;
    _judgeSources([...peerCandidates, ...preparedEvidence, ...preparedCandidates.values,
      for (final choice in choices.values) ...[choice.selected, ...choice.backups]]);
    preparedEvidence.removeWhere((c) {
      if (!_mixedInCopy(c)) return false;
      final media = prepared.remove((c.slot, c.file));
      if (media != null) outputs.remove((c.slot, media.identity.id));
      return true;
    });
    for (final entry in _localBeforeFamily.entries) {
      final slot = entry.key;
      final (media, candidate, input, mediaId) = entry.value;
      selectedMedia.remove(slot);
      preparedCandidates.remove(slot);
      plan?.inputs.remove(slot);
      plan?.media.remove(slot);
      _published.remove(slot);
      if (media != null) { selectedMedia[slot] = media; _published.add(slot); }
      if (candidate != null) preparedCandidates[slot] = candidate;
      if (input != null) plan?.inputs[slot] = input;
      if (mediaId != null) plan?.media[slot] = mediaId;
    }
    _localBeforeFamily.clear();
    _dropMixedIn();
    _familyPrepared..clear()..addAll(prepared);
    _familyOutputs..clear()..addAll(outputs);
    files.addAll(peerFiles);
    final candidates = <(String, String), SmartCandidate>{};
    for (final c in [...peerCandidates, ...preparedEvidence,
        for (final choice in choices.values) ...[choice.selected, ...choice.backups]]) {
      candidates[(c.slot, c.file)] = c;
    }
    choices = SmartSelector.select((target.contentType == 'tv' ? withoutEpisodeZeroClips(candidates.values) : candidates.values).where((c) => !quarantined.containsKey(c.slot) && !_foreignSource(c)),
        excludedSources: plan?.excludedSources ?? {},
        // Another profile's unopened listing must not undo this copy's measurement.
        existing: {for (final slot in selectedMedia.keys) if (_prepared(slot) != null) slot: _prepared(slot)!});
    _restoreRecoveringChoices(recovering);
    final preparedBySlot = SmartSelector.select([
      ...preparedEvidence, ...preparedCandidates.values,
    ]);
    for (final e in preparedBySlot.entries) {
      final slot = e.key, pin = plan?.manualChoices[e.key];
      final options = [e.value.selected, ...e.value.backups];
      final best = pin == null ? options.first : options.where((c) => c.file == pin).firstOrNull;
      if (best == null) continue;
      final media = prepared[(slot, best.file)];
      if (media == null) continue;
      if (selectedMedia[slot]?.identity.id == media.identity.id) continue;
      _localBeforeFamily[slot] = (selectedMedia[slot], preparedCandidates[slot],
          plan?.inputs[slot], plan?.media[slot]);
      selectedMedia[slot] = media;
      preparedCandidates[slot] = best;
      plan?.inputs[slot] = best.file;
      plan?.media[slot] = media.identity.id;
      _published.add(slot);
    }
    for (final entry in (plan?.manualChoices ?? const <String, String>{}).entries) {
      final choice = choices[entry.key];
      if (choice == null) continue;
      final rows = [choice.selected, ...choice.backups];
      final pin = rows.where((c) => c.file == entry.value).firstOrNull;
      if (pin != null) {
        choices[entry.key] = SmartChoice(pin,
            rows.where((c) => c.file != pin.file).toList(), pin.low, '个人选源');
      }
    }
    if (choices.isNotEmpty && checked == null) checked = latest;
    _settleVariety();
    catalogueRevision++;
    notifyListeners();
  }
  /// A premiere shortly before the listed year still belongs to it.
  DateTime? get _seasonStart {
    final year = int.tryParse(target.year);
    return year == null || titleSeason == null ? null : DateTime(year, 1, 1).subtract(const Duration(days: 60));
  }
  bool _earlierSeason(String name) {
    final from = _seasonStart, d = VarietyEpisode.dateOf(name);
    return from != null && d != null && d.isBefore(from);
  }

  /// Variety: what cannot be this programme, or cannot play, leaves the list.
  /// Files of an earlier season mixed into the share go when the list also has
  /// files of this season; a share known to be gone and a copy that proved
  /// broken go while another copy of the programme is left. A prepared copy
  /// stays when only its share is gone.
  void _settleVariety() {
    if (target.contentType != 'variety') return;
    final p = plan;
    String name(SmartCandidate c) => files[c.file]?.name ?? c.label.split('/').last;
    final mixed = _seasonStart != null && choices.values.any((e) => [e.selected, ...e.backups].any((c) =>
        VarietyEpisode.dateOf(name(c)) != null && !_earlierSeason(name(c))));
    if (mixed && p != null && batch?.running != true) {
      for (final slot in selectedMedia.keys.toList()) {
        final input = files[p.inputs[slot]];
        if (input == null || !_earlierSeason(input.name)) continue;
        selectedMedia.remove(slot);
        preparedCandidates.remove(slot);
        p.inputs.remove(slot);
        p.media.remove(slot);
        p.manualChoices.remove(slot);
        _published.remove(slot);
      }
    }
    for (final slot in choices.keys.toList()) {
      final choice = choices[slot]!, all = [choice.selected, ...choice.backups];
      var rows = mixed ? all.where((c) => !_earlierSeason(name(c))).toList() : all;
      if (rows.isEmpty) { choices.remove(slot); continue; }
      final good = rows.where((c) => !varietyCopyBad(slot, c)).toList();
      if (good.isNotEmpty) rows = good;
      if (rows.length == all.length) continue;
      choices[slot] = SmartChoice(rows.first, rows.skip(1).toList(), !rows.first.satisfactory, choice.reason);
    }
  }

  /// The share is gone, or this copy (or one of the same size) broke off while playing.
  bool varietyCopyBad(String slot, SmartCandidate c) =>
      (plan?.brokenSizes[slot]?.any((n) => (n - c.bytes).abs() < 1 << 20) ?? false) ||
      ((!selectedMedia.containsKey(slot) || plan?.inputs[slot] != c.file) &&
          service.deadShares.isDead(c.source.split(':').first));

  bool _provedBroken(String slot, SmartCandidate c) =>
      plan?.brokenSizes[slot]?.any((n) => (n - c.bytes).abs() < 1 << 20) ?? false;

  /// Series: [c] comes from a source this device could not play twice for the
  /// same reason, or is the same file in another share.
  bool _formatBad(String slot, SmartCandidate c) {
    final p = plan;
    if (target.contentType != 'tv' || p == null || p.formatFailures.isEmpty) return false;
    final bad = p.unplayableSources;
    if (bad.isEmpty) return false;
    final choice = choices[slot];
    return bad.contains(c.source) || [if (choice != null) choice.selected, ...?choice?.backups]
        .any((o) => bad.contains(o.source) && (o.bytes - c.bytes).abs() < 1 << 20);
  }

  /// Series: a copy of [slot] to use instead of [current], which cannot be
  /// played here; null when it can, was picked by hand, or nothing else is left.
  SmartCandidate? _insteadOfFormat(String slot, SmartCandidate? current) {
    final p = plan, choice = choices[slot];
    if (p == null || choice == null || current == null || p.manualChoices.containsKey(slot) ||
        !_formatBad(slot, current)) return null;
    return [choice.selected, ...choice.backups].where((c) {
      final f = files[c.file];
      return f != null && c.usable && !c.unplayable && !p.excludedSources.contains(c.source) &&
          !_formatBad(slot, c) && !_provedBroken(slot, c) && !service.deadShares.isDead(f.share.shareId) &&
          _attemptCount(c.file) < 3 && !(_attemptCount(c.file) > 0 && _cooling(c.file));
    }).firstOrNull;
  }

  /// Series: copies from a source that cannot be played here go behind the
  /// others. They stay in the list, and first where nothing else is left.
  void _settleFormats() {
    if (target.contentType != 'tv' || plan?.unplayableSources.isNotEmpty != true) return;
    for (final slot in choices.keys.toList()) {
      final choice = choices[slot]!;
      if (plan!.manualChoices.containsKey(slot) || !_formatBad(slot, choice.selected)) continue;
      final next = choice.backups.where((c) => c.usable && !c.unplayable && !_formatBad(slot, c) && !_provedBroken(slot, c)).firstOrNull;
      if (next == null) continue;
      final rows = [choice.selected, ...choice.backups].where((c) => c != next).toList();
      choices[slot] = SmartChoice(next, [...rows.where((c) => !_formatBad(slot, c)), ...rows.where((c) => _formatBad(slot, c))],
          !next.satisfactory, '同一来源的其他集在这台设备上放不了');
    }
  }

  /// The copy the prepared file of [slot] was made from. A recovery that was
  /// cut off with the app leaves it unrecorded; the size then tells.
  String? _inputOf(String slot) {
    final known = plan?.inputs[slot], size = selectedMedia[slot]?.size ?? 0;
    if (known != null || size <= 0) return known;
    final was = preparedCandidates[slot], choice = choices[slot];
    return [if (was != null) was, if (choice != null) choice.selected, ...?choice?.backups]
        .where((c) => files[c.file]?.size == size).firstOrNull?.file;
  }

  /// The copy of [slot] just played did not play because of [problem].
  void _noteFormatFailure(SmartPreparationPlan p, String slot, String? file, String problem) {
    final choice = choices[slot], was = preparedCandidates[slot];
    final c = [if (was != null) was, if (choice != null) choice.selected, ...?choice?.backups]
        .where((c) => c.file == file).firstOrNull;
    if (target.contentType != 'tv' || c == null) return;
    p.formatFailures.putIfAbsent(c.source, () => {}).putIfAbsent(problem, () => {}).add(slot);
    searchTrace('formatFailure', {'slot': slot, 'problem': problem, 'left': p.unplayableSources.contains(c.source)});
    _settleFormats();
  }

  /// An episode of a source that plays: what failed there was that file alone.
  void _notePlays(SmartPreparationPlan p, String file) {
    if (p.formatFailures.isEmpty) return;
    final slot = selectedMedia.entries.where((e) => e.value.identity.id == file).firstOrNull?.key;
    final source = slot != null ? _prepared(slot)?.source
        : choices.values.expand((c) => [c.selected, ...c.backups]).where((c) => c.file == file).firstOrNull?.source;
    if (source != null && p.formatFailures.remove(source) != null) {
      searchTrace('formatPlays', {'slot': slot});
      unawaited(_persist());
    }
  }

  /// Whether the prepared copy of [slot] should be left before it is played.
  bool leavesFormat(String slot) => selectedMedia.containsKey(slot) && _insteadOfFormat(slot, _prepared(slot)) != null;

  /// Prepares the copy [leavesFormat] asks for. What was there stays when that fails.
  Future<bool> leaveFormat(String slot) async {
    final p = plan;
    if (p == null || !leavesFormat(slot)) return false;
    _explicitIntent = true;
    if (batch?.running == true) {
      final previous = batch!;
      previous.token.cancel();
      p.switchSource();
      final revision = p.revision;
      await previous.completion;
      if (!await _accepts(p, revision)) return false;
    }
    if (p.cancelled) p.switchSource();
    final next = _insteadOfFormat(slot, _prepared(slot));
    // The batch that was running may just have done it.
    if (next == null) return selectedMedia.containsKey(slot);
    p.target = slot;
    error = '';
    preparationStarted = DateTime.now();
    await _persist();
    await _run([slot], candidates: {slot: next});
    return identical(plan, p) && p.inputs[slot] == next.file && selectedMedia.containsKey(slot);
  }

  /// The share answered "not found" when its folder was opened.
  Future<void> noteGoneShare(String shareId) async {
    service.deadShares.markDead(shareId);
    unawaited(service.deadShares.flush());
    _settleVariety();
    catalogueRevision++;
    notifyListeners();
    await _persist();
  }

  Future<void> restore() =>
      _restoring ??= _restoreAccount().whenComplete(() => _restoring = null);
  Future<void> _restoreAccount() async {
    final account = await service.quark.workspaceAccount();
    if (_loaded && _account == account) {
      if (account != null) await _mergeFamily(account);
      if (_seedPrecheckFailures()) await _persist();
      return;
    }
    if (plan != null && plan!.account == account) return;
    if (_account != account) {
      batch?.token.cancel();
      pageDiscovery.cancel();
      _discovery?.cancel();
      _loaded = false;
      _earlyEpisode=null;_earlySlot=null;_earlyIntent++;_earlyClaim=null;
      plan = null;
      _precheckRecovery.clear();
      choices.clear();
      files.clear();
      selectedMedia.clear();
      _familyPrepared.clear();
      _familyOutputs.clear();
      _localBeforeFamily.clear();
      preparedCandidates.clear();upgradeStates.clear();preparationStarted=null;_publication=null;
      _published.clear();
      sourceStates.clear();
      checked = null;
      discoveryComplete = false;
    }
    _account = account;
    if (account == null) {
      notifyListeners();
      return;
    }

    final data = await service.discoveryStorage.readCritical(key);
    if (data == null) {
      _loaded = true;
      await _mergeFamily(account);
      return;
    }
    final p = data['plan'] == null ? null : SmartPreparationPlan.fromJson(data['plan']);
    if ((p?.account ?? data['account']) != account ||
        account != await service.quark.workspaceAccount()) return;
    plan = p;
    if(p!=null){
      final checkpoint=await service.discoveryStorage.readCritical(_watchKey);
      if(checkpoint!=null && checkpoint['plan']==p.id && checkpoint['revision']==p.revision){
        final newer=SmartWatch.restore(checkpoint['watch']);
        if(newer.activeMs>=p.watch.activeMs)p.watch=newer;
      }
    }
    _durable=true;
    _loaded = true;
    preparationStarted=DateTime.tryParse(data['preparationStarted']??'');
    for (final e in (data['precheckRecovery'] as Map? ?? {}).entries) {
      _precheckRecovery[e.key as String] = PrecheckRecovery.fromJson(e.value as Map);
    }
    upgradeStates.addAll(Map<String,String>.from(data['upgradeStates']??{}));
    for(final e in (data['preparedCandidates'] as Map? ?? {}).entries)preparedCandidates[e.key]=SmartCandidate.fromJson(e.value);
    for (final row in data['files'] as List) {
      final f = deserializeSerialFile(
          row, const ShareCandidate(shareId: 'owned', name: '准备结果'));
      files[f.identity.id] = f;
    }
    var restoredCandidates = [...(data['candidates'] as List),...(data['quarantinedCandidates'] as List? ?? [])].map((e){final row=Map<String,dynamic>.from(e);if(target.contentType=='variety')row['slot']=VarietyEpisode.parse(files[row['file']]?.name??row['label'].toString().split('/').last, title: target.title).key;return SmartCandidate.fromJson(row);}).toList();
    if (target.contentType=='tv') restoredCandidates = withoutEpisodeZeroClips(restoredCandidates);
    _judgeSources([...restoredCandidates, ...preparedCandidates.values]);
    quarantined = target.contentType=='tv' ? episodeAnomalies(restoredCandidates) : {};
    quarantinedCandidates=restoredCandidates.where((c)=>quarantined.containsKey(c.slot)).toList();
    choices = SmartSelector.select(restoredCandidates.where((c)=>!quarantined.containsKey(c.slot)&&!_foreignSource(c)),excludedSources:p?.excludedSources??{});
    for (final e in Map<String, String>.from(data['chosen'] ?? {}).entries) {
      final old = choices[e.key];
      if (old == null) continue;
      final selected = [old.selected, ...old.backups]
          .where((c) => c.file == e.value)
          .firstOrNull;
      if (selected != null && (p?.manualChoices[e.key]==selected.file ||
          (p?.fallbackUsed.contains(e.key)==true && _attemptCount(selected.file)<3 && !_preparedFrom(e.key, selected.file)) ||
          (p?.manualChoices.isEmpty==true && p?.excludedSources.isNotEmpty==true) || !SmartSelector.materialUpgrade(old.selected,selected,
              bands:SmartSelector.volumeBands([old.selected,...old.backups]))))
        choices[e.key] = SmartChoice(
            selected,
            [old.selected, ...old.backups]
                .where((c) => c.file != selected.file)
                .toList(),
            !selected.satisfactory,
            '恢复已保存的主备选择');
    }
    _settleFormats();

    for (final entry in (data['media'] as Map).entries) {
      selectedMedia[entry.key] = deserializeSerialFile(
          entry.value, const ShareCandidate(shareId: 'owned', name: '准备结果'));
    }
    final pending=data['publication'];
    if(p != null && pending is Map && pending['verified']==true && pending['revision']==p.revision) {
      final slot=pending['slot'] as String, input=pending['input'] as String;
      final media=deserializeSerialFile(pending['media'],const ShareCandidate(shareId:'owned',name:'已验证准备结果'));
      final committed=store.load(target.key).any((b)=>b.accountScope==account && b.directoryFid=='smart:${target.key}' &&
        b.preparedSlots[media.identity.id]==slot && b.snapshot.any((r)=>r.available&&r.file.identity.id==media.identity.id));
      if(committed && files.containsKey(input)) {
        selectedMedia[slot]=media;p.inputs[slot]=input;p.media[slot]=media.identity.id;
        preparedCandidates[slot]=SmartCandidate.fromJson(pending['candidate']);upgradeStates[slot]=pending['upgrade']==true?'ready':'prepared';
      }
    }
    _publication=null;
    _dropMixedIn();
    if(target.contentType=='variety'){
      bool foreign(SmartCandidate c)=>ContextQualifier.foreignSceneTitle(target,c.label.split('/').last.split(' ').last);
      for(final key in choices.keys.toList()){final c=choices[key]!;final rest=[c.selected,...c.backups].where((x)=>!foreign(x)).toList();
        if(rest.length==1+c.backups.length)continue;
        if(rest.isEmpty){choices.remove(key);continue;}
        choices[key]=SmartChoice(rest.first,rest.skip(1).toList(),!rest.first.satisfactory,c.reason);}
    }
    _settleVariety();
    if(p != null && target.contentType=='variety'){
      final remapped=<String,ShareFile>{},inputs=<String,String>{};
      for(final e in selectedMedia.entries){final input=p.inputs[e.key];final original=input==null?null:files[input];if(original==null)continue;
        // An earlier build could prepare another show's episode from a mislabelled share.
        if(ContextQualifier.foreignSceneTitle(target,original.name))continue;
        final slot=VarietyEpisode.parse(original.name, title: target.title).key;remapped[slot]=e.value;inputs[slot]=input!;
      }
      final oldTargetInput=p.inputs[p.target];
      if(oldTargetInput!=null&&files[oldTargetInput]!=null)p.target=VarietyEpisode.parse(files[oldTargetInput]!.name, title: target.title).key;
      selectedMedia..clear()..addAll(remapped);p.inputs..clear()..addAll(inputs);p.media..clear()..addAll({for(final e in remapped.entries)e.key:e.value.identity.id});
    }
    for(final slot in selectedMedia.keys){final c=_prepared(slot);if(c!=null)preparedCandidates[slot]=c;}
    for(final e in choices.entries){
      if (p != null && selectedMedia.containsKey(e.key) && _automaticCandidate(e.key) != null) upgradeStates[e.key]='pending';
    }
    _published.addAll(selectedMedia.keys);
    discoveryComplete = data['discoveryComplete'] == true;
    sourceStates.addAll(Map<String, String>.from(data['sourceStates'] ?? {}));
    checked = DateTime.tryParse(data['checked'] ?? '');
    await _mergeFamily(account);
    if (_seedPrecheckFailures()) await _persist();
    phase = p == null ? '已恢复节目目录缓存' : selectedMedia.containsKey(p.target) ? '下一集已准备' : '准备状态已恢复';
    catalogueRevision++;
    notifyListeners();
    if (p != null && !p.cancelled && target.contentType!='variety')
      _schedule(p.watch.confirmed
          ? _missing()
          : sampleReady
              ? []
              : [p.target]);
  }

  Future<void> discover({Object? owner,int? prepareEpisode,String? prepareSlot}) async {
    await restore();
    if(prepareEpisode!=null || prepareSlot!=null){
      _explicitIntent=true;_earlyEpisode=prepareEpisode;_earlySlot=prepareSlot;
      _earlyIntent++;_earlyClaim=null;
    }
    // A run already searching in the background has published its list: a
    // second caller (继续探查资源) waits for the whole run.
    final ready = Completer<void>();
    if (!discovering) _readyWaiters.add(ready);
    try { await Future.any([pageDiscovery.run(_discover, owner: owner), ready.future]); }
    finally { _readyWaiters.remove(ready); notifyListeners(); service.scheduleSmartTrim(); }
  }

  ContentItem? _metadata;
  /// TMDB season count of a whole-series entry, 0 when unknown.
  int get totalSeasons =>
      int.tryParse((_metadata ?? target).popularity['tmdbSeasons'] ?? '') ?? 0;
  /// A whole-series entry (TMDB says several seasons, no 第N季 in the title,
  /// no season picked) keeps every season; the picker groups them. A Douban
  /// entry is one season, so other seasons there stay rejected.
  bool get _allSeasons =>
      target.contentType == 'tv' &&
      titleSeason == null &&
      focusSeason == null &&
      (totalSeasons > 1 ||
          // TMDB lists a show once for all seasons; Douban lists each season.
          totalSeasons == 0 &&
              (_metadata ?? target).providerIds['tmdb'] != null &&
              (_metadata ?? target).providerIds['douban'] == null);
  /// Season folders worth reading, or null for all of them.
  int? get _wantedSeason => titleSeason ??
      (target.contentType == 'tv' ? focusSeason ?? (_allSeasons ? null : 1) : null);
  /// Detail metadata from the page (Douban/TMDB completion text). The cached
  /// service may have been created from an older, less detailed item.
  void noteMetadata(ContentItem item) {
    if (item.key == target.key) _metadata = item.fillMissing(_metadata ?? target);
  }

  /// Why automatic discovery is skipped for this series, or null. Manual
  /// discovery never consults this. See [serialProbeSkip].
  String? get autoProbeSkip {
    if (target.contentType != 'tv' || choices.isEmpty) return null;
    final season = serialSlotSeason(target.title, choices.keys);
    final completion = serialCompletion(_metadata ?? target, choices, season);
    if (completion.finished != true) return null;
    int? resume;
    try {
      final last = service.watch.serialProgram(store.profile, target.key)?.lastEpisodeKey;
      resume = serialResumeEpisode(lastEpisodeKey: last,
          lastWatched: last != null && service.watch.serialKeyWatched(last), season: season);
    } catch (_) {
      resume = null; // Unreadable progress: treat every episode as still ahead.
    }
    return serialProbeSkip(completion: completion, choices: choices, season: season, resumeEpisode: resume);
  }

  bool get discoveryDue => autoProbeSkip == null && _scheduledDiscoveryDue;
  bool get _scheduledDiscoveryDue => (!discovering && target.contentType == 'tv' &&
    plan?.cancelled == false && _precheckRecovery.values.any((r) =>
      r.state != 'recovered' && r.state != 'receipt_required' && !_now().isBefore(r.nextCheck))) ||
    SmartRefresh.due(now: DateTime.now(), checked: checked,
    running: discovering, complete: satisfiedComplete, satisfied: satisfiedComplete,
    serial: target.contentType != 'movie', missing: choices.isEmpty,
    upgrade: choices.values.any((c) => c.awaitingUpgrade), incomplete: !discoveryComplete);

  Future<void> discoverIfDue(Object owner, {bool requirePlan=false}) async {
    await restore();
    if ((!requirePlan || plan!=null) && discoveryDue) await discover(owner: owner);
  }

  Future<void> _considerEarly(ShareFile file,String label,List<ShareFile> siblings,
      bool complete,Cancellation token) async {
    if(target.contentType!='tv' || (_earlyEpisode==null && _earlySlot==null) ||
       _earlyClaim==_earlyIntent || _earlyWork!=null || batch?.running==true)return;
    token.check();
    final season=titleSeason??1;
    final zip=file.name.toLowerCase().endsWith('.zip');
    final loc=EpisodicParser.parse(file,kind:'tv',verifiedVideo:file.isVideo||zip,
      showConfirmed:true,confirmedSeason:season,siblings:siblings);
    if(loc.season!=null && loc.season!=season)return;
    final slot=smartEpisodeSlot(loc,'tv');
    if(slot==null || (_earlySlot!=null?slot!=_earlySlot:loc.episodes.single!=_earlyEpisode) || selectedMedia.containsKey(slot))return;
    if(quarantined.containsKey(slot))return;
    final claims=RegExp(r'(?:更新至?|更至|更)\s*(\d{1,3})集').allMatches(label).map((m)=>int.parse(m[1]!)).toList();
    // A contradictory disconnected tail waits for the full multi-source anomaly check.
    // This is early-admission only, never an episode cap on full discovery.
    if(claims.isNotEmpty && loc.episodes.single>claims.reduce((a,b)=>a>b?a:b)+1)return;
    final c=SmartCandidate(source:'${file.share.shareId}:${file.parentId}',file:file.identity.id,
      slot:slot,label:label,bytes:file.size,width:file.videoWidth,seconds:file.duration.round(),zip:zip,
      complete:complete,state:EvidenceState.verified);
    if(!EarlyDvPreparation.qualifies(c,slot)||_mixedInCopy(c))return;
    final account=await service.quark.workspaceAccount();token.check();
    if(account==null || account!=_account || (plan!=null && plan!.account!=account))return;
    // Discovery inspects several shares at once: re-check the claim after the await.
    if(_earlyClaim==_earlyIntent || _earlyWork!=null)return;
    final intent=_earlyIntent;_earlyClaim=intent;
    _metrics?.mark('early_dv_found',{'target':slot,'bytes':c.bytes,'packaging':zip?'zip':'video'});
    files[c.file]=file;
    final previous=choices[slot];
    choices[slot]=SmartChoice(c,[if(previous!=null)previous.selected,...?previous?.backups].where((v)=>v.file!=c.file).toList(),!c.satisfactory,'合格DV目标提前准备，完整排序继续');
    catalogueRevision++;
    plan??=SmartPreparationPlan(id:'${target.key}:${DateTime.now().microsecondsSinceEpoch}',account:account,content:target.key,target:slot);
    final p=plan!;if(p.cancelled)return;
    p.target=slot;_earlyPlan=p;_earlyRevision=p.revision;
    preparationStarted??=DateTime.now();
    await _persist();token.check();
    if(intent!=_earlyIntent || !_hasWorkSession)return;
    _metrics?.mark('early_prepare_queued',{'target':slot});
    late final Future<void> work;
    work=PlaybackPriority.shared.essential(()=>_run([slot],candidates:{slot:c})).catchError((Object e){
      error=e is PlaybackFailure?e.message:'提前准备暂未完成，完整探查继续';notifyListeners();
    }).whenComplete((){if(identical(_earlyWork,work))_earlyWork=null;service.scheduleSmartTrim();});
    _earlyWork=work;
  }

  bool _seedPrecheckFailures() {
    final p = plan;
    if (p == null || target.contentType != 'tv') return false;
    final before = _precheckRecovery.length;
    for (final e in choices.entries) {
      final knownNetworkFailure = p.tasks[e.key] == 'ARCHIVE_PRECHECK_NETWORK';
      final legacyFallback = p.fallbackUsed.contains(e.key) &&
          const ['COMPLETED', 'RECOVERED'].contains(p.tasks[e.key]);
      if (!knownNetworkFailure && !legacyFallback) continue;
      for (final c in [e.value.selected, ...e.value.backups]) {
        if (c.zip && c.usable && _attemptCount(c.file) >= 3) {
          _precheckRecovery.putIfAbsent(c.file, () {
            final record = PrecheckRecovery(_now());
            if (knownNetworkFailure) { record.failed(_now()); }
            else {
              // The slot's old error was overwritten by fallback success.
              // Keep its cause unknown; only fresh proof can restore eligibility.
              record.state = 'legacy_exhausted';
              record.defer(_now());
            }
            return record;
          });
        }
      }
    }
    return _precheckRecovery.length != before;
  }

  @protected
  Future<void> verifyArchiveAvailability(ShareFile file, Cancellation token) async {
    final media = await service.quark.resolveManualFile(file, token);
    if (await service.mediaReadiness.container(media, token) != 'ZIP') {
      throw const PlaybackFailure('ARCHIVE_IDENTITY_WEAK');
    }
  }

  Future<bool?> _hasArchiveReceipt(ShareFile file, String account) async {
    try {
      final key = SerialArchiveAttempts.sourceKey(account, file);
      final ledger = await service.discoveryStorage.readCritical(key);
      final legacyKey = 'archive-rescue:v1:${file.share.shareId}:${file.id}';
      final legacy = await service.discoveryStorage.readCritical(legacyKey);
      final guard = await service.discoveryStorage.readCritical('serial-archive:guard:v2:$account');
      final active = await service.discoveryStorage.readCritical('archive-rescue:active');
      final registry = await service.discoveryStorage.readCritical('${QuarkWorkspace.registryKey}:$account');
      final referenced = (registry?['jobs'] as Map? ?? {}).values.whereType<Map>().any((job) =>
          job['journalKey'] == legacyKey || '${job['journalKey']}'.startsWith('$key:'));
      return ledger?.isNotEmpty == true || legacy?.isNotEmpty == true || referenced ||
          guard?['pausedBy'] == key || active?['key'] == legacyKey;
    } catch (_) {
      return null; // Unreadable ownership evidence is never permission to renew.
    }
  }

  Future<void> _refreshPrecheckAvailability(Cancellation token) async {
    final p = plan;
    if (target.contentType != 'tv' || p == null || p.cancelled || batch?.running == true) return;
    final revision = p.revision;
    final due = _precheckRecovery.entries.where((e) =>
        e.value.state != 'recovered' && e.value.state != 'receipt_required' &&
        !_now().isBefore(e.value.nextCheck)).take(2).toList();
    for (var i = 0; i < due.length; i++) {
      token.check();
      final entry = due[i], file = files[due[i].key];
      if (file == null || !file.name.toLowerCase().endsWith('.zip')) continue;
      if (!await _accepts(p, revision)) return;
      final record = entry.value;
      final receipt = await _hasArchiveReceipt(file, p.account);
      if (receipt != false) {
        if (receipt == true) { record.state = 'receipt_required'; }
        else { record.checked(_now(), healthy: false, total: p.attempts[entry.key] ?? 0); }
        await _persist();
        continue;
      }
      final total = p.attempts[entry.key] ?? 0;
      record.nextCheck = _now().add(const Duration(minutes: 5));
      await _persist(); // Reserve the check before IO so a restart cannot spin.
      _setDiscoveryStatus('正在只读复查暂不可用资源 ${i + 1}/${due.length}');
      final child = Cancellation();
      void abort() => child.cancel();
      token.attach(abort);
      var healthy = false;
      try {
        await PlaybackPriority.shared.inBackground(() =>
          PlaybackPriority.shared.readOnly(child, () => verifyArchiveAvailability(file, child)
            .timeout(const Duration(seconds: 20), onTimeout: () {
              child.cancel();
              throw const PlaybackFailure('NETWORK_TIMEOUT');
            })));
        healthy = true;
      } catch (_) {
        token.check();
      } finally {
        token.detach(abort);
        child.cancel();
      }
      token.check();
      if (!await _accepts(p, revision) || batch?.running == true ||
          total != (p.attempts[entry.key] ?? 0)) return;
      final latestReceipt = healthy ? await _hasArchiveReceipt(file, p.account) : false;
      if (latestReceipt == true) {
        record.state = 'receipt_required';
      } else {
        record.checked(_now(), healthy: healthy && latestReceipt == false, total: total);
      }
      await _persist();
    }
  }

  Future<void> _discover(Cancellation t) async {
    final metrics=PreparationMetrics('${store.profile}:${target.key}');_metrics=metrics;
    metrics.mark('discovery_start',{'cachedCandidates':choices.length});
    discoveryFailure = null;
    _discoveryPartial = true;
    discoveryStatus = '正在复查已知资源目录';
    if(batch?.running!=true)phase = '探查新资源中';
    error = '';
    notifyListeners();
    _discovery = t;
    final priorIncomplete = !discoveryComplete;
    try {
      t.check();
      final initialPlan = plan, revision = plan?.revision;
      final initialIntent=_earlyIntent;
      final account = await service.quark.workspaceAccount();
      t.check();
      _seedPrecheckFailures();
      sourceStates.clear();
      discoveryComplete = true;
      final scanClock = DiscoveryClock();
      var precheckTime = Duration.zero;
      final evidence = <({ShareFile file, String label, bool complete})>[];
      final knownSources =
          choices.values.map((c) => c.selected.source.split(':').first).toSet();
      var directoryBudget = 96;
      var knownNew = false, knownFailed = false;
      final knownDirectories = <String, ShareFile>{};
      for (final choice in choices.values) {
        final f = files[choice.selected.file];
        if (f != null) knownDirectories[choice.selected.source] = f;
      }
      metrics.mark('known_directories_start',{'count':knownDirectories.length});
      var knownRead = 0;
      final knownToRead = knownDirectories.values.take(12).toList();
      for (final context in knownToRead) {
        _setDiscoveryStatus('正在复查已知资源目录 ${++knownRead}/${knownToRead.length}');
        t.check();
        directoryBudget--;
        try {
          final path = context.path.contains('/')
              ? context.path.substring(0, context.path.lastIndexOf('/'))
              : context.share.name;
          final listing = await service.quark.listSerialDirectory(
              context.share, context.parentId, path, t,
              maxPages: 4);
          t.check();
          if (!listing.complete) discoveryComplete = false;
          if (listing.complete && !listing.files.any((f) => f.id == context.id))
            knownFailed = true;
          metrics.mark('known_directory_end',{'files':listing.files.length,'complete':listing.complete,'pages':listing.pages==0?null:listing.pages});
          for (final f in listing.files.where((f) =>
              !f.directory &&
              (f.isVideo || f.name.toLowerCase().endsWith('.zip')))) {
            if (!files.containsKey(f.identity.id)) knownNew = true;
            files[f.identity.id] = f;
            await _considerEarly(f,'$path ${f.name}',listing.files,listing.complete,t);
            evidence.add((
              file: f,
              label: '$path ${f.name}',
              complete: listing.complete
            ));
          }
        } catch (_) {
          t.check();
          knownFailed = true;
          discoveryComplete = false;
        }
      }
      metrics.mark('known_directories_end');
      // Publish trusted known-directory evidence before slower cross-source work.
      // Use the same parser/anomaly/ranking path and the existing journaled queue.
      if (target.contentType == 'tv' && evidence.isNotEmpty) {
        final currentAccount = await service.quark.workspaceAccount();
        t.check();
        final samePlan = identical(plan, initialPlan) && plan?.revision == revision;
        final createdEarly = initialPlan == null && identical(plan, _earlyPlan) &&
            plan?.revision == _earlyRevision && _earlyIntent == initialIntent;
        if ((!samePlan && !createdEarly) || currentAccount != account) return;
        _mergeDiscoveryEvidence(evidence, preserveExisting: true, metrics: metrics);
        await _persist();
        t.check();
        _setDiscoveryStatus('已核验 ${choices.length} 集，继续探查其他来源');
        if (plan?.watch.confirmed == true && plan?.cancelled == false &&
            batch?.running != true) _schedule(_missing());
      }
      if (batch?.running != true && (plan == null || _missing().isEmpty)) {
        final beforePrecheck = scanClock.elapsed;
        await _refreshPrecheckAvailability(t);
        precheckTime += scanClock.elapsed - beforePrecheck;
        if (plan?.watch.confirmed == true && plan?.cancelled == false &&
            batch?.running != true) _schedule(_missing());
      }
      // Check original sources before any full search. Missing/upgradable evidence
      // still warrants the shared cross-source discovery path.
      final needsSearch = priorIncomplete ||
          !satisfiedComplete ||
          !discoveryComplete ||
          knownNew ||
          knownFailed ||
          _forceSearch ||
          choices.values.any((c) => c.awaitingUpgrade);
      var completedSources = 0;
      final sourceCount = service.manualResourceSearch.providers.length;
      _setDiscoveryStatus(needsSearch ? '正在搜索其他来源 0/$sourceCount' : '正在整理已知来源结果');
      // Shares are inspected while slower sources are still answering, by a
      // few workers at once (the Quark transport pool still caps sockets).
      final rows = <SearchResource>[];
      final pendingRows = <SearchResource>[];
      final queued = <String>{};
      final dead = service.deadShares;
      var skippedDead = 0, newlyDead = 0;
      var sourcesDone = false, stop = false, earlyStopped = false;
      Completer<void>? wake, drained;
      var inspecting = 0;
      void poke() {
        final w = wake;
        wake = null;
        if (w != null && !w.isCompleted) w.complete();
      }
      int compareRows(SearchResource a, SearchResource b) {
        final known = (knownSources.contains(b.candidate.shareId) ? 1 : 0) -
            (knownSources.contains(a.candidate.shareId) ? 1 : 0);
        if (known != 0) return known;
        // DV > HDR > other 4K/high bitrate > plain; then complete seasons.
        int tier(String t) => QualityPreference.dolbyVision && _dvHint.hasMatch(t) ? 3 : _hdrHint.hasMatch(t) ? 2
            : _qualityHint.hasMatch(t) ? 1 : 0;
        final q = tier(b.title).compareTo(tier(a.title));
        if (q != 0) return q;
        return (_completeHint.hasMatch(b.title) ? 1 : 0)
            .compareTo(_completeHint.hasMatch(a.title) ? 1 : 0);
      }
      var matchedRows = 0;
      String? baseTitle;
      void enqueue(List<SearchResource> found) {
        var added = false;
        for (final row in found) {
          final id = row.candidate.shareId;
          if (!queued.add(id)) continue;
          rows.add(row);
          if (dead.isDead(id)) {
            skippedDead++;
            continue;
          }
          if (![target.title, ...target.trustedAliases, if (baseTitle != null) baseTitle]
              .any((t) => ContextQualifier.titleMatch(t, row.title))) continue;
          final years = ContextQualifier.years(row.title);
          if (years.isNotEmpty && !years.contains(int.tryParse(target.year)))
            continue;
          pendingRows.add(row);
          matchedRows++;
          added = true;
        }
        if (added) {
          // Stable: equal rows keep source arrival order.
          final ordered = [for (var i = 0; i < pendingRows.length; i++) (i, pendingRows[i])]
            ..sort((x, y) {
              final c = compareRows(x.$2, y.$2);
              return c != 0 ? c : x.$1.compareTo(y.$1);
            });
          pendingRows
            ..clear()
            ..addAll(ordered.map((e) => e.$2));
          poke();
        }
      }
      // Early finish for a finished series: every episode has two satisfactory
      // (4K high-bitrate / HDR / DV) copies from different shares.
      final season = target.contentType == 'tv'
          ? serialSlotSeason(target.title, choices.keys)
          : 1;
      final completion = target.contentType == 'tv'
          ? serialCompletion(_metadata ?? target, choices, season)
          : SerialCompletion.unknown;
      final expected = completion.finished == true ? completion.total : null;
      final goodShares = <String, Set<String>>{};
      // Early list: the best copy seen per episode (tier 3 DV, 2 HDR, 1 other
      // acceptable 4K, 0 anything else verified) and the last episode in each
      // share. Whole-series entries and variety keep the full scan.
      final readySeason = _wantedSeason, readyAllSeasons = _allSeasons;
      final readyEnabled = target.contentType == 'tv' && (readySeason != null || readyAllSeasons);
      final bestTier = <int, int>{}; // season * 1000 + episode
      final shareLast = <String, int>{}; // 'share:season'
      final shareTier = <String, int>{}; // best tier per share
      var hintedMisses = 0; // shares hinting 4K/HDR/DV that had none
      var readyPublished = false;
      final discoveryClock = Stopwatch()..start();
      int candidateTier(SmartCandidate c) =>
          !c.satisfactory ? 0 : c.dv ? 3 : c.hdr ? 2 : 1;
      void noteReady(ShareFile f, String label, List<ShareFile> siblings) {
        if (!readyEnabled) return;
        final zip = f.name.toLowerCase().endsWith('.zip');
        final loc = EpisodicParser.parse(f, kind: 'tv', verifiedVideo: f.isVideo || zip,
            showConfirmed: true, confirmedSeason: readySeason ?? 1, siblings: siblings);
        final s = loc.season ?? readySeason ?? 1;
        if (readySeason != null && s != readySeason) return;
        if (loc.episodes.length != 1) return;
        if (ContextQualifier.extras.hasMatch(label)) return;
        final n = loc.episodes.single;
        if (n < 1 || n > 300) return;
        final c = SmartCandidate(source: '${f.share.shareId}:${f.parentId}', file: f.identity.id,
            slot: '$s:$n', label: label, bytes: f.size, width: f.videoWidth,
            seconds: f.duration.round(), zip: zip, complete: true,
            state: EvidenceState.verified);
        if (!c.usable) return;
        final tier = candidateTier(c);
        final key = s * 1000 + n;
        if ((bestTier[key] ?? -1) < tier) bestTier[key] = tier;
        if ((shareTier[f.share.shareId] ?? -1) < tier) shareTier[f.share.shareId] = tier;
        final id = '${f.share.shareId}:$s';
        if ((shareLast[id] ?? 0) < n) shareLast[id] = n;
      }
      void noteGood(ShareFile f, String label, List<ShareFile> siblings) {
        final zip = f.name.toLowerCase().endsWith('.zip');
        final loc = EpisodicParser.parse(f, kind: 'tv', verifiedVideo: f.isVideo || zip,
            showConfirmed: true, confirmedSeason: season, siblings: siblings);
        if (loc.season != null && loc.season != season) return;
        final slot = smartEpisodeSlot(loc, 'tv');
        if (slot == null) return;
        final c = SmartCandidate(source: '${f.share.shareId}:${f.parentId}', file: f.identity.id,
            slot: slot, label: label, bytes: f.size, width: f.videoWidth,
            seconds: f.duration.round(), zip: zip, complete: true,
            state: EvidenceState.verified);
        if (c.satisfactory) goodShares.putIfAbsent(slot, () => {}).add(f.share.shareId);
      }
      // Diminishing returns (airing shows, variety, unknown totals): stop once
      // a dozen further shares added no new episode and no second copy of
      // one. The picker still offers 继续探查资源 for a deeper search.
      var inspectedShares = 0, readDirectories = 0;
      var lastChange = 0, lastSignature = -1;
      bool settled() {
        final signature = choices.length * 1000 +
            goodShares.values.where((s) => s.length >= 2).length;
        if (signature != lastSignature) {
          lastSignature = signature;
          lastChange = inspectedShares;
          return false;
        }
        return choices.isNotEmpty &&
            inspectedShares >= 15 &&
            inspectedShares - lastChange >= 12;
      }
      bool enoughFound() {
        final n = expected;
        if (n == null || n < 1 || n > 500) return settled();
        for (var i = 1; i <= n; i++) {
          if ((goodShares['$season:$i']?.length ?? 0) < 2) return false;
        }
        return true;
      }
      int rowTier(SearchResource row) => QualityPreference.dolbyVision && _dvHint.hasMatch(row.title) ? 3
          : _hdrHint.hasMatch(row.title) ? 2 : _qualityHint.hasMatch(row.title) ? 1 : 0;
      // The list may open before the scan ends when every episode up to the
      // latest one has a copy, the latest episode is agreed by two shares (or
      // matches the known total), and quality cannot plausibly improve:
      // - every episode acceptable 4K and no queued share hints at a better
      //   tier, or after 10 s every episode acceptable 4K;
      // - after 12 s, when no queued share hints at 4K/HDR/DV or eight hinted
      //   shares already turned out lower.
      // The run continues; later finds join as backups or upgrades.
      bool readyNow() {
        if (!readyEnabled || readyPublished || bestTier.isEmpty) return false;
        // Every season found: episodes 1..latest all present, and the latest
        // agreed by two shares (or the known total of a one-season show).
        final latest = <int, int>{};
        for (final k in bestTier.keys) {
          final s = k ~/ 1000, n = k % 1000;
          if ((latest[s] ?? 0) < n) latest[s] = n;
        }
        for (final e in latest.entries) {
          for (var i = 1; i <= e.value; i++) {
            if (!bestTier.containsKey(e.key * 1000 + i)) return false;
          }
          final total = readyAllSeasons ? null : expected;
          final agreed = total != null ? e.value >= total
              : shareLast.entries.where((x) => x.key.endsWith(':${e.key}') && x.value == e.value).length >= 2;
          if (!agreed) return false;
        }
        final worst = bestTier.values.reduce((a, b) => a < b ? a : b);
        final pendingBest = pendingRows.isEmpty ? 0
            : pendingRows.map(rowTier).reduce((a, b) => a > b ? a : b);
        final ms = discoveryClock.elapsedMilliseconds;
        if (worst >= 1) return worst >= pendingBest || ms >= 10000;
        // No 4K copy for some episode: titles often claim 4K. After 12 s and
        // eight such claims that turned out lower, stop waiting for one.
        return ms >= 12000 && (pendingBest == 0 || hintedMisses >= 8);
      }
      bool outOfBudget() =>
          directoryBudget <= 0 ||
          scanClock.elapsed - precheckTime >= const Duration(minutes: 2);
      final wantedSeason = _wantedSeason;
      Future<void> inspect(SearchResource row) async {
        final pending = <({String fid, String path, int depth})>[
          (fid: '0', path: row.title, depth: 0)
        ];
        var shareReads = 0;
        while (pending.isNotEmpty && !stop && !outOfBudget()) {
          if (shareReads++ >= _perShareDirectories) {
            discoveryComplete = false;
            break;
          }
          final item = pending.removeAt(0);
          t.check();
          directoryBudget--;
          try {
            _setDiscoveryStatus('核查其他来源目录 · 候选 $inspectedShares/${rows.length} · 已读 $readDirectories 个目录 · 已核验 ${choices.length} 集');
            final listing = await service.quark.listSerialDirectory(
                row.candidate, item.fid, item.path, t,
                maxPages: 4);
            t.check();
            if (item.depth == 0) service.sourceHealth.recordShare(row.providerId, live: true);
            if (!listing.complete) discoveryComplete = false;
            readDirectories++;
            metrics.mark('directory_read',{'files':listing.files.length,'complete':listing.complete,'pages':listing.pages==0?null:listing.pages});
            // Season folders: only the wanted season, or newest first for a
            // whole-series entry so the per-share cap keeps recent seasons.
            final seasonDirs = <({ShareFile f, int season})>[];
            for (final f in listing.files) {
              if (f.directory) {
                final season = folderSeason(f.name);
                if (season != null) {
                  if (wantedSeason == null || season == wantedSeason)
                    seasonDirs.add((f: f, season: season));
                  continue;
                }
                if (item.depth < 3) {
                  pending.add((
                    fid: f.id,
                    path: '${item.path}/${f.name}',
                    depth: item.depth + 1
                  ));
                } else {
                  discoveryComplete = false;
                }
                continue;
              }
            }
            seasonDirs.sort((a, b) => b.season.compareTo(a.season));
            if (seasonDirs.isNotEmpty && item.depth >= 3) {
              discoveryComplete = false;
            } else {
              pending.insertAll(0, [
                for (final d in seasonDirs)
                  (fid: d.f.id, path: '${item.path}/${d.f.name}', depth: item.depth + 1)
              ]);
            }
            for (final f in listing.files) {
              if (f.directory) continue;
              final zip = f.name.toLowerCase().endsWith('.zip');
              if (!zip && !f.isVideo) continue;
              files[f.identity.id] = f;
              await _considerEarly(f,'${item.path} ${f.name}',listing.files,listing.complete,t);
              if (listing.complete) {
                noteGood(f, '${item.path} ${f.name}', listing.files);
                noteReady(f, '${item.path} ${f.name}', listing.files);
              }
              evidence.add((
                file: f,
                label: '${item.path} ${f.name}',
                complete: listing.complete
              ));
            }
          } catch (e) {
            t.check();
            if (e is PlaybackFailure && e.kind == 'SHARE_NOT_FOUND' && item.depth == 0) {
              // The share itself is gone: definitive, not a partial result.
              // It read no directory, so it must not use up the limit: with 82
              // dead links in front, 43 shares were never opened. Time still caps it.
              directoryBudget++;
              dead.markDead(row.candidate.shareId);
              service.sourceHealth.recordShare(row.providerId, live: false);
              newlyDead++;
              return;
            }
            sourceStates[row.providerId] = 'directory_temporary';
            discoveryComplete = false;
          }
        }
        if (pending.isNotEmpty) discoveryComplete = false;
      }
      Future<void> publishReady() async {
        readyPublished = true;
        final currentAccount = await service.quark.workspaceAccount();
        t.check();
        final samePlan = identical(plan, initialPlan) && plan?.revision == revision;
        final createdEarly = initialPlan == null && identical(plan, _earlyPlan) &&
            plan?.revision == _earlyRevision && _earlyIntent == initialIntent;
        if ((!samePlan && !createdEarly) || currentAccount != account) return;
        _mergeDiscoveryEvidence(List.of(evidence), preserveExisting: true, metrics: metrics);
        metrics.mark('early_ready', {'inspected': inspectedShares, 'episodes': bestTier.length,
          'worstTier': bestTier.values.reduce((a, b) => a < b ? a : b), 'waiting': pendingRows.length});
        _earlyListAccount = account;
        await _persist();
        t.check();
        _setDiscoveryStatus('已核验 ${choices.length} 集，后台继续寻找备用和更高画质');
        _releaseReadyWaiters();
        notifyListeners();
      }
      Future<void> worker() async {
        while (true) {
          t.check();
          if (stop) return;
          if (pendingRows.isEmpty) {
            if (sourcesDone) return;
            await (wake ??= Completer<void>()).future;
            continue;
          }
          if (outOfBudget()) {
            discoveryComplete = false;
            stop = true;
            poke();
            return;
          }
          final row = pendingRows.removeAt(0);
          inspectedShares++;
          inspecting++;
          try {
            await inspect(row);
          } finally {
            if (--inspecting == 0) drained?.complete();
            if (inspecting == 0) drained = null;
          }
          if (rowTier(row) >= 1 && (shareTier[row.candidate.shareId] ?? -1) < 1) hintedMisses++;
          if (readyEnabled && !readyPublished) {
            final worst = bestTier.isEmpty ? -1 : bestTier.values.reduce((a, b) => a < b ? a : b);
            metrics.mark('progress', {'inspected': inspectedShares, 'episodes': bestTier.length,
              'worstTier': worst, 'dv': bestTier.values.where((v) => v == 3).length,
              'hdr': bestTier.values.where((v) => v == 2).length});
          }
          if (!stop && readyNow()) await publishReady();
          if (!stop && enoughFound()) {
            earlyStopped = true;
            stop = true;
            poke();
          }
        }
      }
      final workers = [
        for (var i = 0; i < _discoveryWorkers; i++)
          worker().then<Object?>((_) => null, onError: (Object e) => e)
      ];
      var workersEnded = false;
      final ended = Future.wait(workers).then((_) => workersEnded = true);
      Object? searchError;
      StackTrace? searchStack;
      final searchClock = Stopwatch()..start();
      try {
        if (needsSearch) {
          // Douban writes some titles with two spaces, which indexes take literally.
          final searchTitle = target.title.trim().replaceAll(RegExp(r'\s+'), ' ');
          final all = await service.manualResourceSearch.discover(
              SearchQuery(searchTitle,
                  title: searchTitle,
                  year: target.year,
                  mediaType: target.contentType,
                  trustedAliases: target.trustedAliases),
              t,
              onRows: (_, found) => enqueue(found),
              onSource: (id, state) {
                sourceStates[id] = state;
                final health = switch (state) {
                  'discovered' || 'bounded_partial' => 'ok',
                  'empty' => 'empty',
                  _ => 'fail'
                };
                service.sourceHealth.recordSearch(id, health, searchClock.elapsedMilliseconds);
                final result = switch (state) {
                  'discovered' => '找到候选',
                  'empty' => '无结果',
                  'rate_limited' => '请求限流',
                  'bounded_partial' => '返回部分结果',
                  _ => '暂不可用'
                };
                _setDiscoveryStatus('其他来源搜索 ${++completedSources}/$sourceCount · $id：$result');
                metrics.mark('source_end',{'provider':id,'state':state});
              });
          enqueue(all);
          // "骑有此理 第四季": indexes often list the show without the season
          // marker, or as 第4季. Search the base title once when the full
          // title matched almost nothing; merge keeps only the wanted season.
          final base = seasonBaseTitle;
          // Dead shares found by the full title are no find either.
          while (base != null && matchedRows >= 3 && evidence.isEmpty && !stop &&
              (inspecting > 0 || pendingRows.isNotEmpty)) {
            await Future.any<Object?>([(drained ??= Completer<void>()).future, ended]);
            if (workersEnded) break;
          }
          if (base != null && !stop && (matchedRows < 3 || evidence.isEmpty)) {
            baseTitle = base;
            metrics.mark('season_fallback',{'matched':matchedRows});
            _setDiscoveryStatus('按节目名重新搜索：$base');
            final more = await service.manualResourceSearch.discover(
                SearchQuery(base,
                    title: base,
                    year: null,
                    mediaType: target.contentType,
                    trustedAliases: const []),
                t,
                onRows: (_, found) => enqueue(found));
            enqueue(more);
          }
        }
      } catch (e, s) {
        searchError = e;
        searchStack = s;
        stop = true;
      } finally {
        sourcesDone = true;
        poke();
      }
      if (searchError == null) {
        metrics.mark('sources_end',{'shares':rows.length,'deadSkipped':skippedDead});
      }
      final workerErrors = await Future.wait(workers);
      unawaited(dead.flush());
      if (searchError != null) Error.throwWithStackTrace(searchError, searchStack!);
      for (final e in workerErrors) {
        if (e != null) throw e;
      }
      metrics.mark('inspection_end',{'inspected':inspectedShares,'directories':readDirectories,
        'deadSkipped':skippedDead,'newlyDead':newlyDead,'early':earlyStopped,
        'waiting':pendingRows.length});
      // Shares never reached are unknown, not empty.
      if (pendingRows.isNotEmpty && !earlyStopped) discoveryComplete = false;
      t.check();
      final currentAccount = await service.quark.workspaceAccount();
      t.check();
      final samePlan=identical(plan,initialPlan) && plan?.revision==revision;
      final createdEarly=initialPlan==null && identical(plan,_earlyPlan) &&
        plan?.revision==_earlyRevision && _earlyIntent==initialIntent;
      // The user may have started an episode from the early list; that plan
      // is the one this run's results are for.
      final startedFromList = readyPublished && initialPlan == null &&
          _earlyListAccount == account && plan != null && plan!.account == account;
      if ((!samePlan && !createdEarly && !startedFromList) || currentAccount != account) return;
      _setDiscoveryStatus('正在整理全部来源候选');
      _mergeDiscoveryEvidence(evidence, preserveExisting: startedFromList, metrics: metrics);
      discoveryComplete = discoveryComplete &&
          !sourceStates.values.any((s) => [
                'temporary',
                'rate_limited',
                'bounded_partial',
                'directory_temporary'
              ].contains(s));
      checked = DateTime.now();
      _discoveryPartial = false;
      if(batch?.running!=true)phase = choices.isEmpty ? '没有已核实的资源' : '资源方案已选定';
      for (final slot in choices.keys) {
        if (plan != null && selectedMedia.containsKey(slot) && _automaticCandidate(slot) != null) {
          upgradeStates[slot] = 'pending';
        }
      }
      await _persist();
      t.check();
      if (plan?.watch.confirmed == true &&
          plan?.cancelled == false &&
          batch?.running != true) _schedule(_missing());
      _upgradeVarietyNext();
      if (service.manualResourceSearch.providers.isEmpty) {
        // Nothing was searched, so this is not a finished discovery.
        discoveryComplete = false;
        if (choices.isEmpty) {
          discoveryFailure = const PlaybackFailure('NO_SOURCE').message;
          error = discoveryFailure!;
        }
      }
    } catch (e) {
      if (!t.cancelled && identical(_discovery, t)) {
        discoveryFailure = e is PlaybackFailure ? e.message : '资源探查暂未完成，请稍后重试';
        error = discoveryFailure!;
      }
    } finally {
      metrics.finish({'cancelled':t.cancelled,'candidates':choices.values.fold<int>(0,(n,c)=>n+1+c.backups.length),'slots':choices.length,'sources':choices.values.map((c)=>c.selected.source.split(':').first).toSet().length,'providerFamilies':sourceStates.keys.map(SearchProviderChain.upstreamFamily).toSet().length,'dvCandidates':choices.values.expand((c)=>[c.selected,...c.backups]).where((c)=>c.dv).length,'hdrCandidates':choices.values.expand((c)=>[c.selected,...c.backups]).where((c)=>c.hdr&&!c.dv).length,'dv':choices.values.where((c)=>c.selected.dv).length,'hdr':choices.values.where((c)=>c.selected.hdr&&!c.selected.dv).length,'complete':discoveryComplete});
      if(identical(_metrics,metrics))_metrics=null;
      if (identical(_discovery,t)) {
        _discovery = null;
        _discoveryPartial = false;
        if (t.cancelled) discoveryComplete = false;
      }
    }
  }

  void _mergeDiscoveryEvidence(
      List<({ShareFile file, String label, bool complete})> evidence,
      {required bool preserveExisting, required PreparationMetrics metrics}) {
    final candidates = <SmartCandidate>[];
    final namedSeason = titleSeason;
    final desiredSeason =
        namedSeason ?? (target.contentType == 'tv' ? focusSeason ?? 1 : 1);
    final seasonBase = seasonBaseTitle;
    final seasonBaseNumber = seasonBase == null
        ? null
        : RegExp(RegExp.escape(seasonBase) + r'\s*(\d{1,2})(?!\d)');
    // Before, everything but season 1 was dropped, so a whole-series share
    // holding only recent seasons gave nothing.
    final allSeasons = _allSeasons;
    final groups = <String, Map<int, ShareFile>>{},
        siblingProof = <String, List<ShareFile>>{},
        directoryFiles = <String, List<ShareFile>>{};
    String group(ShareFile f) =>
        '${f.share.shareId}:${EpisodicParser.parentSeason(f.path) ?? desiredSeason}';
    for (final row in evidence) {
      final f = row.file;
      directoryFiles
          .putIfAbsent('${f.share.shareId}:${f.parentId}', () => [])
          .add(f);
      final m =
          RegExp(r'^(\d{1,3})\.(?:mp4|mkv|ts|avi|zip)$', caseSensitive: false)
              .firstMatch(f.name);
      if (m != null)
        groups.putIfAbsent(group(f), () => {})[int.parse(m[1]!)] = f;
    }
    // Three actual consecutive siblings prove the existing bare-number rule.
    for (final entry in groups.entries) {
      final numbers = entry.value.keys.toList()..sort();
      for (var i = 0; i + 2 < numbers.length; i++)
        if (numbers[i + 1] == numbers[i] + 1 &&
            numbers[i + 2] == numbers[i] + 2) {
          siblingProof[entry.key] = [
            for (final n in numbers.sublist(i, i + 3)) entry.value[n]!
          ];
          break;
        }
    }
    for (final row in evidence) {
      final f = row.file, zip = f.name.toLowerCase().endsWith('.zip');
      if (target.contentType == 'movie') {
        if (ReleaseSemantics.episode(row.label) ||
            ReleaseSemantics.collection(row.label) ||
            ReleaseSemantics.otherMedia(target, row.label) ||
            ContextQualifier.extras.hasMatch(row.label)) continue;
        final q = ContextQualifier.qualify(target, f,
            directoryFiles['${f.share.shareId}:${f.parentId}'] ?? [f]);
        if (MovieCandidateDisplayPolicy.hardConflict(target, f, q)) continue;
      }
      final loc = EpisodicParser.parse(f,
          kind: target.contentType,
          verifiedVideo: f.isVideo || zip,
          showConfirmed: true,
          confirmedSeason: desiredSeason,
          siblings: siblingProof[group(f)] ?? const []);
      if (loc.season != null && loc.season != desiredSeason && !allSeasons) continue;
      // A share labelled as this programme can hold another show's episodes.
      if (target.contentType == 'variety' &&
          ContextQualifier.foreignSceneTitle(target, f.name)) continue;
      if (target.contentType == 'variety' && namedSeason != null) {
        // Fallback base-title search can return other seasons of the show,
        // labelled "第五季" or the Douban way, "五十公里桃花坞5".
        var declared = folderSeason(row.label);
        if (declared == null && seasonBaseNumber != null) {
          final m = seasonBaseNumber.firstMatch(row.label);
          if (m != null) declared = int.parse(m[1]!);
        }
        if (declared != null && declared != desiredSeason) continue;
      }
      final slot = target.contentType=='variety'?VarietyEpisode.parse(f.name, title: target.title).key:smartEpisodeSlot(loc, target.contentType);
      if (slot == null) continue;
      candidates.add(SmartCandidate(
          source: '${f.share.shareId}:${f.parentId}',
          file: f.identity.id,
          slot: slot,
          label: row.label,
          width: f.videoWidth,
          codec: RegExp(r'hevc|h[ ._-]?265|x265', caseSensitive: false)
                  .hasMatch(row.label)
              ? 'hevc'
              : RegExp(r'avc|h[ ._-]?264|x264', caseSensitive: false)
                      .hasMatch(row.label)
                  ? 'avc'
                  : '',
          bytes: f.size,
          seconds: f.duration.round(),
          zip: zip,
          complete: row.complete,
          state: EvidenceState.verified));
    }
    metrics.mark('candidate_parse_end',{'candidates':candidates.length});
    // A partial refresh cannot erase a pending upgrade or the cached variety programme index.
    if(preserveExisting || target.contentType=='variety' || !discoveryComplete) {
      final fresh=candidates.map((c)=>c.file).toSet();
      candidates.addAll(choices.values.expand((c)=>[c.selected,...c.backups]).where((c)=>!fresh.contains(c.file)));
    }
    if(target.contentType=='tv') {
      final clips=episodeZeroClips(candidates);
      candidates.removeWhere((c)=>clips.contains(c.file));
    }
    _judgeSources([...candidates, ...preparedCandidates.values]);
    candidates.removeWhere(_mixedInCopy);
    _dropMixedIn();
    final priorQuarantined=quarantinedCandidates;
    quarantined=target.contentType=='tv'?episodeAnomalies(candidates,previous:quarantined):{};
    final freshFiles=candidates.map((c)=>c.file).toSet();
    quarantinedCandidates=[...candidates.where((c)=>quarantined.containsKey(c.slot)),...priorQuarantined.where((c)=>quarantined.containsKey(c.slot)&&!freshFiles.contains(c.file))];
    final rankingClock=Stopwatch()..start();
    final recovering = _recoveringSelections;
    // A fresh listing of a file opened before keeps what was measured then.
    final measuredWidth = {for (final c in choices.values.expand((c) => [c.selected, ...c.backups])) if (c.width > 0) c.file: c.width};
    final previous = {for (final e in choices.entries) e.key: e.value.selected.file};
    choices = SmartSelector.select(
        candidates.where((c)=>!quarantined.containsKey(c.slot)&&!_foreignSource(c))
            .map((c) => c.width == 0 && (measuredWidth[c.file] ?? 0) > 0 ? c.withWidth(measuredWidth[c.file]!) : c),
        excludedSources:plan?.excludedSources??{},
        existing: {
          for (final e in choices.entries)
            if (selectedMedia.containsKey(e.key) && !quarantined.containsKey(e.key) && _prepared(e.key)!=null && !_foreignSource(_prepared(e.key)!)) e.key: _prepared(e.key)!
        });
    _restoreRecoveringChoices(recovering);
    for(final pin in plan?.manualChoices.entries??<MapEntry<String,String>>[]){
      final choice=choices[pin.key];if(choice==null)continue;
      final all=[choice.selected,...choice.backups], selected=all.where((c)=>c.file==pin.value).firstOrNull;
      if(selected!=null)choices[pin.key]=SmartChoice(selected,all.where((c)=>c.file!=selected.file).toList(),selected.low,'用户指定来源');
    }
    _settleVariety();
    _settleFormats();
    for (final e in choices.entries) {
      if (previous[e.key] != e.value.selected.file || !selectedMedia.containsKey(e.key)) continue;
      final best = e.value.backups.where((c) => c.resolution > e.value.selected.resolution).length;
      if (best > 0) searchTrace('smartChoiceKept', {'slot': e.key.hashCode, 'reason': e.value.reason.split(';').last.trim(),
          'width': e.value.selected.width, 'higher': best, 'pinned': plan?.manualChoices.containsKey(e.key) == true,
          'fallback': plan?.fallbackUsed.contains(e.key) == true, 'existing': _prepared(e.key)?.width});
    }
    catalogueRevision++;
    metrics.mark('ranking_end' ,{'durationUs':rankingClock.elapsedMicroseconds,'slots':choices.length});
  }

  final Map<Object,bool Function()> _views={};
  bool _explicitIntent=false, _switchingBackup=false;
  bool get _hasWorkSession=>(_views.isEmpty?_explicitIntent:_views.values.any((visible)=>visible()))||selectedMedia.values.any((f)=>service.smartMediaPlaying(f.identity.id))
      // A share episode played before it is saved is still this plan's watching.
      ||directPlays.keys.any(service.smartMediaPlaying);
  void attachView(Object owner,{bool Function()? isVisible}){_views[owner]=isVisible??()=>true;pageDiscovery.attach(owner);if(plan?.watch.confirmed==true&&!plan!.cancelled)scheduleMicrotask(()=>_schedule(_missing()));}
  void detachView(Object owner){pageDiscovery.detach(owner);_views.remove(owner);if(_views.isEmpty){_explicitIntent=false;_earlyEpisode=null;_earlySlot=null;_earlyIntent++;}service.scheduleSmartTrim();}
  Future<void> prepare({String? slot}) async {
    await restore();
    _explicitIntent=true;
    if (batch?.running == true) {
      final p = plan, previous = batch;
      if (p == null ||
          slot == null ||
          slot == p.target ||
          !choices.containsKey(slot)) return;
      previous!.token.cancel();
      p.switchSource(); // New start intent invalidates late callbacks, not durable receipts.
      final revision = p.revision;
      await previous.completion;
      if (!await _accepts(p, revision)) return;
    }
    final account = await service.quark.workspaceAccount();
    _account = account;
    if (account == null) {
      error = '请先登录夸克账号';
      notifyListeners();
      return;
    }
    if (plan != null && plan!.account != account) {
      plan = null;
      _precheckRecovery.clear();
      selectedMedia.clear();
      _familyPrepared.clear();
      _familyOutputs.clear();
      _localBeforeFamily.clear();
      preparedCandidates.clear();upgradeStates.clear();preparationStarted=null;_publication=null;
      _published.clear();
      choices.clear();
      files.clear();
    }
    if (choices.isEmpty) {
      await discover(prepareSlot:slot,prepareEpisode:slot==null&&target.contentType=='tv'?1:null);
      final early=_earlyWork;if(early!=null)await early;
      if(_earlyClaim==_earlyIntent && selectedMedia.containsKey(slot??plan?.target))return;
    }
    if (choices.isEmpty) return;
    if (slot != null && !choices.containsKey(slot)) {
      error = '下一待看集暂未找到可确认资源，可检查更多资源';
      notifyListeners();
      return;
    }
    final keys = SmartSlots.ordered(choices.keys);
    plan ??= SmartPreparationPlan(
        id: '${target.key}:${DateTime.now().microsecondsSinceEpoch}',
        account: account,
        content: target.key,
        target: slot ?? keys.first);
    if (plan!.account != account) throw const PlaybackFailure('AUTH_REQUIRED');
    if(preparationStarted==null || (slot!=null&&plan!.target!=slot))preparationStarted=DateTime.now();
    if (slot != null && choices.containsKey(slot)) plan!.target = slot;
    if (plan!.cancelled) {
      plan!.switchSource();
    }
    final chosen = choices[plan!.target]?.selected;
    // An explicit click retries its copy afresh; an upgrade keeps its failure history.
    if (chosen != null && plan!.inputs[plan!.target]!=chosen.file && !selectedMedia.containsKey(plan!.target)) {
      plan!.attempts.remove(chosen.file);
      _precheckRecovery[chosen.file]?.attemptBase = 0;
    }
    await _persist();
    final requested = plan!.target;
    if (target.contentType == 'variety') await _resetNetworkBurnedAttempts(plan!);
    await _run([requested]);
    if (target.contentType == 'variety') {
      await _recoverVarietyTarget(requested);
      _settleVariety();
      catalogueRevision++;
    }
  }

  /// Variety: prepares exactly this copy of the programme, as picked in its
  /// source list, and keeps it. Other programmes are not touched. When it
  /// cannot be prepared, what was there before stays.
  Future<bool> useVarietyCopy(String slot, String file) async {
    await restore();
    if (target.contentType != 'variety') return false;
    final account = await service.quark.workspaceAccount();
    if (account == null || (plan != null && plan!.account != account)) {
      error = '账号已变化，请重新登录并选择资源';
      notifyListeners();
      return false;
    }
    _explicitIntent = true;
    if (batch?.running == true && plan != null) {
      final p = plan!, previous = batch!;
      previous.token.cancel();
      p.switchSource();
      final revision = p.revision;
      await previous.completion;
      if (!await _accepts(p, revision)) return false;
    }
    final before = choices[slot];
    final chosen = before == null ? null
        : [before.selected, ...before.backups].where((c) => c.file == file).firstOrNull;
    if (chosen == null) {
      error = '这个来源已不在目录里，请刷新节目目录';
      notifyListeners();
      return false;
    }
    _account = account;
    plan ??= SmartPreparationPlan(
        id: '${target.key}:${DateTime.now().microsecondsSinceEpoch}',
        account: account, content: target.key, target: slot);
    final p = plan!;
    if (p.cancelled) p.switchSource();
    final pin = p.manualChoices[slot], task = p.tasks[slot];
    void put(String first, String reason) {
      final now = choices[slot];
      if (now == null) return;
      final rows = [now.selected, ...now.backups];
      final lead = rows.where((c) => c.file == first).firstOrNull;
      if (lead != null) choices[slot] = SmartChoice(lead, rows.where((c) => c.file != first).toList(), !lead.satisfactory, reason);
    }
    bool ready() => identical(plan, p) && selectedMedia.containsKey(slot) && p.inputs[slot] == file;
    p.target = slot;
    p.manualChoices[slot] = file;
    p.excludedSources.remove(chosen.source);
    error = '';
    if (!ready()) {
      p.attempts.remove(file);
      _precheckRecovery[file]?.attemptBase = 0;
      preparationStarted = DateTime.now();
      put(file, '用户指定来源');
      await _persist();
      await _run([slot], candidates: {slot: chosen});
      if (!identical(plan, p)) return false;
    }
    final ok = ready();
    if (ok) {
      put(file, '用户指定来源');
    } else {
      if (pin == null) { p.manualChoices.remove(slot); } else { p.manualChoices[slot] = pin; }
      if (task == null) { p.tasks.remove(slot); } else { p.tasks[slot] = task; }
      put(before!.selected.file, before.reason);
      error = selectedMedia.containsKey(slot) ? '这个来源没有准备成功，仍保留原来的来源' : '这个来源没有准备成功，请换一个';
    }
    _settleVariety();
    catalogueRevision++;
    await _persist();
    notifyListeners();
    return ok;
  }

  /// Copies tried after one broke off while playing.
  static const varietyBrokenLimit = 3;

  /// The prepared copy of [slot] has no more sound or picture at some point.
  /// Moves this programme to the next copy that is not the same file; null when
  /// none could be prepared.
  Future<SmartCandidate?> replaceBrokenVariety(String slot) async {
    await restore();
    final p = plan, input = p?.inputs[slot];
    if (target.contentType != 'variety' || p == null || input == null) return null;
    for (final size in {files[input]?.size, selectedMedia[slot]?.size}.whereType<int>()) {
      final known = p.brokenSizes.putIfAbsent(slot, () => []);
      if (!known.contains(size)) known.add(size);
    }
    searchTrace('varietyBroken', {'slot': slot, 'sizes': p.brokenSizes[slot]});
    await _persist();
    final tried = {input};
    var researched = false;
    while (tried.length <= varietyBrokenLimit && identical(plan, p)) {
      final choice = choices[slot];
      final next = choice == null ? null : [choice.selected, ...choice.backups].where((c) =>
          !tried.contains(c.file) && !varietyCopyBad(slot, c) && _varietyUpgradeEligible(c)).firstOrNull;
      if (next == null) {
        if (researched || !await _researchVariety(p)) return null;
        researched = true;
        continue;
      }
      tried.add(next.file);
      if (await useVarietyCopy(slot, next.file)) return next;
      if (_suspended || !_hasWorkSession) return null;
    }
    return null;
  }

  /// Variety-only terminal states after which the clicked programme may move to
  /// another verified copy of the *same* programme. Uncertain archive/save
  /// receipts (UNKNOWN/RECONCILE) are deliberately absent: they are never re-sent.
  /// Failed variety preparations that may move to a backup or YouTube.
  static const varietyRecoverableStates = {
    'RESOURCE_GONE', 'LINK_BAD', 'LINK_LOCKED', 'DIRECTORY_NOT_FOUND', 'SHARE_NOT_FOUND',
    'ARCHIVE_TASK_FAILED', 'ARCHIVE_BUSINESS_REJECTED',
    'NETWORK_FAILED', 'NETWORK_TIMEOUT', 'READ_ERROR', 'ATTEMPTS_EXHAUSTED'
  };
  /// Failures of the connection, not of the source.
  static const varietyNetworkStates = {'NETWORK_FAILED', 'NETWORK_TIMEOUT'};
  /// Extra copies tried per click; the click's work stays bounded.
  @visibleForTesting
  static const varietyFallbackLimit = 2;

  bool _varietyUpgradeEligible(SmartCandidate c) {
    final f = files[c.file];
    if (f == null || !c.usable) return false;
    return !c.zip || (VarietyEpisode.parse(f.name, title: target.title).known &&
        !RegExp(r'全集|合集|整季').hasMatch(c.label.split('/').last));
  }

  /// A prepared programme below a better, eligible copy: clicking it prepares
  /// that copy first and plays the prepared one if the upgrade fails.
  bool varietyUpgrade(String slot) {
    final media = selectedMedia[slot], choice = choices[slot];
    if (target.contentType != 'variety' || plan == null || media == null || choice == null ||
        _prepared(slot) == null || service.smartMediaPlaying(media.identity.id)) return false;
    return _automaticCandidate(slot)?.file == choice.selected.file;
  }

  bool _varietyAutoEligible(SmartPreparationPlan p, SmartCandidate c) {
    final f = files[c.file];
    // A copy this plan already attempted either failed or produced the owned file that
    // is now gone; its journal is never replayed automatically.
    if (f == null || !c.usable || p.excludedSources.contains(c.source) ||
        (p.attempts[c.file] ?? 0) > 0) return false;
    if (!c.zip) return true;
    // Same boundary as the explicit-approval dialog: an automatic fallback never
    // unarchives a package that may hold other programmes.
    return VarietyEpisode.parse(f.name, title: target.title).known &&
        !RegExp(r'全集|合集|整季').hasMatch(c.label.split('/').last);
  }

  /// Variety programmes are prepared only on an explicit click. When the clicked
  /// programme's selected Quark copy is dead (share expired, file removed,
  /// prepared file deleted), try that same programme's own verified backups in
  /// ranking order. Other programmes are never prepared; manual pins are kept.
  /// [deadInput] is the input of an already prepared but no longer playable copy.
  Future<void> _recoverVarietyTarget(String slot, {String? deadInput}) async {
    final p = plan;
    if (target.contentType != 'variety' || p == null) return;
    bool done() => selectedMedia.containsKey(slot) &&
        (deadInput == null || p.inputs[slot] != deadInput);
    final tried = <String>{
      if (deadInput != null) deadInput,
      if (deadInput == null && choices[slot] != null) choices[slot]!.selected.file
    };
    // A copy picked by hand that no longer works does not hold back the others.
    if (deadInput != null ? p.manualChoices[slot] == deadInput
        : !done() && varietyRecoverableStates.contains(p.tasks[slot])) p.manualChoices.remove(slot);
    var checkState = deadInput == null;
    var budget = varietyFallbackLimit, round = 0, researched = false;
    final original = choices[slot], wasFallback = p.fallbackUsed.contains(slot);
    while (true) {
      if (!identical(plan, p) || p.cancelled || _suspended ||
          p.manualChoices.containsKey(slot) || done()) return;
      if (checkState && !varietyRecoverableStates.contains(p.tasks[slot])) return;
      final current = choices[slot];
      if (current == null) return;
      final exhausted = <(String, String, int)>{
        for (final file in tried)
          if (files[file] != null) (files[file]!.id, files[file]!.name, files[file]!.size)
      };
      final next = budget <= 0 ? null : [current.selected, ...current.backups].where((c) {
        final f = files[c.file];
        return f != null && !tried.contains(c.file) &&
            !exhausted.contains((f.id, f.name, f.size)) && _varietyAutoEligible(p, c);
      }).firstOrNull;
      if (next == null) {
        // Every copy failed. Only now ask whether the home network was down; if
        // so, nothing of this round counts against the copies.
        if (await _outageUndone(slot, original, wasFallback)) return;
        // Every known copy is dead: search all sources once more for this programme,
        // then allow at least one more copy of the same programme.
        if (!researched && await _researchVariety(p)) {
          researched = true;
          if (budget < 1) budget = 1;
          continue;
        }
        error = researched
            ? '原资源和备用来源均已失效，重新搜索也没有找到本期可用来源；可稍后再试'
            : '原夸克资源已失效，本期暂无其他可用备用来源；可长按查看资源或稍后重新探查';
        notifyListeners();
        return;
      }
      budget--;
      round++;
      tried.add(next.file);
      if (next.file != current.selected.file) {
        p.fallbackUsed.add(slot);
        choices[slot] = SmartChoice(next,
            [current.selected, ...current.backups.where((c) => c.file != next.file)],
            !next.satisfactory, '原夸克资源失效，自动改用同期备用来源');
        catalogueRevision++;
      }
      p.target = slot;
      searchTrace('varietyFallback', {'round': round, 'state': p.tasks[slot],
        'preparedDead': deadInput != null, 'researched': researched});
      phase = '原资源失效，正在自动尝试备用来源';
      error = '';
      notifyListeners();
      await _persist();
      final before = _attemptCount(next.file);
      await _run([slot]);
      // Nothing ran (queue busy, page left, plan replaced): do not burn more copies.
      if (_attemptCount(next.file) == before && !done()) return;
      checkState = true;
    }
  }

  /// Connection failures counted per copy since the last outage check:
  /// (first at, how many). Memory only.
  final Map<String, (int, int)> _networkStrikes = {};
  StreamSubscription<void>? _retryOnNetwork;

  /// Every copy of [slot] failed. If the home network was down meanwhile, take
  /// back the connection failures it caused, the backup order it forced and the
  /// servers it marked unreachable; say so, and try again once it is back.
  /// Whether the home network was down while this round's connection failures
  /// happened; if so they are taken back. Asked only after every copy failed.
  Future<int?> _undoOutage() async {
    final p = plan;
    // A round is minutes; older strikes belong to an earlier, settled round.
    final recent = NetworkHealth.shared.now() - const Duration(minutes: 10).inMilliseconds;
    _networkStrikes.removeWhere((_, s) => s.$1 < recent);
    if (p == null || _networkStrikes.isEmpty) return null;
    final since = _networkStrikes.values.map((s) => s.$1).reduce((a, b) => a < b ? a : b);
    if (!await NetworkHealth.shared.outageSince(since)) {
      _networkStrikes.clear();
      return null;
    }
    if (!identical(plan, p)) return null;
    var undone = 0;
    _networkStrikes.forEach((file, strike) {
      final left = (p.attempts[file] ?? 0) - strike.$2;
      undone += strike.$2;
      if (left > 0) { p.attempts[file] = left; } else { p.attempts.remove(file); p.failedAt.remove(file); }
    });
    _networkStrikes.clear();
    await NetworkHealth.shared.forgetSince(since);
    return undone;
  }

  Future<bool> _outageUndone(String slot, SmartChoice? original, bool wasFallback) async {
    final p = plan;
    final undone = await _undoOutage();
    if (undone == null || p == null || !identical(plan, p)) return false;
    if (original != null) choices[slot] = original;
    if (!wasFallback) p.fallbackUsed.remove(slot);
    catalogueRevision++;
    await _persist();
    searchTrace('varietyOutage', {'slot': slot, 'undone': undone});
    error = '网络断了，资源没有失效；网络恢复后会自动重试';
    phase = '';
    notifyListeners();
    _retryOnNetwork?.cancel();
    _retryOnNetwork = NetworkHealth.shared.restored.take(1).listen((_) {
      _retryOnNetwork = null;
      if (!identical(plan, p) || p.cancelled || _suspended || _views.isEmpty ||
          selectedMedia.containsKey(slot) || !error.startsWith('网络断了')) return;
      searchTrace('varietyOutageRetry', {'slot': slot});
      unawaited(prepare(slot: slot));
    });
    return true;
  }

  bool _seriesOutageChecking = false;
  /// Series: a slot ran out of copies. Same outage judgement, off the caller's
  /// path; taken-back copies are prepared again once the network is back.
  void _checkSeriesOutage() {
    if (_seriesOutageChecking || _networkStrikes.isEmpty) return;
    _seriesOutageChecking = true;
    final p = plan;
    unawaited(() async {
      try {
        final undone = await _undoOutage();
        if (undone == null || p == null || !identical(plan, p)) return;
        await _persist();
        searchTrace('seriesOutage', {'undone': undone});
        _retryOnNetwork?.cancel();
        _retryOnNetwork = NetworkHealth.shared.restored.take(1).listen((_) {
          _retryOnNetwork = null;
          if (!identical(plan, p) || p.cancelled || _suspended) return;
          searchTrace('seriesOutageRetry', const {});
          _schedule(_missing());
        });
      } catch (_) {
      } finally {
        _seriesOutageChecking = false;
      }
    }());
  }

  /// Before network failures stopped counting, an outage marked every copy it
  /// touched as tried, and tried copies are never retried automatically. Once
  /// per variety work, forget those attempts and the fallback order they forced.
  Future<void> _resetNetworkBurnedAttempts(SmartPreparationPlan p) async {
    final key = 'smart.variety.attempts-reset.v1:${jsonEncode([p.account, target.key])}';
    try {
      if ((await service.discoveryStorage.read(key))?['done'] == true) return;
      final cleared = p.attempts.length;
      p.attempts.clear();
      p.failedAt.clear();
      p.fallbackUsed.clear();
      _precheckRecovery.clear();
      await _persist();
      await service.discoveryStorage.write(key, {'done': true});
      searchTrace('varietyAttemptsReset', {'cleared': cleared});
    } catch (_) {}
  }

  /// One fresh cross-source discovery for a variety work whose known copies are all
  /// dead. Returns false when the plan changed or the search could not run.
  Future<bool> _researchVariety(SmartPreparationPlan p) async {
    phase = '原资源和备用来源均已失效，正在重新搜索资源';
    error = '';
    notifyListeners();
    searchTrace('varietyResearch', {'slot': p.target});
    _forceSearch = true;
    try {
      await discover();
    } catch (_) {
      return false;
    } finally {
      _forceSearch = false;
    }
    return identical(plan, p) && !p.cancelled && !_suspended;
  }

  /// Copies tried after the saved file of an episode was deleted.
  static const goneCopyLimit = 3;

  /// The saved file of [slot] was deleted from the drive, by hand or by the
  /// cleanup. The same copy is saved again while its share still works, so the
  /// quality stays; a series then moves on to its other copies and to one fresh
  /// search. The old binding stays until something new can be played.
  ///
  /// With [broken] the saved file is still there but does not play (it is
  /// damaged, or this device cannot decode it): only other copies are tried.
  /// [format] says what in it the device cannot decode, when it is not damaged.
  Future<bool> recoverGone(String slot, {bool broken = false, String? format}) async {
    await restore();
    final p = plan, media = selectedMedia[slot];
    if (p == null || media == null) return false;
    // Not known when the app was killed during an earlier recovery: a deleted
    // file starts at the best copy again, a broken one blames no copy.
    final dead = _inputOf(slot) ?? (broken ? null : choices[slot]?.selected.file);
    if (dead == null && choices[slot] == null) return false;
    final account = await service.quark.workspaceAccount();
    if (account == null || account != p.account || !identical(plan, p)) return false;
    _explicitIntent = true;
    if (batch?.running == true) {
      final previous = batch!;
      previous.token.cancel();
      p.switchSource();
      final revision = p.revision;
      await previous.completion;
      if (!await _accepts(p, revision)) return false;
    }
    if (p.cancelled) p.switchSource();
    searchTrace(broken ? 'savedFileBroken' : 'savedFileGone', {'slot': slot});
    p.goneMedia.add(media.identity.id);
    _localBeforeFamily.remove(slot);
    if (broken) {
      for (final size in {files[dead]?.size, media.size}.whereType<int>()) {
        final known = p.brokenSizes.putIfAbsent(slot, () => []);
        if (!known.contains(size)) known.add(size);
      }
      p.manualChoices.remove(slot);
      if (format != null) _noteFormatFailure(p, slot, dead, format);
    }
    // A file that is still there goes with the usual cleanup.
    if (!broken) await QuarkWorkspace(service.quark, service.discoveryStorage)
        .releaseGone(media.provenance?.scopeFid.isNotEmpty == true ? media.provenance!.scopeFid : media.parentId);
    await _forgetSaved(account, slot);
    p.target = slot;
    error = '';
    preparationStarted = DateTime.now();
    bool done() => identical(plan, p) && selectedMedia[slot] != null &&
        !p.goneMedia.contains(selectedMedia[slot]!.identity.id);
    final tried = <String>{};
    var researched = false;
    while (identical(plan, p) && !p.cancelled && !_suspended && !done()) {
      final choice = choices[slot];
      final rows = [if (choice != null) choice.selected, ...?choice?.backups];
      // The copy that was saved may have left the list since.
      final was = preparedCandidates[slot];
      if (was != null && was.file == dead && !rows.any((c) => c.file == dead)) rows.add(was);
      final next = tried.length >= goneCopyLimit + (researched ? 1 : 0) ? null
          : [if (!broken) ...rows.where((c) => c.file == dead),
             ...rows.where((c) => c.file != dead && !c.unplayable),
             ...rows.where((c) => c.file != dead && c.unplayable)].where((c) {
        final f = files[c.file];
        return f != null && !(broken && varietyCopyBad(slot, c)) && !tried.contains(c.file) && c.usable && !p.excludedSources.contains(c.source) &&
            !service.deadShares.isDead(f.share.shareId) && (c.file == dead || target.contentType != 'variety');
      }).firstOrNull;
      if (next == null) {
        if (target.contentType == 'variety' || researched || !await _researchVariety(p)) break;
        researched = true;
        continue;
      }
      tried.add(next.file);
      p.inputs.remove(slot);
      p.tasks.remove(slot);
      p.attempts.remove(next.file);
      _precheckRecovery[next.file]?.attemptBase = 0;
      phase = broken ? '这个文件放不了，正在换备用来源'
          : next.file == dead ? '网盘里的文件已被删除，正在重新转存' : '原来源已失效，正在换备用来源';
      notifyListeners();
      await _persist();
      await _run([slot], candidates: {slot: next});
      if (!identical(plan, p)) return false;
      if (!done() && dead != null) p.inputs[slot] = dead;
      // Nothing ran (the page was left, the queue is busy), or the connection
      // failed: no reason to settle for another copy.
      if (p.tasks[slot] == null || !done() && varietyNetworkStates.contains(p.tasks[slot])) break;
    }
    if (!identical(plan, p)) return false;
    if (!done() && target.contentType != 'variety') {
      error = broken ? '这个文件放不了，其他来源也没有准备成功，可稍后再按一次'
          : !researched ? '网盘里的文件已被删除，重新转存还没有完成，请再按一次重试'
          : '网盘里的文件已被删除，重新搜索后也没有找到可用来源，可稍后再试';
    }
    catalogueRevision++;
    await _persist();
    notifyListeners();
    return done();
  }

  /// A prepared variety programme whose owned file is gone (RESOURCE_GONE /
  /// LINK_BAD at play time): the same copy saved again, else another copy of it,
  /// through the normal upgrade publication.
  Future<bool> recoverUnavailableVariety(String slot) async {
    await restore();
    final p = plan;
    if (target.contentType != 'variety' || p == null || batch?.running == true) return false;
    final dead = _inputOf(slot) ?? choices[slot]?.selected.file;
    if (dead == null || !selectedMedia.containsKey(slot)) return false;
    if (await recoverGone(slot)) return true;
    if (!identical(plan, p) || batch?.running == true) return false;
    final account = await service.quark.workspaceAccount();
    if (account == null || account != p.account || !identical(plan, p)) return false;
    _explicitIntent = true;
    if (p.cancelled) p.switchSource();
    await _recoverVarietyTarget(slot, deadInput: dead);
    return identical(plan, p) && selectedMedia.containsKey(slot) && p.inputs[slot] != dead;
  }

  /// Variety: the programme to watch now. The one left unfinished, the one
  /// after the last finished, or the last one prepared when none was watched.
  String? get varietyCurrentSlot {
    final state = service.watch.varietyLatest(store.profile, target.key);
    final slot = state == null ? null : _varietySlotOf(state);
    if (slot == null) return plan?.target;
    return state!.watched ? varietyNextSlot(slot) ?? slot : slot;
  }

  String? _varietySlotOf(SerialWatchState state) {
    final slots = {...choices.keys, ...selectedMedia.keys};
    try {
      // Progress: [scheme, season, value, part, variant].
      // Catalogue: ['variety', date, issue, part, variant].
      final seen = (jsonDecode(state.key) as List)[3] as List;
      final at = switch (seen[0]) { 'date' => 1, 'issue' || 'episode' => 2, _ => 0 };
      for (final slot in at == 0 ? const <String>[] : slots) {
        final s = jsonDecode(slot);
        if (s is List && s.length == 5 && s[0] == 'variety' &&
            s[at]?.toString() == seen[2].toString() &&
            s[3] == seen[3] && s[4] == seen[4]) return slot;
      }
    } catch (_) {}
    return selectedMedia.entries
        .where((e) => e.value.identity.id == state.lastResourceId).firstOrNull?.key;
  }

  /// Variety: the programme after [slot] in catalogue order, main episodes only
  /// (上 is followed by 下 of the same issue). Null when there is none.
  String? varietyNextSlot(String slot) {
    VarietyEpisode parse(String k) {
      final c = choices[k]!;
      return VarietyEpisode.parse(files[c.selected.file]?.name ?? c.selected.label.split('/').last, title: target.title);
    }
    if (!choices.containsKey(slot)) return null;
    final shown = VarietyEpisode.visible(choices.keys, parse, more: false);
    final current = parse(slot);
    if (!current.known) return null;
    int cmp(VarietyEpisode a, VarietyEpisode b) {
      final c = a.order.compareTo(b.order);
      return c != 0 ? c : a.partOrder.compareTo(b.partOrder);
    }
    return shown.where((k) => k != slot && cmp(parse(k), current) > 0 &&
        !(parse(k).base == current.base && current.whole)).firstOrNull;
  }

  /// Background follow-up gate, no network: a series or variety show still
  /// airing whose every prepared programme this profile has finished.
  bool get followUpCandidate {
    final p = plan;
    if (p == null || p.cancelled || !const ['tv', 'variety'].contains(target.contentType) ||
        selectedMedia.isEmpty || discovering || batch?.running == true || _views.isNotEmpty) return false;
    if (target.contentType == 'tv' &&
        serialCompletion(_metadata ?? target, choices, serialSlotSeason(target.title, choices.keys)).finished == true) return false;
    return selectedMedia.values.every((f) => service.watch.serialResourceWatched(store.profile, target.key, f.identity.id));
  }

  /// Whether TMDB reports a programme already aired that the catalogue lacks.
  /// Null when TMDB gave nothing usable.
  bool? followUpAired({Map<String, dynamic>? tmdbShow, Map<String, String> airLabels = const {}, DateTime? now}) {
    final today = (now ?? DateTime.now()).toIso8601String().substring(0, 10);
    if (target.contentType == 'variety') {
      final aired = airLabels.entries.where((e) => e.key.compareTo(today) <= 0).map((e) => VarietyEpisode.parse(e.value, title: target.title).key).toSet();
      if (aired.isEmpty) return null;
      final have = {for (final k in choices.keys)
        VarietyEpisode.dated(VarietyEpisode.parse(files[choices[k]!.selected.file]?.name ?? choices[k]!.selected.label.split('/').last, title: target.title), airLabels).key};
      return aired.any((k) => !have.contains(k));
    }
    final last = tmdbShow?['last_episode_to_air'];
    if (last is! Map || last['season_number'] is! int || last['episode_number'] is! int) return null;
    final season = serialSlotSeason(target.title, choices.keys);
    if (last['season_number'] != season) return null;
    return !choices.containsKey('$season:${last['episode_number']}');
  }

  /// Background follow-up: re-read the catalogue; the usual confirmed-watch
  /// queue prepares new episodes (TV), variety prepares only the next programme.
  Future<void> followUp() async {
    await restore();
    final p = plan;
    if (p == null) return;
    _explicitIntent = true;
    searchTrace('followUp', {'kind': target.contentType, 'prepared': selectedMedia.length});
    await discover();
    if (target.contentType != 'variety' || !identical(plan, p)) return;
    String? latest;
    for (final k in selectedMedia.keys) {
      if (latest == null || _varietyAfter(k, latest)) latest = k;
    }
    final next = latest == null ? null : varietyNextSlot(latest);
    if (next != null && !selectedMedia.containsKey(next)) await _prepareVarietyAhead(p, next);
  }

  bool _varietyAfter(String a, String b) {
    VarietyEpisode e(String k) => VarietyEpisode.parse(files[choices[k]?.selected.file]?.name ?? choices[k]?.selected.label.split('/').last ?? k, title: target.title);
    final x = e(a), y = e(b);
    return x.order != y.order ? x.order > y.order : x.partOrder > y.partOrder;
  }

  final _varietyAheadDone = <String>{};
  String? _varietyAhead;

  /// Variety: after 5 minutes of one programme, quietly prepare only the next one.
  Future<void> _varietyWatch(SmartPreparationPlan p, int revision, int activeMs, String? file) async {
    if (file == null || activeMs < 300000 || !await _accepts(p, revision)) return;
    final slot = selectedMedia.entries.where((e) => e.value.identity.id == file).firstOrNull?.key;
    if (slot == null || !_varietyAheadDone.add(slot)) return;
    final next = varietyNextSlot(slot);
    searchTrace('varietyAhead', {'revision': revision, 'found': next != null,
      'prepared': next != null && selectedMedia.containsKey(next)});
    if (next != null && selectedMedia.containsKey(next) && varietyUpgrade(next) &&
        !p.cancelled && batch?.running != true) {
      unawaited(PlaybackPriority.shared.inBackground(() => _prepareVarietyAhead(p, next)).catchError((Object _) {}));
      return;
    }
    if (next == null || selectedMedia.containsKey(next) || p.cancelled || batch?.running == true) return;
    unawaited(PlaybackPriority.shared.inBackground(() => _prepareVarietyAhead(p, next)).catchError((Object _) {}));
  }

  /// Variety: the programme to watch now ([varietyCurrentSlot]), then the one
  /// after it, if prepared below a better eligible copy, is upgraded quietly
  /// while the page is open, so the click plays the better copy at once.
  /// One programme at a time; the prepared copy stays playable if it fails.
  void _upgradeVarietyNext() {
    final p = plan;
    if (target.contentType != 'variety' || p == null || p.cancelled ||
        batch?.running == true || !_hasWorkSession) return;
    final current = varietyCurrentSlot ?? p.target;
    final next = varietyNextSlot(current);
    final slot = [current, if (next != null) next].where(varietyUpgrade).firstOrNull;
    searchTrace('varietyUpgradeAhead', {'found': slot != null, 'next': slot != null && slot != current});
    if (slot == null) return;
    unawaited(PlaybackPriority.shared.inBackground(() => _prepareVarietyAhead(p, slot)).catchError((Object _) {}));
  }

  Future<void> _prepareVarietyAhead(SmartPreparationPlan p, String next) async {
    _varietyAhead = next;
    try {
      await _run([next]);
      if (identical(plan, p) && !selectedMedia.containsKey(next)) await _recoverVarietyTarget(next);
    } finally {
      if (_varietyAhead == next) _varietyAhead = null;
    }
  }

  Future<void> onWatch(String session, int revision, int activeMs, {String? file}) async {
    final p = plan;
    if (p != null && target.contentType == 'variety') return _varietyWatch(p, revision, activeMs, file);
    if (p == null || !await _accepts(p, revision)) return;
    if (file != null && activeMs >= 60000) _notePlays(p, file);
    searchTrace('smartWatch',{'revision':revision,'target':p.target,'activeMs':activeMs});
    final wasConfirmed=p.watch.confirmed;
    p.watch.record(session: session, total: activeMs, valid: true);
    await _saveWatch();
    if(!wasConfirmed && p.watch.confirmed)await _persist();
    if (p.watch.confirmed && batch?.running!=true &&
        identical(plan, p) &&
        p.revision == revision &&
        !p.cancelled) _schedule(_missing());
  }

  Future<void> playbackReturned(
      String file, int revision, bool completed) async {
    final p = plan;
    if (!completed || p == null || !await _accepts(p, revision)) return;
    // The same for variety: its next programme only, once per programme.
    if (target.contentType == 'variety') await _varietyWatch(p, revision, 300000, file);
    // Seen to its end, however fast: the viewer goes on with this series.
    if (target.contentType == 'tv' && !p.cancelled && !p.watch.confirmed) {
      p.watch.confirmed = true;
      await _saveWatch();
    }
    final slot = selectedMedia.entries
        .where((e) => e.value.identity.id == file)
        .firstOrNull
        ?.key ?? directPlays[file];
    final keys = SmartSlots.ordered(choices.keys);
    final at = keys.indexOf(slot ?? '');
    if (at >= 0 && at + 1 < keys.length) {
      p.target = keys[at + 1];
      if(!selectedMedia.containsKey(p.target))preparationStarted=DateTime.now();
      await _persist();
      notifyListeners();
    }
  }

  Future<void> afterPlayback(int revision) async {
    final p = plan;
    if (p != null && await _accepts(p, revision) && p.watch.confirmed)
      _schedule(_missing());
  }

  SmartCandidate? _automaticCandidate(String slot) {
    final p = plan!;
    final choice = choices[slot];
    if (choice == null) return null;
    final current = _prepared(slot);
    // A copy prepared from another work (older loose title match) is replaced.
    final available = selectedMedia.containsKey(slot) && current != null && !_foreignSource(current);
    if (available && p.manualChoices.containsKey(slot)) return null;
    // Prepared from a source that cannot be played here: only what is still to be watched.
    if (available && SmartSlots.compare(slot, p.target) >= 0) {
      final next = _insteadOfFormat(slot, current);
      if (next != null) return next;
    }
    if (!available || (target.contentType != 'tv' && target.contentType != 'variety')) {
      final selected = choice.selected;
      return p.inputs[slot] != selected.file && _attemptCount(selected.file) < 3
          ? selected : null;
    }

    final rows = [choice.selected, ...choice.backups];
    final bands = SmartSelector.volumeBands([current, ...rows]);
    final seen = <(String, String, int)>{};
    final attempted = <(String, String, int), String>{};
    for (final candidate in rows) {
      final file = files[candidate.file];
      if (file == null) continue;
      final key = (file.id, file.name, file.size);
      final count = _attemptCount(candidate.file);
      if (count > _attemptCount(attempted[key])) {
        attempted[key] = candidate.file;
      }
    }
    for (final candidate in rows) {
      final file = files[candidate.file];
      if (file == null || !candidate.usable || p.excludedSources.contains(candidate.source)) continue;
      final identity = (file.id, file.name, file.size);
      // A mirror must not reset the retry budget or lose a saved receipt.
      final previous = attempted[identity];
      if (previous != null && previous != candidate.file) continue;
      if (!seen.add(identity) || _cooling(candidate.file)) continue;
      // Better on paper, but it does not play.
      if (target.contentType == 'tv' && (_provedBroken(slot, candidate) || _formatBad(slot, candidate))) continue;
      // An automatic upgrade never unarchives a package that may hold other programmes.
      if (target.contentType == 'variety' && !_varietyUpgradeEligible(candidate)) continue;
      if (candidate.file != p.inputs[slot] &&
          SmartSelector.materialUpgrade(candidate, current, bands: bands)) {
        return candidate;
      }
    }
    return null;
  }

  Map<String, String> get _recoveringSelections => {
      for (final e in choices.entries)
        if (plan?.fallbackUsed.contains(e.key) == true &&
            _attemptCount(e.value.selected.file) < 3 &&
            !_preparedFrom(e.key, e.value.selected.file))
          e.key: e.value.selected.file
    };

  void _restoreRecoveringChoices(Map<String, String> recovering) {
    for (final pin in recovering.entries) {
      final choice = choices[pin.key];
      if (choice == null) continue;
      final all = [choice.selected, ...choice.backups];
      final selected = all.where((c) => c.file == pin.value && c.usable).firstOrNull;
      if (selected != null) choices[pin.key] = SmartChoice(selected,
          all.where((c) => c.file != selected.file).toList(),
          !selected.satisfactory, '保留安全恢复中的备用来源');
    }
  }

  bool _recoverMissingCandidate(String slot) {
    final p = plan;
    if (target.contentType != 'tv' || p == null || p.cancelled ||
        p.manualChoices.containsKey(slot)) return false;
    if (selectedMedia.containsKey(slot) || p.fallbackUsed.contains(slot))
      return false;
    final state = p.tasks[slot];
    if (!const [
      'RESOURCE_GONE',
      'LINK_BAD',
      'ARCHIVE_TASK_FAILED',
      'ARCHIVE_PRECHECK_NETWORK',
      'NETWORK_FAILED',
      'NETWORK_TIMEOUT',
      'READ_ERROR',
      'ATTEMPTS_EXHAUSTED'
    ].contains(state)) return false;
    final old = choices[slot];
    if (old == null) return false;
    if (state == 'ARCHIVE_PRECHECK_NETWORK' &&
        _attemptCount(old.selected.file) < 3) return false;
    final exhausted = <(String, String, int)>{};
    for (final candidate in [old.selected, ...old.backups]) {
      final file = files[candidate.file];
      if (file != null && (_attemptCount(candidate.file)) >= 3) {
        exhausted.add((file.id, file.name, file.size));
      }
    }
    final next = old.backups
        .where((c) {
          final file = files[c.file];
          return file != null && c.usable && !p.excludedSources.contains(c.source) &&
              _attemptCount(c.file) < 3 &&
              !exhausted.contains((file.id, file.name, file.size));
        })
        .firstOrNull;
    if (next == null) {
      _checkSeriesOutage();
      return false;
    }
    p.fallbackUsed.add(slot);
    choices[slot] = SmartChoice(
        next,
        [old.selected, ...old.backups.where((c) => c.file != next.file)],
        !next.satisfactory,
        '主来源失败，使用独立备用');
    catalogueRevision++;
    return true;
  }

  List<String> _missing() {
    if(target.contentType=='variety') return [];
    for (final slot in choices.keys.toList()) { _recoverMissingCandidate(slot); }
    final rows = choices.keys
        .where((s) =>
            (!const bool.fromEnvironment('LTV_FIELD_EP11') || s=='1:11') &&
            _automaticCandidate(s) != null)
        .toList();
    rows.sort((a, b) {
      final ap = SmartSlots.compare(a, plan!.target) < 0,
          bp = SmartSlots.compare(b, plan!.target) < 0;
      if (ap != bp) return ap ? 1 : -1;
      return SmartSlots.compare(a, b);
    });
    return rows;
  }

  Future<bool> _accepts(SmartPreparationPlan p, int revision) async {
    final account = await service.quark.workspaceAccount();
    return identical(plan, p) &&
        !_suspended &&
        p.accepts(account ?? '', revision);
  }

  Future<void> useBackup() async {
    if(_switchingBackup)return;_switchingBackup=true;
    try{await _useBackup();}finally{_switchingBackup=false;}
  }
  Future<void> _useBackup() async {
    final p = plan;
    if (p == null) return;
    final c = choices[p.target];
    if (c == null || c.backups.isEmpty) return;
    final oldBatch = batch;
    catalogueRevision++;
    final previousChoices=Map<String,SmartChoice>.of(choices), previousExcluded=Set<String>.of(p.excludedSources), previousWatch=p.watch, previousManual=Map<String,String>.of(p.manualChoices);
    oldBatch?.token.cancel();
    p.switchSource();
    final revision = p.revision;
    p.watch = SmartWatch();
    final next = c.backups.first;
    p.manualChoices[p.target]=next.file;
    p.excludedSources.add(c.selected.source);
    p.excludedSources.remove(next.source);
    for (final entry in choices.entries.toList()) {
      if (entry.key != p.target && selectedMedia.containsKey(entry.key))
        continue;
      final options = [entry.value.selected, ...entry.value.backups];
      final replacement =
          options.where((x) => x.source == next.source).firstOrNull;
      if (replacement == null) {
        choices.remove(entry.key);
        continue;
      }
      choices[entry.key] = SmartChoice(
          replacement,
          options.where((x) => x != replacement).toList(),
          replacement.low,
          '用户主动切换备用');
    }
    _published.remove(p.target);
    await _persist();
    await oldBatch?.completion;
    if (!await _accepts(p, revision)) return;
    await _run([p.target]);
    if(await _accepts(p,revision) && selectedMedia.containsKey(p.target) && p.inputs[p.target]!=next.file) {
      choices=previousChoices;p.excludedSources..clear()..addAll(previousExcluded);p.watch=previousWatch;p.manualChoices..clear()..addAll(previousManual);
      _published.add(p.target);error='备用来源暂未准备成功，保留原可播放来源';await _persist();notifyListeners();
    }
  }

  void _schedule(List<String> slots) {
    if (_suspended) return;
    unawaited(PlaybackPriority.shared.inBackground(()=>_run(slots)).catchError((Object e) {
      error = e is PlaybackFailure ? e.message : '准备状态暂未完成';
      notifyListeners();
    }));
  }

  /// Background runs on their way to a batch, by the plan revision and episodes
  /// they serve. A run told which copy to use is work of its own.
  final Set<(SmartPreparationPlan?, int?, String)> _backgroundRuns = {};
  Future<void> _run(List<String> slots,{Map<String,SmartCandidate> candidates=const{}}) async {
    // Two pages of news can ask for the same follow-up work at once; the second
    // would list and check every episode again beside the first.
    final claim = PlaybackPriority.shared.background && target.contentType == 'tv' && candidates.isEmpty
        ? (plan, plan?.revision, slots.join('|')) : null;
    if (claim != null && !_backgroundRuns.add(claim)) return;
    _queueRuns++;
    try { await _execute(slots,candidates:candidates); }
    finally { if (claim != null) _backgroundRuns.remove(claim); _queueRuns--; service.scheduleSmartTrim(); }
  }
  /// Diagnostics only: the slot's ranked Quark copies and why each would or
  /// would not be tried. Share ids are hashed; nothing here changes behaviour.
  List<Map<String, Object?>> debugSlotCandidates(String slot) {
    final p = plan, choice = choices[slot];
    if (choice == null) return const [];
    return [
      for (final (i, c) in [choice.selected, ...choice.backups].indexed)
        {
          'rank': i,
          'share': searchShareKey(c.source.split(':').first),
          'name': (){final n=files[c.file]?.name ?? '?';return n.length>24?n.substring(0,24):n;}(),
          'gb': (c.bytes / (1 << 30)).toStringAsFixed(2),
          'width': c.width,
          'attempts': p?.attempts[c.file] ?? 0,
          'excluded': p?.excludedSources.contains(c.source) ?? false,
          'fileKnown': files.containsKey(c.file),
          'usable': c.usable,
          'auto': p == null ? null : _varietyAutoEligible(p, c),
        }
    ];
  }

  /// Variety slots marked failed whose copy is already saved in the drive:
  /// they stay on Quark instead of falling back to YouTube.
  final Set<String> savedCopySlots = {};
  Future<void> refreshSavedCopies() async {
    final p = plan;
    if (p == null || target.contentType != 'variety') return;
    await _resetNetworkBurnedAttempts(p);
    var changed = false;
    for (final k in choices.keys.toList()) {
      if (selectedMedia.containsKey(k) || !varietyRecoverableStates.contains(p.tasks[k])) continue;
      if (await _savedCopy(p.account, k) != null) changed = savedCopySlots.add(k) || changed;
    }
    if (changed) notifyListeners();
  }

  String _savedKey(String account, String slot) =>
      'smart.saved-slot.v1:${jsonEncode([account, target.key, slot])}';
  Future<void> _forgetSaved(String account, String slot) async {
    try { await service.discoveryStorage.write(_savedKey(account, slot), {}); } catch (_) {}
  }
  /// A copy of this slot already saved into the user's drive, by this device's
  /// save journal. Older attempts left no pointer: check the slot's candidates.
  Future<(ShareFile, SmartCandidate)?> _savedCopy(String account, String slot) async {
    Future<bool> saved(ShareFile f) async {
      final journal = await service.discoveryStorage.readCritical(
          'serial-video-save:v1:$account:${target.key}:${f.identity.id}');
      return journal?['savedFid'] is String;
    }
    try {
      final row = await service.discoveryStorage.read(_savedKey(account, slot));
      if (row?['input'] is Map && row?['candidate'] is Map) {
        final f = deserializeSerialFile(Map.from(row!['input']), const ShareCandidate(shareId: '', name: ''));
        // Saved under this programme by an older reading of its name.
        final other = target.contentType == 'variety' && (choices[slot] != null &&
            ![choices[slot]!.selected, ...choices[slot]!.backups].any((c) => c.file == f.identity.id) &&
            (VarietyEpisode.parse(f.name, title: target.title).key != slot || _earlierSeason(f.name)));
        if (!other && _insteadOfFormat(slot, SmartCandidate.fromJson(row['candidate'])) == null && await saved(f)) {
          searchTrace('savedCopyReuse', {'slot': slot, 'via': 'pointer'});
          return (f, SmartCandidate.fromJson(row['candidate']));
        }
      }
      final choice = choices[slot];
      for (final c in [if (choice != null) choice.selected, ...?choice?.backups]) {
        final f = files[c.file];
        if (f != null && _insteadOfFormat(slot, c) == null && await saved(f)) {
          searchTrace('savedCopyReuse', {'slot': slot, 'via': 'journal'});
          return (f, c);
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> _execute(List<String> slots,{Map<String,SmartCandidate> candidates=const{}}) async {
    final taskMetrics=_metrics;
    final backgroundRun=PlaybackPriority.shared.background;
    if (const bool.fromEnvironment('LTV_FIELD_AUDIT')) {
      phase='现场只读诊断：后续准备暂缓';
      searchTrace('smartQueue',{'reason':'field_audit_hold','revision':plan?.revision,'slots':slots});
      notifyListeners();return;
    }
    final p = plan;
    if(const bool.fromEnvironment('LTV_FIELD_EP11'))slots=slots.where((s)=>s=='1:11').toList();
    if (_suspended || p == null || slots.isEmpty) return;
    if(!_hasWorkSession){searchTrace('smartQueue',{'reason':'work_session_paused','revision':p.revision});return;}
    final revision = p.revision;
    final account = await service.quark.workspaceAccount();
    if (!identical(plan, p) || !p.accepts(account ?? '', revision)) return;
    final queueKey = '${store.profile}:${target.key}';
    final familyKey = jsonEncode(['family', p.account, target.key]);
    await _mergeFamily(p.account);
    if (!identical(plan, p) || !p.accepts(p.account, revision) || _suspended) return;
    final existing = service.serialTransfers[familyKey] ?? service.serialTransfers[queueKey];
    if (existing?.running == true) {
      error = '';
      phase = identical(batch,existing) ? '后台准备中' : '排队中：等待当前任务完成';
      notifyListeners();
      if (!identical(batch, existing)) {
        await existing!.completion;
        await _mergeFamily(p.account);
      }
      return;
    }
    if(target.contentType=='variety')slots=slots.where((s)=>s==p.target||s==_varietyAhead).toList();
    final inputs = <ShareFile>[];
    final slotFor = <String, String>{};
    final candidatesFor=<String,SmartCandidate>{};
    for (final slot in slots) {
      if (selectedMedia[slot] != null &&
          service.smartMediaPlaying(selectedMedia[slot]!.identity.id)) continue;
      final saved = selectedMedia[slot] == null && candidates[slot] == null
          ? await _savedCopy(p.account, slot) : null;
      final c = saved?.$2 ?? candidates[slot] ?? (backgroundRun ? _automaticCandidate(slot) : choices[slot]?.selected);
      final f = saved?.$1 ?? (c == null ? null : files[c.file]);
      // A saved copy never bound (selectedMedia empty) is still to be verified.
      if (f != null && (p.inputs[slot] != f.identity.id || (saved != null && selectedMedia[slot] == null))) {
        if (saved != null) {
          // Its earlier attempts failed at the check, not the save: a fresh verify gets fresh attempts.
          p.attempts.remove(f.identity.id);
          _precheckRecovery[f.identity.id]?.attemptBase = 0;
        }
        inputs.add(f);
        candidatesFor[f.identity.id]=c!;
        slotFor[f.identity.id] = slot;
      }
    }
    final startAttempts = {for (final f in inputs) f.identity.id: p.attempts[f.identity.id] ?? 0};
    final startStrikes = {for (final f in inputs) f.identity.id: _networkStrikes[f.identity.id]?.$2 ?? 0};
    late final SerialTransferBatch job;
    job = SerialTransferBatch(mayStart:()=>_hasWorkSession&&!_suspended&&identical(plan,p)&&p.revision==revision&&!p.cancelled,onOutcome: (f, state) async {
      if (!identical(plan, p)) return;
      searchTrace('smartQueueItem',{'revision':revision,'target':slotFor[f.identity.id],'state':state,'attempts':job.attempts[f.identity.id]??0});
      if (p.revision == revision) p.tasks[slotFor[f.identity.id]!] = state;
      final counted = (_precheckRecovery[f.identity.id]?.attemptBase ?? 0) + (job.attempts[f.identity.id] ?? 0);
      // A connection failure counts like any other; it is remembered so that a
      // whole-home outage, judged once every copy has failed, can take it back.
      // Attempts also move on intermediate states; the job's whole count is
      // charged to the network only when it ends on a connection failure.
      final added = counted - (startAttempts[f.identity.id] ?? 0);
      if (added > 0 && varietyNetworkStates.contains(state)) {
        final strike = _networkStrikes[f.identity.id];
        _networkStrikes[f.identity.id] = (strike?.$1 ?? NetworkHealth.shared.now(), (startStrikes[f.identity.id] ?? 0) + added);
      }
      p.attempts[f.identity.id] = counted;
      if (state == 'SHARE_NOT_FOUND' && !f.accountOwned) {
        service.deadShares.markDead(f.share.shareId);
        unawaited(service.deadShares.flush());
      }
      if (added > 0 && state != 'COMPLETED' && state != 'RECOVERED') {
        p.failedAt[f.identity.id] = NetworkHealth.shared.now();
      }
      if (state == 'ARCHIVE_PRECHECK_NETWORK') {
        (_precheckRecovery[f.identity.id] ??= PrecheckRecovery(_now())).failed(_now());
      }
      await _persist();
      notifyListeners();
    });
    batch = job;
    job.attempts.addAll(p.attempts.map((file, _) => MapEntry(file, _attemptCount(file))));
    if (inputs.isEmpty) return;
    service.serialTransfers[queueKey] = job;
    service.serialTransfers[familyKey] = job;
    try {
    await service.stopCleanup();
    await job.start(inputs, (f, segment) async {
      if (!await _accepts(p, revision)) {
        job.token.cancel();
        return;
      }
      final slot = slotFor[f.identity.id]!;
      final old = selectedMedia[slot],
          oldInput = p.inputs[slot],
          oldMedia = p.media[slot];
      var bindingCommitted=false;
      try {
        if(old!=null)upgradeStates[slot]='preparing';
        preparationStarted??=DateTime.now();
        phase = '保存和解压中';
        notifyListeners();
        final shared = _familyPrepared[(slot, f.identity.id)];
        if (shared == null) {
          await SerialArchiveAttempts.withLocalMaintenance(() =>
              QuarkWorkspace(service.quark, service.discoveryStorage)
                  .ensureWork(target.key, target.title, target.year, job.token));
        }
        ShareFile owned;
        if (shared != null) {
          owned = shared;
        } else if (f.name.toLowerCase().endsWith('.zip')) {
          final outcomes = await extractSerialArchives(
              service, target, [f], job.token,
              safeBatch: true);
          if (outcomes.length != 1)
            throw const PlaybackFailure('ARCHIVE_OUTPUT_PENDING');
          if (outcomes.single.failureKind != null)
            throw PlaybackFailure(outcomes.single.failureKind!);
          if (outcomes.single.state != 'COMPLETED' ||
              outcomes.single.videos.length != 1)
            throw const PlaybackFailure('ARCHIVE_OUTPUT_PENDING');
          owned = outcomes.single.videos.single;
        } else {
          owned = await SerialVideoSave(service.quark, service.discoveryStorage)
              .save(target, f, job.token, safeBatch: true);
        }
        if (!await _accepts(p, revision)) return;
        if (shared == null && !f.name.toLowerCase().endsWith('.zip')) {
          // Remember the saved copy: a check that cannot reach the CDN must not
          // send the next attempt back to a share that may have been deleted.
          await service.discoveryStorage.write(_savedKey(p.account, slot), {
            'input': serializeSerialFile(f),
            'candidate': candidatesFor[f.identity.id]!.toJson()});
        }
        if (target.contentType == 'movie' &&
            ReleaseSemantics.episode(owned.name))
          throw const PlaybackFailure('ARCHIVE_IDENTITY_WEAK');
        taskMetrics?.mark(f.name.toLowerCase().endsWith('.zip')?'archive_extracted':'cloud_saved',{'target':slot});
        phase = '媒体验证中';
        notifyListeners();
        if(backgroundRun || !_hasWorkSession) {
          await PlaybackPriority.shared.inBackground(()=>PlaybackPriority.shared.readOnly(job.token,
              ()=>service.mediaReadiness.prepare(service.quark,owned,job.token,readdressOnNetwork:target.contentType=='variety')));
        } else {
          await PlaybackPriority.shared.user(()=>service.mediaReadiness.prepare(service.quark,owned,job.token,readdressOnNetwork:target.contentType=='variety'));
        }
        job.token.check();
        if (!await _accepts(p, revision))
          throw const PlaybackFailure('CANCELLED');
        // Persist verified intent while the old playable binding is still authoritative.
        _publication={'verified':true,'revision':revision,'slot':slot,'input':f.identity.id,
          'media':serializeSerialFile(owned),'candidate':candidatesFor[f.identity.id]!.toJson(),'upgrade':old!=null};
        await _persist();
        if(!await _accepts(p,revision))return;
        final publishedMedia={..._localMedia(),slot:owned};
        final publishedInputs={...p.inputs,slot:f.identity.id};
        // One atomic binding-store write commits the new verified media; the journal repairs interrupted plan persistence.
        // Publish into the original logical work, keeping actual owned file identities.
        final binding = EpisodeSourceBinding(
            contentKey: target.key,
            kind: target.contentType,
            share: const ShareCandidate(
                shareId: 'owned', name: '智能准备', source: 'save-only'),
            directoryFid: 'smart:${target.key}',
            directoryPath: '智能准备',
            extracted: true,
            accountScope: p.account,
            confirmed: true,
            active: true,
            preparedRevision: revision,
            preparedSlots: {
              for (final e in publishedMedia.entries) e.value.identity.id: e.key
            },
            sourceArchives: files.values
                .where((f) =>
                    f.name.toLowerCase().endsWith('.zip') &&
                    publishedInputs.values.contains(f.identity.id))
                .toList(),
            snapshot:
                publishedMedia.values.map(EpisodeSnapshotFile.new).toList());
        final controller = SerialContentController(target, store,
            read: (_, __, ___, ____) async => const SerialDirectoryListing([]),
            search: (_, __) async => []);
        try {
          await controller.addExtracted(binding);
          bindingCommitted=true;
          await _forgetSaved(p.account, slot);
        } finally {
          controller.dispose();
        }
        if (!await _accepts(p, revision)) return;
        _localBeforeFamily.remove(slot);
        selectedMedia[slot]=owned;p.media[slot]=owned.identity.id;p.inputs[slot]=f.identity.id;
        _publication=null;
        preparedCandidates[slot]=candidatesFor[f.identity.id]!;
        upgradeStates[slot]=old!=null?'ready':'prepared';
        await _persist();
        _published.add(slot);
        try {
          await onPublished?.call(binding);
        } catch (_) {
          error = '媒体已准备，选集界面刷新暂失败，请重新进入';
        }
        if(slot==p.target)taskMetrics?.mark('target_playable',{'target':slot});
        phase = '下一集已准备';
        notifyListeners();
        if (owned.provenance != null && !const bool.fromEnvironment('LTV_FIELD_EP11')) {
          try {
            await SmartZipCleanup(service.quark, service.discoveryStorage)
                .clean(owned, p.account, target.key, job.token);
          } catch (_) {
            error = '媒体已准备，中转ZIP清理待核实';
          }
        }
      } catch (e) {
        if (!identical(plan, p) || p.revision != revision) rethrow;
        // A copy that answered but is not playable media is not kept for reuse.
        if (e is PlaybackFailure && !varietyNetworkStates.contains(e.kind) &&
            e.kind != 'CANCELLED') await _forgetSaved(p.account, slot);
        if(bindingCommitted) {
          _published.add(slot);phase='下一集已准备';error='已验证媒体已发布，状态持久化待核对';notifyListeners();return;
        }
        _publication=null;
        if(old!=null)upgradeStates[slot]='failed';
        if (old == null) {
          selectedMedia.remove(slot);
        } else {
          selectedMedia[slot] = old;
        }
        if (oldInput == null) {
          p.inputs.remove(slot);
        } else {
          p.inputs[slot] = oldInput;
        }
        if (oldMedia == null) {
          p.media.remove(slot);
        } else {
          p.media[slot] = oldMedia;
        }
        rethrow;
      }
    });
    } finally {
      if (identical(service.serialTransfers[familyKey], job)) {
        service.serialTransfers.remove(familyKey);
      }
    }
    if (job.outcomes.values.any((state) => state == 'COMPLETED' || state == 'RECOVERED')) {
      for (final peer in service.smartPreparations.values.toList()) {
        if (!identical(peer, this) && peer.target.key == target.key && peer.account == account) {
          unawaited(peer.restore().catchError((Object _) {}));
        }
      }
    }
    notifyListeners(); // Publish the executor's final running=false transition.
    final recoveredSlots = <String>[];
    if (identical(plan, p) && !p.cancelled && p.revision == revision) {
      final upgrades = <String, SmartCandidate>{};
      for (final slot in slots) {
        if (selectedMedia.containsKey(slot) && backgroundRun &&
            p.watch.confirmed && !p.manualChoices.containsKey(slot) &&
            p.tasks[slot] == 'NETWORK_TIMEOUT') {
          final attempted = candidatesFor.values.where((c) =>
              slotFor[c.file] == slot).firstOrNull;
          final next = _automaticCandidate(slot);
          if (attempted != null && next != null && next.file != attempted.file) {
            upgrades[slot] = next;
          }
        }
        if (_recoverMissingCandidate(slot)) recoveredSlots.add(slot);
      }
      if (upgrades.isNotEmpty && candidates.isEmpty && _hasWorkSession) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        if (identical(plan, p) && p.revision == revision && !p.cancelled) {
          final valid = upgrades.keys.where((slot) =>
              _automaticCandidate(slot)?.file == upgrades[slot]!.file).toList();
          await _run(valid, candidates: {for (final slot in valid) slot: upgrades[slot]!});
        }
      }
      if (recoveredSlots.isNotEmpty) {
        catalogueRevision++;
        await _persist();
        _schedule(recoveredSlots);
        return;
      }
    }
    if (identical(plan, p) &&
        p.revision == revision &&
        p.watch.confirmed &&
        !p.cancelled) {
      final remaining = _missing();
      if (remaining.isNotEmpty && remaining.any((s) => !slots.contains(s)))
        _schedule(remaining);
    }
  }

  void suspend() {
    _suspended = true;
    pageDiscovery.cancel();
    _discovery?.cancel();
    batch?.token.cancel();
  }

  void cancelFuture() {
    pageDiscovery.cancel();
    _discovery?.cancel();
    plan?.cancelFuture();
    unawaited(_persist().catchError((Object _) {}));
    notifyListeners();
  }
}
