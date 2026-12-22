import 'serial_mp3_eligibility.dart';
import 'serial_refresh_policy.dart';
import 'candidate_directory_display.dart';
import 'search_trace.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../models/content_item.dart';
import 'candidate_display_policy.dart';
import 'context_qualification.dart';
import 'episode_binding.dart';
import 'manual_episode_assignment.dart';
import 'episodic_parser.dart';
import 'resource.dart';
import 'serial_candidate_ranking.dart';
import 'pansou.dart';

typedef SerialDirectoryReader = Future<SerialDirectoryListing> Function(
    ShareCandidate, String, String, Cancellation);
typedef SerialDirectorySearch = Future<List<EpisodeSourceBinding>> Function(
    ContentItem, Cancellation);

class SerialContentController extends ChangeNotifier {
  final ContentItem content;
  final EpisodeBindingStore store;
  final DateTime Function()? refreshClock;
  final ManualEpisodeStore? manualStore;
  Map<String, ManualEpisodeAssignment> manualAssignments = {};
  bool manualReady = false, _manualSaving = false;
  String? manualError;
  Future<void>? _manualLoad;
  final SerialDirectoryReader read;
  final SerialDirectorySearch search;
  final Future<SerialDirectoryListing> Function(EpisodeSourceBinding, Cancellation)? readExtracted;
  final Future<List<EpisodeSourceBinding>> Function(ContentItem, Cancellation, void Function(EpisodeSourceBinding))? progressiveSearch;
  late final List<EpisodeSourceBinding> bindings = store.load(content.key);
  EpisodeSourceBinding? current;
  final _parents = <(EpisodeSourceBinding?,bool)>[];
  Future<SerialCandidateEvidence> Function(List<EpisodeSourceBinding>)? candidateEvidence;
  List<String>? _rankedCandidates;
  List<String>? _sourceCandidatesSnapshot;
  final _candidatePreviews=<String,EpisodeSourceBinding>{};
  EpisodeSourceBinding candidateDisplay(EpisodeSourceBinding b)=>hasSelection ? b : _candidatePreviews[b.identity] ?? b;
  late final Set<String> historicalIdentities;
  String resourceTab = 'live';
  String? currentAccount;
  final liveCandidates = <String, EpisodeSourceBinding>{};
  late final Map<String,String> verification = _loadVerification();
  String get _verificationKey=>'serial.verification.v1:${store.profile}:${content.key}';
  Map<String,String> _loadVerification() {try{return Map<String,String>.from(jsonDecode(store.prefs.getString(_verificationKey)??'{}'));}catch(_){return {};}}
  Future<void> _saveVerification() async {await store.prefs.setString(_verificationKey,jsonEncode(verification));}
  String verificationLabel(EpisodeSourceBinding b) => switch(verification[b.identity]) {'VALID'=>'目录已验证有效','INVALID'=>'明确失效','TEMPORARY'=>'暂时无法核实',_=>'待验证'};
  void markVerification(String identity,String state) {verification[identity]=state; _changed();}
  bool checkingHistory = false;
  Cancellation? _historyCheck;
  void selectResourceTab(String tab) { resourceTab = tab; current = null; raw = false; _changed(); }
  List<EpisodeSourceBinding> get resourceCandidates => resourceTab == 'live'
      ? liveCandidates.values.toList()
      : bindings.where((b) => resourceTab == 'owned' ? currentAccount!=null && b.accountScope==currentAccount && (b.extracted || b.snapshot.any((r) => r.file.accountOwned)) : (historicalIdentities.contains(b.identity)||b.confirmed) && !b.extracted && !b.snapshot.any((r) => r.file.accountOwned)).toList();
  Future<void> verifyHistory() async {
    if(checkingHistory) return;
    checkingHistory = true; final t = Cancellation(); _historyCheck = t; _changed();
    try {
      for(final b in List<EpisodeSourceBinding>.of(resourceCandidates)) {
        if(t.cancelled || _disposed) break;
        final item = Cancellation(); t.attach(item.cancel);
        try {
          final listing = await (b.extracted ? readExtracted!(b,item) : read(b.share,b.directoryFid,b.directoryPath,item)).timeout(const Duration(seconds:12));
          if(t.cancelled || _disposed) break;
          if(listing.complete) { b.refresh(listing); verification[b.identity] = 'VALID'; await store.save(content.key,bindings); }
          else { verification[b.identity] = 'TEMPORARY'; }
        } catch(e) {
          verification[b.identity] = e is PlaybackFailure && e.kind == 'LINK_BAD' ? 'INVALID' : 'TEMPORARY';
          if(e is PlaybackFailure && e.kind == 'AUTH_REQUIRED') { error=e.message; break; }
        } finally { t.detach(item.cancel); item.cancel(); }
        await _saveVerification(); _changed();
      }
    } finally { t.cancel(); checkingHistory=false; _historyCheck=null; _changed(); }
  }
  void _acceptCandidate(EpisodeSourceBinding incoming) {
    liveCandidates[incoming.identity] = incoming;
    if(!hasSelection) _candidatePreviews[incoming.identity]=incoming;
    final index=bindings.indexWhere((b)=>b.identity==incoming.identity);
    if(index<0) {bindings.add(incoming);return;}
    if(incoming.snapshot.isNotEmpty && incoming.share.password.isNotEmpty && incoming.share.password!=bindings[index].share.password) {
      bindings[index]=EpisodeSourceBinding.fromJson({...bindings[index].toJson(),'share':{...bindings[index].share.toJson(),'password':incoming.share.password}});
    }
    final previous=bindings[index];
    // Refresh unselected search previews only. Confirmed/active/extracted
    // binding identities and snapshots stay authoritative and untouched.
    if(!hasSelection && !previous.confirmed && !previous.active && !previous.extracted)
      bindings[index]=incoming;
  }
  String? _recommended;
  bool _candidateNavigationStarted=false;
  void freezeCandidateOrder()=>_candidateNavigationStarted=true;
  String get _selectionResetKey=>'serial.selection-reset.v1:${jsonEncode([store.profile,content.key])}';
  bool get hasSelection=>manualKind!='tv' || store.prefs.getBool(_selectionResetKey)!=true &&
      (bindings.any((b)=>b.confirmed) || manualAssignments.isNotEmpty);
  String? get recommendedIdentity=>!hasSelection && !loading ? _recommended : null;
  String get navigationKey=>'${current?.identity ?? 'sources'}:$raw';
  Cancellation? _work;
  EpisodeSourceBinding? _refreshingBinding;
  bool loading = false, raw = false, _disposed = false;
  String? error;
  bool searched = false;
  String? lastPlayedUnit;
  SerialContentController(this.content, this.store,
      {required this.read, required this.search, this.progressiveSearch, this.readExtracted, this.manualStore, this.refreshClock}) {
    historicalIdentities=bindings.map((b)=>b.identity).toSet();
    current = bindings.where((b) => b.active && b.confirmed).firstOrNull;
    manualReady = manualStore == null;
  }
  String get manualKind => content.contentType == 'variety' ? 'variety' : 'tv';
  Future<void> loadManual() => _manualLoad ??= _loadManual();
  Future<void> _loadManual() async {
    try {
      manualAssignments = await manualStore?.load(content.key, manualKind) ?? {};
      manualReady = true;
    } catch (_) {
      manualError = '人工指定记录读取失败，已暂停选集播放；请保留数据后重试';
    }
    _changed();
  }
  Future<void> assignEpisodes(List<ManualEpisodeAssignment> rows) async {
    await loadManual();
    if (!manualReady || _manualSaving || manualStore == null) throw StateError('人工指定记录暂不可用');
    final keys = <String>{};
    for (final row in rows) {
      row.validate(content.key, manualKind);
      if (!keys.add(row.key)) throw StateError('同一批次不能指定到同一集');
    }
    final next = {...manualAssignments, for(final row in rows) row.key:row};
    _manualSaving = true;
    try {
      await manualStore!.save(content.key, manualKind, next);
      manualAssignments = next;
      _changed();
    } finally { _manualSaving = false; }
  }
  Future<void> cancelAssignment(String key) async {
    await loadManual();
    if (!manualReady || _manualSaving || manualStore == null) throw StateError('人工指定记录暂不可用');
    final next = {...manualAssignments}..remove(key);
    _manualSaving = true;
    try {
      await manualStore!.save(content.key, manualKind, next);
      manualAssignments = next;
      _changed();
    } finally { _manualSaving = false; }
  }
  EpisodeSourceBinding? get presentationBinding {
    if(manualKind=='tv' && store.prefs.getBool(_selectionResetKey)==true) return null;
    final active = bindings.where((b)=>b.active && b.confirmed).firstOrNull;
    if (active != null) return active;
    if (manualAssignments.isEmpty) return null;
    return EpisodeSourceBinding(contentKey:content.key,kind:manualKind,
      share:manualAssignments.values.first.file.share,directoryFid:'manual:${content.key}',
      directoryPath:'人工指定',confirmed:true,userConfirmed:true,active:true);
  }
  EpisodeProjection projection(EpisodeSourceBinding b, {Set<String> verifiedVideos=const {},Set<String> directoryMp3Candidates=const {}}) {
    final proven=verifiedVideos.where((id)=>b.snapshot.any((r)=>r.file.identity.id==id && candidateNeedsLocalVideoProof(r.file))).toSet();
    final original=EpisodeProjection.fromBinding(b,verifiedVideos:proven,directoryMp3Candidates:directoryMp3Candidates);
    if (!b.active || !b.confirmed) return original;
    final projected=applyManualEpisodes(b,original,manualAssignments.values);
    // Complete the display projection, not the logical episode parser. Native
    // raw videos and individually proven nonstandard videos share one list.
    // RAW_DISPLAY keeps exact local progress identity; names only order labels.
    final displayed=projected.units.expand((u)=>u.resources)
        .map((r)=>r.file.identity.id).toSet();
    final rescued={for(final r in projected.raw)
      if(!r.file.directory &&
        (b.kind=='tv' && r.file.isVideo || proven.contains(r.file.identity.id) || directoryMp3Candidate(r.file,directoryMp3Candidates)) &&
        !displayed.contains(r.file.identity.id)) r.file.identity.id:r}.values.toList();
    final rescuedIds=rescued.map((r)=>r.file.identity.id).toSet();
    final remainingRaw=projected.raw.where((r)=>
        !rescuedIds.contains(r.file.identity.id) && !displayed.contains(r.file.identity.id)).toList();
    if (rescued.isEmpty) return remainingRaw.length==projected.raw.length
        ? projected : EpisodeProjection(projected.units,remainingRaw);
    final units=[...projected.units,for(final r in rescued)
      EpisodeUnit(const EpisodeLocator(confidence:EpisodeConfidence.unknown,
        scheme:'unknown',reason:'RAW_DISPLAY'),[r],localKey:'raw:${r.file.identity.id}')];
    units.sort((a,b){
      final season=(a.locator.season ?? -1).compareTo(b.locator.season ?? -1);
      if(season!=0) return season;
      final an=a.locator.episodes.firstOrNull ?? suggestedEpisode(a.resources.first.file) ?? 100000;
      final bn=b.locator.episodes.firstOrNull ?? suggestedEpisode(b.resources.first.file) ?? 100000;
      return an.compareTo(bn);
    });
    return EpisodeProjection(units,remainingRaw);
  }
  CandidateDisplayPreset get preset => CandidateDisplayPreferences.load(
      store.prefs, content.contentType == 'variety' ? 'variety' : 'tv');
  bool _title(String text) => ContextQualifier.titles(content)
      .any((t) => ContextQualifier.titleMatch(t, text));
  bool _conflict(EpisodeSourceBinding b) {
    final expected = content.providerIds['imdb'];
    final ids = RegExp(r'(?<![a-z0-9])tt\d{6,10}(?!\d)', caseSensitive: false)
        .allMatches('${b.share.name}\n${b.directoryPath}')
        .map((m) => m[0]!.toLowerCase())
        .toSet();
    return expected != null &&
        ids.isNotEmpty &&
        !ids.contains(expected.toLowerCase());
  }

  SerialCandidateEvidence _directoryAdmission = const SerialCandidateEvidence();
  String? _displaySignature;
  List<EpisodeSourceBinding> _displayCandidates() {
    final eligible = bindings.where((b) {
        if (b.confirmed || b.extracted) return true;
        final projection = EpisodeProjection.fromBinding(b,directoryMp3Candidates:_directoryAdmission.directoryMp3Candidates);
        final title = _title('${b.share.name}\n${b.directoryPath}');
        return content.contentType == 'variety'
            ? VarietyCandidateDisplayPolicy.admit(preset,
                titleEvidence: title,
                issueEvidence: projection.units.any((u) =>
                    ['date', 'issue', 'special'].contains(u.locator.scheme)),
                conflict: _conflict(b))
            : TvCandidateDisplayPolicy.admit(preset,
                titleEvidence: title,
                episodeEvidence:
                    projection.units.any((u) => u.locator.episodes.isNotEmpty),
                conflict: _conflict(b));
      }).toList();
    final displayed=compactDirectoryCandidates(eligible);
    final signature=displayed.map((b)=>b.identity).join('|')+':${eligible.length}';
    if(signature!=_displaySignature){
      _displaySignature=signature;
      searchTrace('serialCandidateDisplay',{'title':content.title,'inputBindings':bindings.length,'eligible':eligible.length,'displayed':displayed.length,'folded':eligible.length-displayed.length});
    }
    return displayed;
  }
  List<EpisodeSourceBinding> get candidates {
    if(_sourceCandidatesSnapshot!=null && !loading) {
      final existing={for(final b in bindings) b.identity:b};
      return [for(final id in _sourceCandidatesSnapshot!) if(existing[id]!=null) existing[id]!];
    }
    final rows=_displayCandidates();
    if(hasSelection || _rankedCandidates==null || loading) return rows;
    final order={for(var i=0;i<_rankedCandidates!.length;i++) _rankedCandidates![i]:i};
    rows.sort((a,b)=>(order[a.identity] ?? 100000).compareTo(order[b.identity] ?? 100000));
    return rows;
  }
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  SerialRefreshPolicy? get refreshPolicy {
    final b=current;
    if(b==null || b.extracted || !b.confirmed || !b.active || b.kind!='tv') return null;
    return SerialRefreshPolicy(store.prefs,store.profile,content.key,b.identity,clock:refreshClock);
  }
  Future<void> checkDaily() async {
    if(loading || _disposed) return;
    try { if(refreshPolicy?.due==true) await refresh(automatic:true); }
    catch(_) { error='自动检查状态不可用，可手动刷新'; _changed(); }
  }
  Future<void> setTrackingMode(String mode) async {
    await refreshPolicy?.setMode(mode); _changed();
  }
  Future<void> start() async {
    if(manualStore!=null) await loadManual();
    await ContextQualifier.load();
    if (_disposed) return;
    if (current != null && _work == null) {
      if(current!.directoryFid=='smart:${content.key}') {
        // The preparation owner publishes this exact owned-media manifest.
        // Opening the detail must not re-list every saved parent directory.
        error=null;_changed();
      } else if(current!.extracted || current!.kind != 'tv') await refresh(); else await checkDaily();
    }
  }

  Cancellation _begin() {
    _work?.cancel();
    final t = Cancellation();
    _work = t;
    loading = true;
    error = null;
    _changed();
    return t;
  }

  bool _valid(Cancellation t) =>
      !_disposed && !t.cancelled && identical(t, _work);
  List<EpisodeSourceBinding> baselineSearchCandidates = [];
  Future<void> discover() async {
    final t = _begin();
    baselineSearchCandidates = [];
    liveCandidates.clear(); resourceTab = 'live';
    _directoryAdmission = const SerialCandidateEvidence();
    _rankedCandidates=null;
    _sourceCandidatesSnapshot=null;
    _candidatePreviews.clear();
    _recommended=null;
    _candidateNavigationStarted=false;
    searched = true;
    final limit = Timer(const Duration(seconds: 40), t.cancel);
    try {
      final rows = progressiveSearch == null ? await search(content, t) : await progressiveSearch!(content, t, (b) {
        if (!_valid(t)) return;
        _acceptCandidate(b);
        _changed();
      });
      t.check();
      if (!_valid(t)) return;
      for (final b in rows) {
        _acceptCandidate(b);
      }
      if(!hasSelection && content.contentType=='tv') {
        // Admission must be available before the existing display policy runs;
        // otherwise strict filtering can hide an eligible MP3-only directory.
        final pool=bindings.map(candidateDisplay).toList();
        var evidence=const SerialCandidateEvidence();
        try {evidence=await candidateEvidence?.call(pool).timeout(const Duration(milliseconds:400)) ?? evidence;} catch(_) {}
        if(!_valid(t)) return;
        _directoryAdmission=evidence;
        final displayed=_displayCandidates().map(candidateDisplay).toList();
        final ranked=orderSerialCandidates(displayed,evidence:evidence);
        if(!_candidateNavigationStarted) _rankedCandidates=ranked.map((r)=>r.binding.identity).toList();
        _recommended=ranked.isNotEmpty && ranked.first.recommendable ? ranked.first.binding.identity : null;
        // Incomplete supplemental directories cannot remove an original green recommendation.
        if (_recommended == null && baselineSearchCandidates.isNotEmpty) {
          final original=orderSerialCandidates(baselineSearchCandidates,evidence:evidence);
          if(original.isNotEmpty && original.first.recommendable && displayed.any((b)=>b.identity==original.first.binding.identity)) {
            _recommended=original.first.binding.identity;
          }
        }
      }
      await store.save(content.key, bindings);
    } catch (e) {
      if (!_disposed && identical(t, _work))
        error = t.cancelled ? '搜索已停止，可重试' : e is PlaybackFailure && e.kind == 'AUTH_REQUIRED' ? '请先登录夸克，再重试搜索' : '来源或目录连接暂时失败，可重试；已绑定内容保留';
      searchTrace('serialSearchFailure', {'title': content.title, 'kind': e is PlaybackFailure ? e.kind : e.runtimeType.toString()});
    } finally {
      limit.cancel();
      if (!_disposed && identical(t, _work)) {
        try { await store.save(content.key, bindings); }
        catch (_) { if (!_disposed) error = '目录状态保存暂失败，保留当前选集'; }
        finally { loading = false; _changed(); }
      }
    }
  }

  Future<void> openDirectory(ShareCandidate share, String fid, String path,
      {bool push = false}) async {
    final previous = current;
    final existing = bindings
        .where((v) => v.share.shareId == share.shareId && v.directoryFid == fid)
        .firstOrNull;
    final b = existing ??
        EpisodeSourceBinding(
            contentKey: content.key,
            kind: content.contentType == 'variety' ? 'variety' : 'tv',
            share: share,
            directoryFid: fid,
            directoryPath: path);
    if (existing == null) bindings.add(b);
    if (push && (manualKind=='tv' || previous!=null)) _parents.add((previous,raw));
    current = b;
    raw = false;
    _changed();
    await refresh();
  }

  Future<void> view(EpisodeSourceBinding binding) async {
    final existing=bindings.where((b)=>b.identity==binding.identity).firstOrNull;
    if(existing!=null) binding=existing;
    else bindings.add(binding);
    if(manualKind=='tv' && _sourceCandidatesSnapshot==null) {
      final displayed=candidates;
      if(displayed.any((b)=>b.identity==binding.identity))
        _sourceCandidatesSnapshot=displayed.map((b)=>b.identity).toList();
    }
    _parents.clear();
    if(manualKind=='tv') _parents.add((null,false));
    current = binding;
    raw = false;
    _changed();
    await refresh();
  }

  Future<void> refresh({bool automatic=false}) async {
    final b = current;
    if (b == null || (loading && identical(_refreshingBinding,b))) return;
    _refreshingBinding=b;
    final policy=refreshPolicy;
    final t = _begin();
    final limit = Timer(const Duration(seconds: 12), t.cancel);
    try {
      final listing = b.extracted
          ? await readExtracted!(b, t)
          : await read(b.share, b.directoryFid, b.directoryPath, t);
      t.check();
      if (!_valid(t) || !identical(current, b)) return;
      // Automatic following never introduces or updates archive entries.
      // Preserve existing ZIP references exactly for the manual rescue flow.
      final oldArchives={for(final row in b.snapshot) if(RegExp(r'\.(zip|rar|7z)$',caseSensitive:false).hasMatch(row.file.name)) row.file.identity.id:row};
      final mergedListing=automatic ? SerialDirectoryListing({for(final file in listing.files) if(!RegExp(r'\.(zip|rar|7z)$',caseSensitive:false).hasMatch(file.name)) file.identity.id:file}.values.toList(),complete:listing.complete) : listing;
      b.refresh(mergedListing);
      if(automatic) {
        b.snapshot=[for(final row in b.snapshot) if(!oldArchives.containsKey(row.file.identity.id)) row,...oldArchives.values];
      }
      final units = EpisodeProjection.fromBinding(b).units;
      final localYear = ContextQualifier.years(b.directoryPath);
      final yearCompatible =
          localYear.isEmpty || localYear.contains(int.tryParse(content.year));
      // Episode recognition never suffices for show binding. Require both title
      // contexts, an entire coherent acquired directory and no explicit ID veto.
      if (content.contentType!='tv' && !b.extracted && !b.confirmed &&
          _title(b.share.name) &&
          _title(b.directoryPath) &&
          ContextQualifier.norm(content.title).length >= 4 &&
          yearCompatible &&
          !_conflict(b) &&
          listing.complete &&
          units.length >= 2 &&
          units.every((u) => u.locator.structured) &&
          !EpisodeProjection.fromBinding(b).raw.any((r) =>
              r.file.isVideo &&
              EpisodicParser.parse(r.file, kind: b.kind).scheme != 'extra')) {
        store.confirm(bindings, b,
            user: false,
            activate: !bindings.any((v) => v.active && v.confirmed));
      }
      await store.save(content.key, bindings);
      if(_valid(t) && identical(current,b)) { await policy?.result(listing.complete); }
    } catch (e) {
      if(_valid(t) && identical(current,b)) { try {await policy?.result(false);} catch(_) {} }
      if (!_disposed && identical(t, _work)) {
        error = b.extracted ? '个人网盘核对暂未完成 · 已保存选集仍可尝试播放' : '原始分享目录刷新暂不可用 · 保留上次目录';
        searchTrace('serialDirectoryRefresh',{'owned':b.extracted,'failure':e is PlaybackFailure?e.kind:e.runtimeType.toString(),'retainedFiles':b.snapshot.length});
      }
    } finally {
      limit.cancel();
      if (!_disposed && identical(t, _work)) {
        try { await store.save(content.key, bindings); }
        catch (_) { if (!_disposed) error = '目录状态保存暂失败，保留当前选集'; }
        finally { loading = false; _changed(); }
      }
    }
  }

  Future<EpisodeSourceBinding> addExtracted(EpisodeSourceBinding b, {Set<String> checkedArchiveIds = const {}}) async {
    b = EpisodeSourceBinding.fromJson(b.toJson());
    final previous = bindings.where((old) => old.identity == b.identity).firstOrNull;
    if (previous != null) {
      b.confirmed = previous.confirmed;
      b.userConfirmed = previous.userConfirmed;
      b.active = previous.active;
      b.provenance = previous.provenance;
      final present = b.snapshot.map((r)=>r.file.identity.id).toSet();
      final previousSlots={...previous.preparedSlots};
      if(b.directoryFid=='smart:${content.key}') {
        for(final u in EpisodeProjection.fromBinding(previous).units) {
          final anchor=u.resources.map((r)=>previous.preparedSlots[r.file.identity.id]).whereType<String>().firstOrNull;
          if(anchor!=null)for(final r in u.resources)previousSlots[r.file.identity.id]=anchor;
        }
      }
      for (final old in previous.snapshot) {
        if (present.contains(old.file.identity.id)) continue;
        final oldSlot=previousSlots[old.file.identity.id];
        if(b.directoryFid=='smart:${content.key}' && oldSlot!=null && b.preparedSlots.values.contains(oldSlot))continue;
        // A returned outcome is not proof of complete enumeration or deletion.
        b.snapshot.add(old);
      }
      b = EpisodeSourceBinding.fromJson({...b.toJson(), 'preparedSlots':{for(final row in b.snapshot) if((b.preparedSlots[row.file.identity.id]??previousSlots[row.file.identity.id])!=null) row.file.identity.id:b.preparedSlots[row.file.identity.id]??previousSlots[row.file.identity.id]}, 'sourceArchives':
        {for(final a in [...previous.sourceArchives,...b.sourceArchives]) a.identity.id:a}
          .values.map(serializeSerialFile).toList()});
    }
    final merged = unifyExtractedBindings([b, ...bindings.where((r)=>r.identity != b.identity)]);
    await store.save(content.key, merged);
    bindings..clear()..addAll(store.load(content.key));
    if (current != null) {
      final selected = current!;
      final origin = extractedSourceKey(selected);
      current = bindings.where((r)=>r.identity == selected.identity).firstOrNull ??
        bindings.where((r)=>origin != null && extractedSourceKey(r)==origin &&
          r.accountScope==selected.accountScope).firstOrNull ?? selected;
    }
    if (!_disposed) _changed();
    return bindings.firstWhere((r)=>r.identity == b.identity);
  }

  /// Background preparation saves bindings through its own controller; a page
  /// that stays open re-reads them so its episode grid follows each publish.
  bool syncStored() {
    if (_disposed) return false;
    final fresh = store.load(content.key);
    String key(List<EpisodeSourceBinding> rows) =>
        jsonEncode(rows.map((r) => r.toJson()).toList());
    if (key(fresh) == key(bindings)) return false;
    bindings..clear()..addAll(fresh);
    if (current != null) {
      final selected = current!;
      final origin = extractedSourceKey(selected);
      current = bindings.where((r)=>r.identity == selected.identity).firstOrNull ??
        bindings.where((r)=>origin != null && extractedSourceKey(r)==origin &&
          r.accountScope==selected.accountScope).firstOrNull ?? selected;
    }
    _changed();
    return true;
  }

  Future<void> confirmCurrent() async {
    final b = current;
    if (b == null || loading || b.lastRefresh == null || _conflict(b)) return;
    store.confirm(bindings, b, user: true);
    await store.save(content.key, bindings);
    if(manualKind=='tv') await store.prefs.setBool(_selectionResetKey,false);
    _changed();
  }

  Future<void> activate(EpisodeSourceBinding b) async {
    if (!b.confirmed) return;
    for (final row in bindings) row.active = identical(row, b);
    await store.save(content.key, bindings);
    if(manualKind=='tv') await store.prefs.setBool(_selectionResetKey,false);
    await view(b);
  }

  void showSources() {
    _work?.cancel();
    _work=null;
    loading = false;
    error = null;
    current = null;
    raw = false;
    _parents.clear();
    _changed();
  }

  bool back() {
    _work?.cancel();
    _work=null;
    loading = false;
    error = null;
    if(manualKind!='tv') {
      if(raw) {raw=false;_changed();return true;}
      if(_parents.isNotEmpty) {current=_parents.removeLast().$1;_changed();return true;}
      if(current!=null && !current!.active) {
        current=bindings.where((b)=>b.active && b.confirmed).firstOrNull;
        _changed();return true;
      }
      return false;
    }
    if (_parents.isNotEmpty) {
      final previous=_parents.removeLast();
      current=previous.$1;
      raw=previous.$2;
      _changed();
      return true;
    }
    if (raw) {
      raw=false;
      _changed();
      return true;
    }
    if (current != null) {
      current = null;
      _changed();
      return true;
    }
    return false;
  }

  Future<void> releaseSelection() async {
    final oldReset=store.prefs.getBool(_selectionResetKey);
    final oldActive={for(final b in bindings) b.identity:b.active};
    if(!await store.prefs.setBool(_selectionResetKey,true)) throw StateError('解除选源记录保存失败');
    for(final b in bindings) b.active=false;
    try {await store.save(content.key,bindings);}
    catch(_) {
      for(final b in bindings) b.active=oldActive[b.identity] ?? b.active;
      if(oldReset==null) {await store.prefs.remove(_selectionResetKey);}
      else {await store.prefs.setBool(_selectionResetKey,oldReset);}
      rethrow;
    }
    _recommended=null;
    _rankedCandidates=null;
    _sourceCandidatesSnapshot=null;
    showSources();
  }

  @override
  void dispose() {
    _disposed = true;
    _historyCheck?.cancel();
    _work?.cancel();
    super.dispose();
  }
}

