import '../playback/search_trace.dart';
import '../playback/playback_priority.dart';
import 'preparation_progress.dart';
import 'variety_catalogue.dart';
import 'readonly_resource_directory.dart';
import 'tv_focus_geometry.dart';
import 'smart_start_dialog.dart';
import 'next_episode_dialog.dart';
import '../playback/smart_preparation_service.dart';
import '../playback/smart_preparation.dart';
import '../playback/serial_transfer_batch.dart';
import 'serial_transfer_page.dart';
import '../playback/serial_mp3_eligibility.dart';
import '../playback/serial_directory_supplement.dart';
import 'ui_style.dart';
import 'dart:async';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../models/content_item.dart';
import '../providers/personalization.dart';
import '../playback/playback_controller.dart';
import '../playback/playback_end.dart';
import '../playback/serial_content_controller.dart';
import '../playback/serial_candidate_ranking.dart';
import '../playback/serial_playback.dart';
import '../playback/serial_progress.dart';
import '../playback/serial_progress_association.dart';
import '../playback/movie_watch_state.dart';
import '../playback/episode_binding.dart';
import '../playback/resource.dart';
import '../playback/pansou.dart';
import '../playback/search_provider.dart';
import '../playback/archive_rescue.dart';
import '../playback/scope_unknown_recovery.dart';
import '../playback/candidate_display_policy.dart';
import 'tv_tile.dart';
import 'serial_manual_rescue.dart';
import 'episode_display_label.dart';
import '../playback/manual_episode_assignment.dart';
import 'manual_episode_assignment_page.dart';

/// Scoped to one show and its selected directories; no movie session, global
/// library scan or episode pre-signing.
class SerialContentPage extends StatefulWidget {
  final ContentItem content;
  final bool embedded;
  final bool detailPresentation;
  final bool startController;
  final bool autoDiscover;
  final SerialContentController? controller;
  final Future<void> Function(ShareFile)? playFile;
  final VoidCallback? onLibrarySearch;
  final FocusNode? libraryFocus;
  final VoidCallback? onBack;
  final Widget? secondaryActions;
  final FocusNode? aboveFocus, leftFocus, primaryFocus;
  const SerialContentPage(
      {super.key,
      required this.content,
      this.controller,
      this.playFile,
      this.embedded = false,
      this.detailPresentation = false,
      this.startController = true,
      this.autoDiscover = false,
      this.onLibrarySearch,
      this.libraryFocus,
      this.onBack,
      this.secondaryActions,
      this.aboveFocus,
      this.leftFocus,
      this.primaryFocus});
  @override
  State<SerialContentPage> createState() => _SerialContentPageState();
}

class _SerialContentPageState extends State<SerialContentPage> with WidgetsBindingObserver {
  late final SerialContentController model;
  SmartPreparationService? smart;
  // Discovery publishes a status per source/directory; coalesce those into at
  // most one page rebuild per 150ms instead of a full rebuild per event.
  Timer? _smartRebuild;
  void _smartChanged(){
    if(!mounted || _smartRebuild!=null)return;
    _smartRebuild=Timer(const Duration(milliseconds:150),(){
      _smartRebuild=null;
      if(mounted){model.syncStored();setState(_clearAwaitedNext);unawaited(_reconcilePreparedProgress());}
    });
  }
  Future<void> _publishPrepared(EpisodeSourceBinding binding) async {
    if(mounted){await model.addExtracted(binding);await _reconcilePreparedProgress();}
  }

  static const _archiveNotice='这一集的最佳版本是压缩包，要先转存并在线解压，约半分钟，好了自动播放';
  /// The zip episode the viewer chose to watch; it opens once it is unpacked.
  String? _playWhenReady;
  String? _archiveSlot;
  void _clearAwaitedNext(){
    final current=smart,unpacking=_archiveSlot;
    if(unpacking!=null && current!=null &&
        (current.selectedMedia.containsKey(unpacking) || current.error.isNotEmpty)){
      if(_playError==_archiveNotice)_playError=null;
      _archiveSlot=null;
    }
    final next=_awaitedNext;
    if(next==null || smart?.selectedMedia.containsKey(next)!=true)return;
    if(_playError?.startsWith('下一集还没有准备好')==true)_playError=null;
    _awaitedNext=null;
  }

  bool _workVisible(){
    if(!mounted)return false;
    final route=ModalRoute.of(context);
    return route?.isCurrent ?? true;
  }
  bool _discoveryVisible = false, _readForeground = true;
  @override void didChangeDependencies(){
    super.didChangeDependencies();
    final visible = _readForeground && (ModalRoute.of(context)?.isCurrent ?? true);
    if (visible) smart?.attachView(this,isVisible:_workVisible);
    else smart?.detachView(this);
    if (visible && !_discoveryVisible && smart != null && widget.content.contentType != 'variety') {
      final current = smart!;
      unawaited(current.discoverIfDue(this,requirePlan:true).catchError((Object _) {}));
    }
    _discoveryVisible = visible;
  }
  bool _repairingProgress=false;
  Future<void> _reconcilePreparedProgress() async {
    if(!mounted||_repairingProgress||smart?.plan==null)return;
    _repairingProgress=true;
    try {
      final watch=context.read<MovieWatchStateStore>();
      for(final b in model.bindings.where((b)=>b.directoryFid=='smart:${widget.content.key}'&&b.accountScope==smart!.plan!.account)) {
        for(final u in _project(b).units) {
          if(u.resources.isEmpty)continue;
          final progress=SerialProgressContext.forFile(profile:model.store.profile,content:widget.content,
              file:u.resources.first.file,binding:b,unit:u);
          await watch.inheritPreparedProgress(progress,u.resources.map((r)=>r.file.identity.id).toSet());
        }
      }
    } catch(_){if(mounted)setState(()=>_playError='进度关联暂未完成，已保留原记录');} finally {_repairingProgress=false;}
  }

  String _coverage(SmartCandidate c){
    final slots={for(final e in smart!.choices.entries)if([e.value.selected,...e.value.backups].any((r)=>r.source==c.source))e.key};
    final numbers=slots.map((s)=>int.tryParse(s.split(':').last)).whereType<int>().toList()..sort();
    final total=RegExp(r'(?:全|共|更至|更|更新至)\s*(\d+)集').firstMatch(c.label)?[1];
    final declared=int.tryParse(total??'');
    final missing=declared==null?<int>[]:[for(var i=1;i<=declared;i++)if(!numbers.contains(i))i];
    return '已识别覆盖 ${numbers.isEmpty?slots.length:numbers.join('、')} ${widget.content.contentType=='variety'?'期/段':'集'}'
      '${!c.complete?'；目录未读全，缺集未知':declared!=null?'；按目录声明${declared}集，未识别：${missing.isEmpty?'无':missing.join('、')}':'；未取得可信总数，缺集未知'}';
  }
  Future<void> _resourceDetails({String? slot,EpisodeSourceBinding? binding,EpisodeUnit? unit,bool backup=false}) async {
    final current=smart,choice=current?.choices[slot??current.plan?.target];
    final media=current?.selectedMedia[slot??current.plan?.target];
    final options=choice==null?<SmartCandidate>[]:[if(!backup)choice.selected,...choice.backups];
    final focus=FocusManager.instance.primaryFocus;
    final progress=unit!=null&&binding!=null?_progressFor(unit.resources.first.file,unit:unit,binding:binding):null;
    final watch=context.read<MovieWatchStateStore>();
    final action=await showDialog<String>(context:context,builder:(ctx)=>SimpleDialog(title:Text('资源详情 · ${slot==null?'当前来源':SmartSlots.label(slot)}'),children:[
      if(current!=null && slot!=null && current.upgradeStatus(slot).isNotEmpty)Padding(padding:const EdgeInsets.all(12),child:Text(current.upgradeStatus(slot))),
      if(media!=null)Padding(padding:const EdgeInsets.all(12),child:Text('当前云端媒体：${media.name} · ${(media.size/1073741824).toStringAsFixed(2)} GiB\n文件身份、Range及媒体前缀已通过准备验证；未取得HDR/DV码流验证。')),
      if(options.isEmpty&&unit!=null)for(final r in unit.resources)Padding(padding:const EdgeInsets.all(12),child:Text('${r.file.name} · ${(r.file.size/1073741824).toStringAsFixed(2)} GiB\n真实云端文件；未取得HDR/DV码流验证')),
      for(final c in options)TvTile(autofocus:c==options.first,onPressed:(){final original=current?.files[c.file];if(original==null)return;showDialog<void>(context:ctx,builder:(_)=>ReadonlyResourceDirectory(selected:original,read:(share,fid,path,t)async{try{return await current!.service.quark.listSerialDirectory(share,fid,path,t,maxPages:4);}on PlaybackFailure catch(e){if(e.kind=='SHARE_NOT_FOUND')unawaited(current!.noteGoneShare(share.shareId));rethrow;}}));},child:Padding(padding:const EdgeInsets.all(12),child:Text(
        '${media!=null && current?.plan?.inputs[slot??current.plan?.target]==c.file?'当前已准备来源':choice?.selected==c?'首选候选（准备后才替换）':'备用候选'} · ${current?.files[c.file]?.share.name??'目录资源'}\n'
        '${c.label}\n点击浏览原始目录（只读）\n${(c.bytes/1073741824).toStringAsFixed(2)} GiB · ${c.zip?'ZIP':'直接视频'} · ${c.width>0?'API宽度 ${c.width}':'名称分辨率 ${c.resolution}'}\n'
        '分支声明：${c.qualityDeclaration}（不是码流验证）\n'
        '${_coverage(c)}\n'
        '${c.low?'临时低码 · ':''}${choice?.awaitingUpgrade==true?'等待更高质量':'当前质量状态已记录'} · 尚未取得HDR/DV码流验证'))),
      if(progress!=null && !progress.logical && binding?.kind=='tv' && unit!.resources.first.file.isVideo)
        SimpleDialogOption(onPressed:()=>Navigator.pop(ctx,'confirmWatched'),child:const Text('确认集号并标记已看')),
      if(progress!=null)SimpleDialogOption(onPressed:()async{try{await watch.markSerial(progress,!watch.isSerialWatched(progress));if(ctx.mounted)Navigator.pop(ctx);}catch(_){if(ctx.mounted)ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content:Text('保存失败，原状态保留')));}},child:Text(watch.isSerialWatched(progress)?'取消已看':'标记已看')),
      SimpleDialogOption(onPressed:()=>Navigator.pop(ctx),child:const Text('返回')),
    ]));
    if(action=='confirmWatched' && mounted) {
      await _confirmEpisodeWatched(binding!,unit!.resources.first);
    }
    if(mounted&&focus?.context!=null)focus!.requestFocus();
  }
  Future<void> _prepareSmart({String? slot,bool backup=false}) async {
    try {if(backup) {await smart?.useBackup();} else {await smart?.prepare(slot:slot);}}
    catch(e){if(mounted)setState(()=>_playError=e is PlaybackFailure?e.message:'准备暂未完成，可稍后重试');}
  }
  /// Opens the unpacked episode, unless the viewer has gone elsewhere meanwhile.
  Future<void> _playUnpacked(SmartPreparationService current, String slot) async {
    if (_playWhenReady != slot) return;
    await current.batch?.completion;
    final file = current.selectedMedia[slot];
    if (!mounted || _playWhenReady != slot) return;
    _playWhenReady = null;
    // It will not open by itself any more, so the page no longer says so.
    if (_playError == _archiveNotice) setState(() => _playError = null);
    if (file == null || _playing || !_readForeground || !identical(smart, current) || !_workVisible()) return;
    final binding = _bindingOf(current, file), unit = _unitAt(binding, slot);
    final row = unit?.resources.where((r) => r.file.identity.id == file.identity.id).firstOrNull;
    await play(row ?? EpisodeSnapshotFile(file), unit: unit?.key, episodeUnit: unit, binding: binding);
  }
  /// Starts the chosen episode's save. A non-zip copy also plays straight
  /// from the share at once; a zip copy has to be saved and unpacked first.
  Future<void> _startSmart(SmartPreparationService current, String slot) async {
    final direct = current.directPlayable(slot);
    _playWhenReady = null;
    if (direct == null) {
      if (current.waitsForArchive(slot) && mounted) {
        setState(() {
          _playError = _archiveNotice;
          _archiveSlot = slot;
          _playWhenReady = slot;
        });
      }
      await _prepareSmart(slot: slot);
      await _playUnpacked(current, slot);
      return;
    }
    final saving = _prepareSmart(slot: slot);
    await _playSmartDirect(current, slot, direct);
    if (mounted && widget.playFile == null && context.read<PlaybackController>().takeBroken()) {
      // The copy being saved is the same file.
      setState(() => _playError = _brokenNotice);
      await saving;
      if (mounted && identical(smart, current)) await _moveOnBroken(current, slot);
    }
    await _continueAfter(slot);
  }

  Future<void> _playSmartDirect(
      SmartPreparationService current, String slot, ShareFile file) async {
    final parts = slot.split(':');
    final season = int.tryParse(parts.first), episode = int.tryParse(parts.last);
    if (_playing || season == null || episode == null || parts.length != 2) return;
    setState(() {
      _playing = true;
      _playError = null;
    });
    final token = Cancellation();
    _playToken = token;
    final releasePriority = PlaybackPriority.shared.begin();
    VoidCallback? release;
    current.directPlays[file.identity.id] = slot;
    try {
      searchTrace('smartDirectPlay', {'slot': slot});
      if (widget.playFile != null) {
        await widget.playFile!(file);
        return;
      }
      final service = context.read<PlaybackController>();
      release = service.releases.beginForeground();
      final media = await SerialPlaybackPreparation(
              service.quark, service.mediaReadiness)
          .prepare(file, token);
      token.check();
      if (!mounted) return;
      service.hasNextEpisode = _nextSlot(slot) != null;
      service.canSwitchBroken = true;
      await service.play(media.file,
          preparedMedia: media,
          serialProgress: SerialProgressContext.smartEpisode(
              profile: model.store.profile,
              content: widget.content,
              season: season,
              episode: episode));
    } catch (e) {
      if (mounted && !token.cancelled)
        setState(() => _playError = e is PlaybackFailure
            ? '${e.message}；转存完成后可以再播放'
            : '直接播放没有成功，转存完成后可以再播放');
    } finally {
      current.directPlays.remove(file.identity.id);
      releasePriority();
      release?.call();
      token.cancel();
      if (identical(_playToken, token)) _playToken = null;
      if (mounted) {
        setState(() => _playing = false);
        _transferChanged();
      }
    }
  }

  bool _choosingStart = false;
  Future<void> _chooseSmartStart(String? resume) async {
    final current = smart;
    if (current == null || _choosingStart) return;
    _choosingStart = true;
    try {
      if(current.choices.isEmpty){
        final intent=await showSmartStartIntentDialog(context,variety:widget.content.contentType=='variety',initial:resume??current.plan?.target);
        if(!mounted||intent==null||!identical(smart,current))return;
        if(mounted && _workVisible()) current.attachView(this,isVisible:_workVisible);
        await current.discover(owner:this,prepareEpisode:!intent.variety&&!intent.browse?intent.number:null);
        if(!mounted||!identical(smart,current))return;
        if(!intent.browse){
          final matches=intent.resolve(current.choices.keys);
          if(matches.length==1){if(!current.selectedMedia.containsKey(matches.single))await _startSmart(current,matches.single);return;}
          setState(()=>_playError='所选起始集/期暂未找到唯一可信资源，请继续探查或主动选择其他项');
        }
      }
      while (mounted && identical(smart, current)) {
        final initial = SmartSlots.initial(current.choices.keys,
            resume: resume, saved: current.plan?.target);
        // The list can open while the search still runs in the background;
        // the dialog covers this page, which would otherwise stop it.
        final keepSearching = Object();
        current.pageDiscovery.attach(keepSearching);
        final String? slot;
        try {
          slot = await showSmartStartDialog(context, current.choices.keys,
              initial: initial, variety: widget.content.contentType == 'variety',
              totalSeasons: current.totalSeasons);
        } finally {
          if (mounted && identical(smart, current) && _workVisible()) {
            current.attachView(this, isVisible: _workVisible);
          }
          current.pageDiscovery.detach(keepSearching);
        }
        if (!mounted || !identical(smart, current) || slot == null) return;
        if (slot.startsWith('season:')) {
          // The list may have opened early: stop the old season's search.
          current.cancelBackgroundDiscovery();
          current.focusSeason = int.tryParse(slot.substring(7));
          if(mounted && _workVisible()) current.attachView(this,isVisible:_workVisible);
          await current.discover(owner:this); continue;
        }
        if (slot == 'discover') { if(mounted && _workVisible()) current.attachView(this,isVisible:_workVisible);
        await current.discover(owner:this); continue; }
        await _startSmart(current, slot);
        return;
      }
    } finally { _choosingStart = false; }
  }
  // Exists only during this synchronous build; callbacks outside it recompute.
  bool _inProjectionBuild = false;
  final _buildProjections = <EpisodeSourceBinding, EpisodeProjection>{};
  final _buildFileUnits = <EpisodeSourceBinding, Map<String, EpisodeUnit>>{};
  final _buildAssociations = <EpisodeSourceBinding,SerialProgressAssociation>{};
  EpisodeProjection _project(EpisodeSourceBinding b, {Set<String> verifiedVideos = const {}}) {
    EpisodeProjection project(){
      final p=model.projection(b,verifiedVideos:verifiedVideos,directoryMp3Candidates:_eligibilityBinding==b.identity?_directoryMp3Candidates:const {});
      if(b.directoryFid!='smart:${widget.content.key}' || smart?.quarantined.isEmpty!=false)return p;
      return EpisodeProjection(p.units.where((u)=>!smart!.quarantined.containsKey(smartEpisodeSlot(u.locator,b.kind))).toList(),p.raw);
    }
    return _inProjectionBuild?_buildProjections.putIfAbsent(b,project):project();
  }
  EpisodeUnit? _unitFor(EpisodeSourceBinding b, ShareFile file) {
    final projected = _project(b, verifiedVideos: _verifiedVideos);
    if (!_inProjectionBuild) return projected.units.where((u) => u.resources.any((r) => r.file.identity.id == file.identity.id)).firstOrNull;
    final index = _buildFileUnits.putIfAbsent(b, () {
      final rows = <String, EpisodeUnit>{};
      for (final unit in projected.units) {
        for (final row in unit.resources) { rows.putIfAbsent(row.file.identity.id, () => unit); }
      }
      return rows;
    });
    return index[file.identity.id];
  }

  final _header = FocusNode(), _nodes = <String, FocusNode>{};
  Cancellation? _playToken;
  bool _playing = false;
  SerialTransferBatch? _observedTransfer;
  void _watchTransfer() {
    final service=context.read<PlaybackController?>();
    final next=service?.serialTransfers['${model.store.profile}:${widget.content.key}'];
    if(identical(next,_observedTransfer))return;
    _observedTransfer?.removeListener(_transferChanged);
    _observedTransfer=next;next?.addListener(_transferChanged);
  }
  void _transferChanged() {
    if(!mounted)return;
    try {
      final id=model.current?.identity;
      model.bindings..clear()..addAll(model.store.load(widget.content.key));
      if(id!=null)model.current=model.bindings.where((b)=>b.identity==id).firstOrNull??model.current;
      setState((){});
    }catch(_) { /* Keep displayed identities if the persisted record is unreadable. */ }
  }
  String? _playError;
  /// The slot [_playError] calls not prepared yet; the message goes once it is.
  String? _awaitedNext;
  // Variety catalogue only: the embedded catalogue hides _playError, so it reads the failure.
  PlaybackFailure? _lastPlayFailure;
  int _segment = 0;
  int? _season;
  // Focus moves only change the one-line file label; keep them out of the
  // whole-page setState so D-pad navigation does not rebuild every tile.
  final _focusedKey = ValueNotifier<String?>(null);
  String? get _focused => _focusedKey.value;
  set _focused(String? value) => _focusedKey.value = value;
  final _unavailableManual = <String>{};
  final _verifiedVideos = <String>{};
  final _directoryMp3Candidates = <String>{};
  String? _eligibilityBinding;
  bool _loadingProof = false;
  FocusNode? _beforeGrid;
  final _navigationFocus=<String,String>{};
  int _backEpoch=0;
  void _rememberNavigationFocus() {
    final focused=_nodes.entries.where((e)=>e.value.hasFocus).firstOrNull;
    if(focused!=null) _navigationFocus[model.navigationKey]=focused.key;
  }
  void _restoreNavigationFocus() {
    final location=model.navigationKey,epoch=++_backEpoch;
    WidgetsBinding.instance.addPostFrameCallback((_){
      if(!mounted || epoch!=_backEpoch || location!=model.navigationKey) return;
      final remembered=_navigationFocus[location];
      final target=remembered==null ? _header : node(remembered);
      if(target.context!=null) {target.requestFocus();if(remembered!=null)_revealResource(target);}
    });
  }
  void _openDirectory(EpisodeSourceBinding b,ShareFile file) {
    _rememberNavigationFocus();
    model.openDirectory(b.share,file.id,file.path,push:true);
  }
  bool _backWithinResources() {
    _rememberNavigationFocus();
    final handled=model.back();
    if(handled) _restoreNavigationFocus();
    return handled;
  }
  String _watchedSuffix(ShareFile file,{EpisodeUnit? unit,EpisodeSourceBinding? binding}) {
    final progress=_progressFor(file,unit:unit,binding:binding);
    if(widget.content.contentType!='tv' && (unit==null || !progress.logical)) return '';
    return context.watch<MovieWatchStateStore?>()?.isSerialWatched(progress)==true ? ' ✓' : '';
  }
  /// TV series: re-read the automatic episode catalogue now (新集上线后不必等间隔).
  bool get _canCheckNew => widget.detailPresentation && smart != null && widget.content.contentType == 'tv';
  bool get _inGrid => _nodes.entries.any((e) =>
      (e.key.startsWith('unit:') || e.key.startsWith('detail-raw:')) &&
      e.value.hasFocus);
  void _leaveGrid() {
    if(widget.embedded && focusNearestX([node('detail-play'),node('more'),if(_canCheckNew)node('check-new'),widget.libraryFocus??node('library')]))return;
    final previous = _beforeGrid;
    if (previous != null && previous.context != null)
      previous.requestFocus();
    else if (widget.embedded)
      (widget.libraryFocus ?? node('more')).requestFocus();
    else
      _managementFocus().requestFocus();
  }

  void _enterGrid(EpisodeSourceBinding b) {
    final projection = _project(b, verifiedVideos: _verifiedVideos);
    if (projection.units.isEmpty) {
      if (b.snapshot.isNotEmpty) {
        _beforeGrid = FocusManager.instance.primaryFocus;
        node('${widget.embedded ? 'detail-raw' : 'raw'}:${b.snapshot.first.file.identity.id}')
            .requestFocus();
      }
      return;
    }
    _beforeGrid = FocusManager.instance.primaryFocus;
    final visible=projection.units.where((u)=>_season==null||u.locator.season==_season).toList();
    final firstRow=visible.take(b.kind=='variety'?5:8).map((u)=>node('unit:${b.identity}:${u.key}'));
    if(!focusNearestX(firstRow)&&visible.isNotEmpty)node('unit:${b.identity}:${visible.first.key}').requestFocus();
  }

  @override
  void didUpdateWidget(covariant SerialContentPage old) {
    super.didUpdateWidget(old);
    // Detail metadata (TMDB season count, Douban completion) arrives after
    // the page first builds.
    if (!identical(old.content, widget.content)) smart?.noteMetadata(widget.content);
  }
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.controller != null) {
      model = widget.controller!;
    } else {
      final service = context.read<PlaybackController>();
      final store = EpisodeBindingStore(service.preferences,
          profile: context.read<Personalization>().activeId);
      model = SerialContentController(widget.content, store,
          manualStore: ManualEpisodeStore(service.discoveryStorage,
              profile: store.profile),
          // Filled below: reads existing local proof only, never probes media.
          read: (share, fid, path, t) =>
              service.quark.listSerialDirectory(share, fid, path, t),
          readExtracted: (b, t) => refreshExtraction(service, b, t),
          search: (content, t) async => [],
          progressiveSearch: (content, t, append) async {
            final searchClock = Stopwatch()..start();
            final roots = <String, SerialDirectoryListing>{};
            final results = await service.manualResourceSearch.collect(
                SearchQuery(content.title,
                    title: content.title,
                    originalTitle: content.originalTitle,
                    year: content.year,
                    mediaType: content.contentType,trustedAliases:content.trustedAliases),
                cancellation: t,
                enough: 48,
                exhaustive: true, liveOnly: true,
                onDiscovered: (r) { append(EpisodeSourceBinding(contentKey:content.key,kind:content.contentType,share:r.candidate,directoryFid:'0',directoryPath:'')); },
                onInspection:(r,state) { model.markVerification('${r.candidate.shareId}:0',state); },
                onAccepted: (r) {
              append(EpisodeSourceBinding(
                  contentKey: content.key,
                  kind: content.contentType,
                  share: r.candidate,
                  directoryFid: '0',
                  directoryPath: '',
                  complete: roots[r.candidate.shareId]?.complete ?? false,
                  snapshot: [
                    for (final f
                        in roots[r.candidate.shareId]?.files ?? <ShareFile>[])
                      EpisodeSnapshotFile(f)
                  ]));
            }, accept: (r, inspection) async {
              final listing = await service.quark.listSerialDirectory(
                  r.candidate, '0', '', inspection,
                  maxPages: 1);
              roots[r.candidate.shareId] = listing;
              if(listing.files.any((f) => f.directory || f.isVideo || RecoverableArchivePolicy.supported(f))) return true;
              return content.contentType=='tv' && (await loadDirectoryMp3Candidates(service,listing.files,
                  profile:store.profile,content:content.key)).isNotEmpty;
            });
            final original = [
              for (final r in results)
                EpisodeSourceBinding(
                    contentKey: content.key,
                    kind: content.contentType == 'variety' ? 'variety' : 'tv',
                    share: r.candidate,
                    directoryFid: '0',
                    directoryPath: '',
                    snapshot: [
                      for (final f
                          in roots[r.candidate.shareId]?.files ?? <ShareFile>[])
                        EpisodeSnapshotFile(f)
                    ],
                    complete: roots[r.candidate.shareId]?.complete ?? false)
            ];
            model.baselineSearchCandidates = original;
            if (content.contentType != 'tv' || !const bool.fromEnvironment('SERIAL_DIRECTORY_SUPPLEMENT', defaultValue:true)) return original;
            return SerialDirectorySupplement(read:(share,fid,path,token,pages)=>
              service.quark.listSerialDirectory(share,fid,path,token,maxPages:pages)).collect(original,t,searchClock);
          });
    }
    final playback=context.read<PlaybackController?>();
    if(playback!=null) model.candidateEvidence ??= (candidates) async {
      final proven=<String>{},played=<String>{};
      final files={for(final b in candidates) for(final row in b.snapshot)
        if(row.available && !row.file.directory) row.file.identity.id:row.file};
      await Future.wait(files.values.where(candidateNeedsLocalVideoProof).take(128).map((f) async {
        if(await manualVideoKnown(playback,f)) proven.add(f.identity.id);
      }));
      for(final b in candidates) for(final unit in EpisodeProjection.fromBinding(b,verifiedVideos:proven).units) {
        for(final row in unit.resources) {
          final progress=SerialProgressContext.forFile(profile:model.store.profile,content:widget.content,file:row.file,binding:b,unit:unit);
          final record=playback.watch.getSerial(progress);
          if(record?.playedAt!=null && record?.lastResourceId==row.file.identity.id) played.add(row.file.identity.id);
        }
      }
      final eligible=await loadDirectoryMp3Candidates(playback,files.values,profile:model.store.profile,content:widget.content.key);
      return SerialCandidateEvidence(provenVideos:proven,playedResources:played,directoryMp3Candidates:eligible);
    };
    final accountService=context.read<PlaybackController?>();
    if(accountService!=null) unawaited(accountService.quark.workspaceAccount().then((account){if(mounted){model.currentAccount=account;setState((){});}}).catchError((Object _){}));
    model.addListener(_changed);
    final smartOwner=context.read<PlaybackController?>();
    if(smartOwner!=null){
      smart=smartOwner.smartPreparations.putIfAbsent('${model.store.profile}:${widget.content.key}',()=>SmartPreparationService(smartOwner,widget.content,model.store));
      smart!.noteMetadata(widget.content);smart!.onPublished=_publishPrepared;smart!.addListener(_smartChanged);smart!.holdPage(this);smart!.attachView(this,isVisible:_workVisible);
      unawaited(smart!.restore().catchError((Object _) {}));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      {
        final service = context.read<PlaybackController?>();
        if (service != null)
          unawaited(ArchiveRescue(service.quark, service.discoveryStorage)
              .tracePendingStatus());
      }
      unawaited(() async {
        if (widget.startController) await model.start();
        if (mounted && widget.autoDiscover && !model.loading)
          await model.discover();
      }());
    });
  }

  void _changed() {
    if (mounted) setState(() {});
    if (mounted && widget.playFile == null) unawaited(_loadProof());
  }

  Future<void> _loadProof() async {
    if (_loadingProof) return;
    _loadingProof = true;
    final current = model.current;
    try {
      final service = context.read<PlaybackController?>();
      if (service == null) return;
      final known = <String>{};
      for (final r in current?.snapshot ?? <EpisodeSnapshotFile>[]) {
        if (!r.file.directory &&
            !r.file.isVideo &&
            candidateNeedsLocalVideoProof(r.file) &&
            await manualVideoKnown(service, r.file)) known.add(r.file.identity.id);
      }
      // Existing per-file proof must not wait for optional directory metadata.
      final staleEligibility=_eligibilityBinding!=current?.identity && _directoryMp3Candidates.isNotEmpty;
      if(mounted && identical(current,model.current) && (staleEligibility || !setEquals(_verifiedVideos,known))) setState(() {
        _verifiedVideos.clear();_verifiedVideos.addAll(known);
        if(_eligibilityBinding!=current?.identity)_directoryMp3Candidates.clear();
      });
      final eligible=await loadDirectoryMp3Candidates(service,
          (current?.snapshot ?? <EpisodeSnapshotFile>[]).where((r)=>r.available).map((r)=>r.file),
          profile:model.store.profile,content:widget.content.key);
      if (mounted && identical(current, model.current) &&
          (_eligibilityBinding!=current?.identity || !setEquals(_directoryMp3Candidates.toSet(),eligible.toSet())))
        setState(() {
          _eligibilityBinding=current?.identity;
          _directoryMp3Candidates.clear();_directoryMp3Candidates.addAll(eligible);
        });
    } catch (_) {
      if (mounted && identical(current, model.current)) {
        setState(() {
          _verifiedVideos.clear();_directoryMp3Candidates.clear();
          _playError = '视频许可暂无法完整读取，请稍后重试';
        });
      }
    } finally {
      _loadingProof = false;
    }
  }

  FocusNode node(String key) {
    final primarySearch=key=='more' && widget.embedded && widget.detailPresentation &&
        widget.content.contentType=='tv' && model.presentationBinding==null && smart==null;
    if(widget.primaryFocus!=null && (key=='detail-play' || primarySearch)) return widget.primaryFocus!;
    return _nodes.putIfAbsent(key,()=>FocusNode(debugLabel:'Serial $key'));
  }
  void _revealResource(FocusNode focus) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = focus.context;
      if (mounted && focus.hasFocus && target != null) {
        Scrollable.ensureVisible(target,
            alignment: .5,
            duration: Duration.zero,
            alignmentPolicy: ScrollPositionAlignmentPolicy.explicit);
      }
    });
  }

  void back() {
    _playToken?.cancel();
    if (!_backWithinResources()) Navigator.pop(context);
  }

  void _showRaw() {
    setState(() => model.raw = true);
  }

  static final _qualityTokens = RegExp(
      r'2160p|1080p|4k|\bdv\b|dovi|hdr10\+?|hdr|hevc|h[ ._-]?265|av1|remux|web[ ._-]*dl|atmos|truehd|dts[ .:_-]*(?:hd|x)',
      caseSensitive: false);
  String quality(ShareFile f) {
    final inferred = _qualityTokens
        .allMatches(f.name)
        .map((m) => m[0]!.toUpperCase())
        .toSet()
        .join(' · ');
    final extension = f.name.split('.').last.toUpperCase();
    return '${inferred.isEmpty ? '画质未知' : inferred} · $extension（名称推断） · ${(f.size / 1e9).toStringAsFixed(1)} GB${f.duration > 0 ? ' · ${(f.duration / 60).round()} 分钟' : ' · 时长未知'}';
  }

  SerialProgressContext _progressFor(ShareFile file,
      {EpisodeUnit? unit, EpisodeSourceBinding? binding}) {
    final b = binding ?? model.current ?? model.presentationBinding;
    final selected = unit ??
        (b == null
            ? null
            : _unitFor(b, file));
    final matches = model.manualAssignments.values
        .where((a) =>
            a.file.identity.id == file.identity.id &&
            (selected == null ||
                (selected.locator.season == a.season &&
                    (selected.locator.episodes.length == 1 &&
                            selected.locator.episodes.single == a.episode ||
                        selected.locator.issue == '${a.episode}'))))
        .toList();
    final assignment = matches.length == 1 ? matches.single : null;
    final original = SerialProgressContext.forFile(
        profile: model.store.profile,
        content: widget.content,
        file: file,
        binding: b,
        unit: selected,
        assignment: assignment);
    final watch=context.read<MovieWatchStateStore?>();
    if(original.logical || b==null || watch==null || !model.manualReady)return original;
    SerialProgressAssociation create()=>SerialProgressAssociation(profile:model.store.profile,
      content:widget.content,binding:b,watch:watch,knownBindings:model.bindings,
      verifiedVideos:_verifiedVideos,
      directoryMp3Candidates:_eligibilityBinding==b.identity?_directoryMp3Candidates:const {},
      manuallyAssignedFiles:model.manualAssignments.values.map((a)=>a.file.identity.id).toSet());
    final association=_inProjectionBuild?_buildAssociations.putIfAbsent(b,create):create();
    return association.resolve(original,file);
  }

  /// The slot [file] is, for a series or a variety programme.
  String? _slotOf(ShareFile file, EpisodeUnit? unit) {
    final prepared = smart?.selectedMedia.entries
        .where((e) => e.value.identity.id == file.identity.id).firstOrNull?.key;
    if (prepared != null || unit == null || widget.content.contentType != 'tv') return prepared;
    return smartEpisodeSlot(unit.locator, 'tv');
  }

  /// A prepared or listed copy of a series slot in the directory in use.
  EpisodeUnit? _unitAt(EpisodeSourceBinding? binding, String slot) => binding == null
      ? null
      : _project(binding, verifiedVideos: _verifiedVideos).units
          .where((u) => smartEpisodeSlot(u.locator, 'tv') == slot && u.resources.any((r) => r.available))
          .firstOrNull;

  /// What follows [slot], prepared or not; null at the end of what is known.
  /// A series never skips a missing episode, a variety show only follows main episodes.
  String? _nextSlot(String? slot, [EpisodeSourceBinding? binding]) {
    if (slot == null) return null;
    if (widget.content.contentType == 'variety') return smart?.varietyNextSlot(slot);
    if (widget.content.contentType != 'tv') return null;
    final parts = slot.split(':').map(int.tryParse).toList();
    if (parts.length != 2 || parts.contains(null)) return null;
    bool known(String s) => smart?.selectedMedia.containsKey(s) == true ||
        smart?.choices.containsKey(s) == true || _unitAt(binding, s) != null;
    final season = parts[0]!, episode = parts[1]!;
    if (known('$season:${episode + 1}')) return '$season:${episode + 1}';
    // A later episode of this season exists: one is missing, the season is not over.
    final slots = [
      ...?smart?.selectedMedia.keys,
      ...?smart?.choices.keys,
      if (binding != null)
        for (final u in _project(binding, verifiedVideos: _verifiedVideos).units) smartEpisodeSlot(u.locator, 'tv'),
    ];
    final missing = slots.whereType<String>().map((s) => s.split(':').map(int.tryParse).toList())
        .any((p) => p.length == 2 && p[0] == season && (p[1] ?? 0) > episode);
    return !missing && known('${season + 1}:1') ? '${season + 1}:1' : null;
  }

  PlaybackEnd? _takeEnd() => widget.playFile != null || !mounted
      ? null : context.read<PlaybackController>().takePlaybackEnd();

  /// After an episode played to its end: the countdown, then the next one.
  Future<void> _continueAfter(String? slot, [EpisodeSourceBinding? binding]) async {
    final end = _takeEnd();
    final next = end == null ? null : _nextSlot(slot, binding);
    if (end == null || next == null || _playing) return;
    final unit = _unitAt(binding, next), file = smart?.selectedMedia[next];
    if (unit == null && file == null) {
      final current = smart;
      if (end.nextAsked && current != null) {
        await _startSmart(current, next);
      } else {
        setState(() {
          _playError = '下一集还没有准备好：${SmartSlots.label(next)}'
              '${current?.plan?.cancelled == false ? '，正在后台准备，请稍等' : ''}';
          _awaitedNext = next;
        });
      }
      return;
    }
    final fromGrid = _inGrid;
    if (!await _confirmNext(end, next)) return;
    // The page comes back on the episode that plays, not on the finished one.
    final shown = binding ?? smart?.familyBinding, tile = unit ?? _unitAt(shown, next);
    if (fromGrid && shown != null && tile != null) {
      final target = node('unit:${shown.identity}:${tile.key}');
      if (target.context != null) target.requestFocus();
    }
    // While the last episode played, the copy prepared for this one may have
    // been replaced: the directory taken along from back then still lists the old one.
    final current = smart, ready = current?.selectedMedia[next];
    if (current != null && ready != null && binding?.directoryFid == 'smart:${widget.content.key}') {
      final now = _bindingOf(current, ready) ?? binding!, there = _unitAt(now, next) ?? unit;
      await play(EpisodeSnapshotFile(ready), unit: there?.key, episodeUnit: there, binding: now);
      return;
    }
    if (unit != null) {
      final rows = unit.resources.where((r) => r.available).toList();
      final row = rows.where((r) => binding!.preparedSlots.containsKey(r.file.identity.id)).firstOrNull ?? rows.first;
      await play(row, unit: unit.key, episodeUnit: unit, binding: binding);
    } else {
      await play(EpisodeSnapshotFile(file!), binding: smart!.familyBinding ?? binding);
    }
  }

  Future<bool> _confirmNext(PlaybackEnd end, String next) async {
    if (!mounted || !_workVisible()) return false;
    if (end.nextAsked) return true;
    return await showNextEpisodeCountdown(context, '${widget.content.title} ${SmartSlots.label(next)}') && mounted;
  }

  /// Variety: the programme to open after [slot] ended, once the viewer agrees.
  Future<(String?, String)> _varietyAfter(String slot) async {
    final end = _takeEnd(), next = end == null ? null : _nextSlot(slot);
    if (end == null || next == null) return (null, '');
    if (!end.nextAsked && !smart!.selectedMedia.containsKey(next)) {
      return (null, '下一期还没有准备好：${SmartSlots.label(next)}'
          '${smart!.plan?.cancelled == false ? '，正在后台准备，按确定就等它好了播放' : ''}');
    }
    return (await _confirmNext(end, next) ? next : null, '');
  }

  Future<void> play(EpisodeSnapshotFile row,
      {String? unit,
      EpisodeUnit? episodeUnit,
      EpisodeSourceBinding? binding}) async {
    if (_playing) return;
    _playWhenReady = null;
    // Decided before playing: the finished copy may be replaced meanwhile.
    final slot = _slotOf(row.file, episodeUnit);
    _lastPlayFailure = null;
    bool prepared() => slot != null && widget.content.contentType == 'tv' &&
        smart?.selectedMedia[slot]?.identity.id == row.file.identity.id;
    final player = widget.playFile == null ? context.read<PlaybackController>() : null;
    final service = smart;
    if (service != null && prepared() && service.leavesFormat(slot!)) {
      final next = await _leaveFormat(service, slot, row.file);
      if (next == null) return;
      if (next.identity.id != row.file.identity.id) {
        row = EpisodeSnapshotFile(next);
        binding = _bindingOf(service, next) ?? binding;
        episodeUnit = _unitAt(binding, slot);
        unit = episodeUnit?.key ?? unit;
      }
    }
    player?.canSwitchBroken = prepared();
    await _playOnce(row, unit: unit, episodeUnit: episodeUnit, binding: binding, slot: slot);
    player?.canSwitchBroken = false;
    final failure = _lastPlayFailure, current = smart;
    if (player?.takeBroken() == true && mounted && !_playing && current != null && prepared()) {
      _lastPlayFailure = null;
      await _moveOnBroken(current, slot!, unit: unit, binding: binding);
      if (mounted) await _continueAfter(slot, binding);
      return;
    }
    _lastPlayFailure = null;
    if (failure?.kind == 'RESOURCE_GONE' && mounted && !_playing && slot != null && current != null &&
        widget.content.contentType == 'tv' && current.selectedMedia[slot]?.identity.id == row.file.identity.id) {
      final again = await _recoverGone(current, slot);
      if (again == null || !mounted) return;
      player?.canSwitchBroken = true;
      await _playOnce(EpisodeSnapshotFile(again), unit: unit, binding: _bindingOf(current, again) ?? binding, slot: slot);
      player?.canSwitchBroken = false;
      _lastPlayFailure = null;
      if (player?.takeBroken() == true && mounted && !_playing) {
        await _moveOnBroken(current, slot, unit: unit, binding: binding);
      }
    }
    if (mounted) await _continueAfter(slot, binding);
  }

  /// The directory that lists the new file: it is what ties it to this
  /// episode, and so to the place where the viewer stopped.
  EpisodeSourceBinding? _bindingOf(SmartPreparationService current, ShareFile file) =>
      [current.familyBinding, ...model.store.load(widget.content.key)]
          .where((b) => b?.snapshot.any((r) => r.file.identity.id == file.identity.id) == true).firstOrNull;

  static const _brokenNotice = '这个文件放不了（文件坏了，或这台设备不支持它的格式），正在换下一个来源，好了自动播放';
  static const _formatNotice = '这个来源前面有两集在这台设备上放不了，正在给这一集换一个来源，好了自动播放';
  /// The copy to play instead of [file] when its source cannot be played here;
  /// [file] itself when none could be prepared, null when the viewer went away.
  Future<ShareFile?> _leaveFormat(SmartPreparationService current, String slot, ShareFile file) async {
    setState(() {
      _playing = true;
      _playError = _formatNotice;
    });
    try {
      await current.leaveFormat(slot);
    } catch (_) {
    } finally {
      if (mounted) {
        setState(() {
          _playing = false;
          _playError = null;
        });
        _transferChanged();
      }
    }
    if (!mounted || !identical(smart, current) || !_workVisible()) return null;
    return current.selectedMedia[slot] ?? file;
  }

  /// A saved episode that does not play moves to its other copies, one after
  /// another, until one plays or none is left.
  Future<void> _moveOnBroken(SmartPreparationService current, String slot,
      {String? unit, EpisodeSourceBinding? binding}) async {
    final player = context.read<PlaybackController>();
    for (var moves = 0; moves < SmartPreparationService.varietyBrokenLimit; moves++) {
      // The page is only back a moment after the player has closed.
      for (var i = 0; i < 50 && mounted && !_workVisible(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (!mounted || _playing || !identical(smart, current)) return;
      final next = await _recoverGone(current, slot, broken: true, format: player.brokenFormat);
      if (next == null || !mounted) return;
      _lastPlayFailure = null;
      player.canSwitchBroken = true;
      player.playerNotice = '上一个文件放不了，已自动换成另一个来源';
      await _playOnce(EpisodeSnapshotFile(next), unit: unit, binding: _bindingOf(current, next) ?? binding, slot: slot);
      player.canSwitchBroken = false;
      player.playerNotice = null;
      _lastPlayFailure = null;
      if (!mounted || !player.takeBroken()) return;
    }
  }

  /// The saved file was deleted from the drive, or does not play ([broken]):
  /// saves it again, or another copy, and returns it.
  /// Null when that failed or the viewer went elsewhere meanwhile.
  Future<ShareFile?> _recoverGone(SmartPreparationService current, String slot, {bool broken = false, String? format}) async {
    setState(() {
      _playing = true;
      _playError = broken ? _brokenNotice : '夸克网盘里的${SmartSlots.label(slot)}已被删除，正在重新转存，好了自动播放';
    });
    var ok = false;
    try {
      ok = await current.recoverGone(slot, broken: broken, format: format);
    } catch (_) {
    } finally {
      if (mounted) {
        setState(() {
          _playing = false;
          _playError = ok ? null : current.error.isNotEmpty ? current.error : '重新转存没有成功，请再按一次重试';
        });
        _transferChanged();
      }
    }
    return ok && mounted && identical(smart, current) && _workVisible() ? current.selectedMedia[slot] : null;
  }

  Future<void> _playOnce(EpisodeSnapshotFile row,
      {String? unit,
      EpisodeUnit? episodeUnit,
      EpisodeSourceBinding? binding,
      String? slot}) async {
    if (_playing) return;
    if (!model.manualReady) {
      setState(() => _playError = model.manualError ?? '正在读取人工指定，请稍后再试');
      return;
    }
    // Capture one identity before async preparation. UI, launch and receipt use
    // the same decision even if another binding/proof snapshot becomes visible.
    await _reconcilePreparedProgress();
    if(!mounted)return;
    final intendedProgress=_progressFor(row.file,unit:episodeUnit,binding:binding);
    final assigned = model.manualAssignments.values
        .where((a) => a.file.identity.id == row.file.identity.id)
        .firstOrNull;
    if (assigned != null && row.file.accountOwned && widget.playFile == null) {
      try {
        if (await context.read<PlaybackController>().quark.workspaceAccount() !=
            assigned.accountScope) {
          if (mounted) setState(() => _playError = '人工指定文件属于其他夸克账号，请重新选择');
          return;
        }
      } catch (_) {
        if (mounted) setState(() => _playError = '暂无法核实人工指定文件的账号，请重试');
        return;
      }
    }
    if (!row.available) {
      setState(() => _playError = '此文件暂不可用，请刷新或选择备用目录');
      return;
    }
    if (!row.file.isVideo &&
        (_verifiedVideos.contains(row.file.identity.id) ||
            directoryMp3Candidate(row.file,_directoryMp3Candidates) || assigned?.extensionRescue == true)) {
      await rescueVideo(row.file,
          progress:intendedProgress);
      return;
    }
    if (!row.file.isVideo) {
      setState(() => _playError = '不是可播放的视频文件');
      return;
    }
    setState(() {
      _playing = true;
      _playError = null;
    });
    final token = Cancellation();
    _playToken = token;
    final releasePriority = PlaybackPriority.shared.begin();
    VoidCallback? release;
    try {
      if (widget.playFile != null) {
        await widget.playFile!(row.file);
      } else {
        final service = context.read<PlaybackController>();
        release = service.releases.beginForeground();
        final media = await SerialPlaybackPreparation(
                service.quark, service.mediaReadiness)
            .prepare(row.file, token);
        token.check();
        if (!mounted) return;
        service.hasNextEpisode = _nextSlot(slot, binding) != null;
        await service.play(media.file,
            preparedMedia: media,
            serialProgress:
                intendedProgress);
      }
      token.check();
      if (assigned != null) _unavailableManual.remove(row.file.identity.id);
      if (mounted) setState(() => model.lastPlayedUnit = unit);
    } catch (e) {
      if (e is PlaybackFailure && !token.cancelled) _lastPlayFailure = e;
      if (assigned != null &&
          e is PlaybackFailure &&
          ['RESOURCE_GONE', 'DIRECTORY_PARTIAL'].contains(e.kind))
        _unavailableManual.add(row.file.identity.id);
      if (mounted && !token.cancelled)
        setState(() => _playError = assigned != null
            ? '人工指定文件暂不可用，请在更多资源重新指定或取消指定'
            : e is PlaybackFailure
                ? e.message
                : '播放失败，可查看原始目录或选择其他版本');
    } finally {
      releasePriority();
      release?.call();
      token.cancel();
      if (identical(_playToken, token)) _playToken = null;
      if (mounted) {
        setState(() => _playing = false);
        if (widget.content.contentType == 'tv' && smart != null) {
          _transferChanged();
        }
      }
    }
  }

  Future<void> rescueVideo(ShareFile file,
      {SerialProgressContext? progress}) async {
    if (_playing) return;
    final service = context.read<PlaybackController>();
    final token = Cancellation();
    _playToken = token;
    final release = service.releases.beginForeground();
    setState(() {
      _playing = true;
      _playError = '正在检查真实容器和视频轨道…';
    });
    try {
      await manualVideoPlay(service, file, token,
          serialProgress: progress ?? _progressFor(file));
      if (mounted) {
        setState(() {
          _verifiedVideos.add(file.identity.id);
          _playError = null;
        });
        await _loadProof();
      }
    } catch (e) {
      if (mounted && !token.cancelled)
        setState(
            () => _playError = e is PlaybackFailure ? e.message : '视频验证失败');
    } finally {
      release();
      token.cancel();
      if (identical(_playToken, token)) _playToken = null;
      if (mounted) setState(() => _playing = false);
    }
  }

  Future<void> rescueMenu(
      EpisodeSourceBinding b, EpisodeSnapshotFile row) async {
    if (_playing || row.file.directory || !row.available) return;
    final watch=context.read<MovieWatchStateStore?>();
    final progress=_progressFor(row.file,binding:b);
    final zip = row.file.name.toLowerCase().endsWith('.zip');
    var scopeEligible = false;
    if (zip) {
      try {
        final service = context.read<PlaybackController>();
        await ScopeUnknownRecovery(service.quark, service.discoveryStorage)
            .inspect(widget.content, row.file);
        scopeEligible = true;
      } catch (_) {/* Critical reads fail closed: ordinary ZIP menu remains. */}
      if (!mounted) return;
    }
    final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => Dialog(
            child: SizedBox(
                width: 600,
                child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if(b.kind=='tv' && watch!=null && (watch.isSerialWatched(progress) || watch.serialRevision(progress)>0))
                            TvTile(onPressed:()=>Navigator.pop(ctx,'localWatched'),child:Padding(padding:const EdgeInsets.all(14),
                              child:Text(watch.isSerialWatched(progress)?'取消已看':'标记已看'))),
                          if(row.file.isVideo && b.kind=='tv') TvTile(onPressed:()=>Navigator.pop(ctx,'watchedAfterAssign'),child:const Padding(padding:EdgeInsets.all(14),child:Text('确认集号并标记已看'))),
                          if (row.file.isVideo ||
                              _verifiedVideos
                                  .contains(row.file.identity.id)) ...[
                            TvTile(
                                autofocus: true,
                                onPressed: () => Navigator.pop(ctx, 'assign'),
                                child: const Padding(
                                    padding: EdgeInsets.all(14),
                                    child: Text('设为第X集'))),
                            TvTile(
                                onPressed: () => Navigator.pop(ctx, 'batch'),
                                child: const Padding(
                                    padding: EdgeInsets.all(14),
                                    child: Text('批量指定当前目录视频'))),
                          ],
                          if (zip) ...[
                            TvTile(
                                autofocus: true,
                                onPressed: () => Navigator.pop(ctx, 'one'),
                                child: const Padding(
                                    padding: EdgeInsets.all(14),
                                    child: Text('仅转存并解压此文件'))),
                            TvTile(
                                onPressed: () => Navigator.pop(ctx, 'all'),
                                child: const Padding(
                                    padding: EdgeInsets.all(14),
                                    child: Text('转存并解压当前目录全部 ZIP'))),
                            TvTile(
                                onPressed: () => Navigator.pop(ctx, 'audit'),
                                child: const Padding(
                                    padding: EdgeInsets.all(14),
                                    child: Text('核实当前目录已有解压任务（只读）'))),
                            TvTile(
                                onPressed: () => Navigator.pop(ctx, 'recover'),
                                child: const Padding(
                                    padding: EdgeInsets.all(14),
                                    child: Text('恢复已有解压结果（不提交新任务）'))),
                            if (scopeEligible)
                              TvTile(
                                  onPressed: () =>
                                      Navigator.pop(ctx, 'scopeRecover'),
                                  child: Padding(
                                      padding: const EdgeInsets.all(14),
                                      child: Text(
                                          '尝试恢复 ${row.file.name.replaceFirst(RegExp(r"\.[^.]+$"), "")}（独立目录）'))),
                          ],
                          TvTile(
                              autofocus: !zip,
                              onPressed: () => Navigator.pop(ctx, 'video'),
                              child: const Padding(
                                  padding: EdgeInsets.all(14),
                                  child: Text('尝试按视频播放'))),
                          if(directoryMp3Candidate(row.file,_directoryMp3Candidates)) TvTile(
                            onPressed:()=>Navigator.pop(ctx,'revokeMp3Directory'),
                            child:const Padding(padding:EdgeInsets.all(14),child:Text('取消本目录MP3候选资格'))),
                          TvTile(
                              onPressed: () => Navigator.pop(ctx),
                              child: const Padding(
                                  padding: EdgeInsets.all(14),
                                  child: Text('取消'))),
                        ]
                            .map((w) => Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 5),
                                child: w))
                            .toList())))));
    if (!mounted || choice == null) return;
    if(choice=='localWatched' && watch!=null) {
      try {await watch.markSerial(progress,!watch.isSerialWatched(progress));}
      catch(_) {if(mounted)setState(()=>_playError='已看状态保存失败，请重试');}
      return;
    }
    if(choice=='watchedAfterAssign') {await _confirmEpisodeWatched(b,row);return;}
    if (choice == 'assign' || choice == 'batch') {
      await assignFiles(b, single: choice == 'assign' ? row : null);
      return;
    }
    if(choice=='revokeMp3Directory') {
      try {
        await revokeDirectoryMp3Candidates(context.read<PlaybackController>(),row.file,profile:model.store.profile,content:widget.content.key);
        await _loadProof();if(mounted)_header.requestFocus();
      } catch(_) {if(mounted)setState(()=>_playError='目录资格取消失败，请重试');}
      return;
    }
    if (choice == 'video') {
      await rescueVideo(row.file);
      return;
    }
    if (choice == 'scopeRecover') {
      final accepted = await showDialog<bool>(
          context: context,
          builder: (ctx) => Dialog(
              child: SizedBox(
                  width: 650,
                  child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text('${widget.content.title} · ${row.file.name}'),
                        const Text(
                            '此前创建目录的结果无法确认。将保留原记录，并尝试使用一个新的独立目录继续。本操作最多允许一次，可能在夸克网盘留下旧空目录。'),
                        TvTile(
                            autofocus: true,
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Padding(
                                padding: EdgeInsets.all(14),
                                child: Text('取消'))),
                        TvTile(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Padding(
                                padding: EdgeInsets.all(14),
                                child: Text('确认一次独立恢复'))),
                      ])))));
      if (!mounted || accepted != true) return;
    }
    late final List<ShareFile> archives;
    try {
      archives = choice == 'one' || choice == 'scopeRecover'
          ? [row.file]
          : currentDirectoryZips(b);
    } on PlaybackFailure catch (e) {
      setState(() => _playError = e.message);
      return;
    }
    final service = context.read<PlaybackController>();
    if (archives.length > 1 && choice != 'audit' && choice != 'recover') {
      await Navigator.push(context,MaterialPageRoute(builder:(_) => SerialTransferPage(
          service:service,target:widget.content,store:model.store,files:archives,autoUnzip:true)));
      return;
    }
    final token = Cancellation();
    _playToken = token;
    final release = service.releases.beginForeground();
    setState(() {
      _playing = true;
      _playError = '正在转存并在线解压，返回可停止后续任务';
    });
    try {
      if (choice == 'audit') {
        model.store.traceReferences();
        await ArchiveRescue(service.quark, service.discoveryStorage)
            .auditArchives(widget.content, archives, token);
        if (mounted) setState(() => _playError = '只读核实完成，未提交转存或解压');
        return;
      }
      final account = await service.quark.workspaceAccount();
      final live = ValueNotifier<List<SerialExtractionResult>>([]);
      final running = ValueNotifier<bool>(true);
      EpisodeSourceBinding? saved;
      if (!mounted || token.cancelled) return;
      final route = Navigator.push(
          context,
          MaterialPageRoute(
              builder: (_) => SerialExtractionPage(
                  target: widget.content,
                  profileId: model.store.profile,
                  service: service,
                  outcomes: const [],
                  liveOutcomes: live,
                  running: running,
                  total: archives.length,
                  onConfirm: () async {
                    if (saved == null) return;
                    model.current = saved;
                    model.raw = false;
                    await model.confirmCurrent();
                  }))).whenComplete(token.cancel);
      try {
        await extractSerialArchives(service, widget.content, archives, token,
            recoveryOnly: choice == 'recover',
            scopeRecoveryConfirmed: choice == 'scopeRecover',
            onOutcome: (outcomes) async {
          if (account != null) {
            saved = extractionBinding(widget.content, outcomes, account,
                batchArchives: archives);
            if (saved != null)
              saved = await model.addExtracted(saved!,
                  checkedArchiveIds: outcomes.map((r) => r.archive.id).toSet());
          }
          live.value = outcomes;
        });
      } finally {
        running.value = false;
        await route;
        live.dispose();
        running.dispose();
      }
      if (mounted) setState(() => _playError = null);
    } catch (e) {
      if (mounted && !token.cancelled)
        setState(() => _playError = e is PlaybackFailure ? e.message : '解压失败');
    } finally {
      release();
      token.cancel();
      if (identical(_playToken, token)) _playToken = null;
      if (mounted) setState(() => _playing = false);
    }
  }

  Future<void> selectUnit(EpisodeUnit unit,
      {EpisodeSourceBinding? binding}) async {
    final active=unit.resources.where((r)=>r.available&&binding?.preparedSlots.containsKey(r.file.identity.id)==true).toList();
    final available = active.length==1?active:unit.resources.where((r) => r.available).toList();
    if (available.isEmpty) {
      setState(() => _playError = '此集暂不可用');
      return;
    }
    var chosen = available.first;
    if (available.length > 1) {
      final r = await showDialog<EpisodeSnapshotFile>(
          context: context,
          builder: (ctx) => Dialog(
              child: SizedBox(
                  width: 700,
                  height: 400,
                  child: ListView(children: [
                    for (final row in available)
                      TvTile(
                          autofocus: identical(row, available.first),
                          onPressed: () => Navigator.pop(ctx, row),
                          child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Text(
                                  '${row.file.name}\n${quality(row.file)}')))
                  ]))));
      if (r == null) return;
      chosen = r;
    }
    await play(chosen, unit: unit.key, episodeUnit: unit, binding: binding);
  }

  Future<bool> assignFiles(EpisodeSourceBinding b,
      {EpisodeSnapshotFile? single}) async {
    await model.loadManual();
    if (!mounted) return false;
    if (!model.manualReady) {
      setState(() => _playError = model.manualError);
      return false;
    }
    final rows = single != null
        ? [single]
        : b.snapshot
            .where((r) =>
                r.available &&
                !r.file.directory &&
                (r.file.isVideo ||
                    _verifiedVideos.contains(r.file.identity.id)))
            .toList();
    if (rows.isEmpty) {
      setState(() => _playError = '当前目录没有可指定的视频');
      return false;
    }
    String account = '';
    if (rows.any((r) => r.file.accountOwned) && widget.playFile == null)
      account =
          await context.read<PlaybackController>().quark.workspaceAccount() ??
              '';
    if (!mounted) return false;
    final seasons = model.presentationBinding == null
        ? <int>{}
        : model
            .projection(model.presentationBinding!)
            .units
            .map((u) => u.locator.season)
            .whereType<int>()
            .toSet();
    final saved=await Navigator.push<bool>(
        context,
        MaterialPageRoute(
            builder: (_) => ManualEpisodeAssignmentPage(
                model: model,
                files: rows,
                single: single != null,
                accountScope: account,
                verifiedVideos: _verifiedVideos,
                season:
                    _season ?? (seasons.length == 1 ? seasons.single : null))));
    return saved==true;
  }

  Future<void> manageAssignments() async {
    await model.loadManual();
    if (!mounted) return;
    await showDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
            child: SizedBox(
                width: 700,
                height: 430,
                child: StatefulBuilder(
                    builder: (ctx, update) => Column(children: [
                          Text('${widget.content.title} · 人工指定'),
                          const Text('取消后恢复当前目录的自动结果；没有自动结果则缺失'),
                          Expanded(
                              child: ListView(children: [
                            for (final a
                                in model.manualAssignments.values.toList())
                              TvTile(
                                  onPressed: () async {
                                    try {
                                      await model.cancelAssignment(a.key);
                                      if (ctx.mounted) update(() {});
                                    } catch (_) {
                                      if (mounted)
                                        setState(
                                            () => _playError = '取消失败，原指定保留');
                                    }
                                  },
                                  child: Padding(
                                      padding: const EdgeInsets.all(12),
                                      child: Text(
                                          '${a.label} · ${a.file.name}\n取消本集人工指定')))
                          ])),
                          TvTile(
                              autofocus: true,
                              onPressed: () => Navigator.pop(ctx),
                              child: const Padding(
                                  padding: EdgeInsets.all(12),
                                  child: Text('返回')))
                        ])))));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _readForeground=state==AppLifecycleState.resumed;
    if (!_readForeground) {smart?.detachView(this);_discoveryVisible=false;}
    else if (mounted && (ModalRoute.of(context)?.isCurrent??true)) {
      smart?.attachView(this,isVisible:_workVisible);_discoveryVisible=true;
      if(widget.content.contentType!='variety' && smart!=null)unawaited(smart!.discoverIfDue(this,requirePlan:true).catchError((Object _){}));
    }
    if(state==AppLifecycleState.resumed && mounted && ModalRoute.of(context)?.isCurrent==true) {
      unawaited(model.checkDaily());if(widget.playFile==null)unawaited(_loadProof());
    }
  }
  Future<void> _confirmEpisodeWatched(EpisodeSourceBinding binding,EpisodeSnapshotFile row) async {
    final previousProgress=_progressFor(row.file,binding:binding);
    if(!await assignFiles(binding,single:row) || !mounted) return;
    final progress=_progressFor(row.file,binding:binding);
    if(!progress.logical) return;
    try {await context.read<MovieWatchStateStore>().markSerial(progress,true,confirmedPreviousContext:previousProgress);}
    catch(_) {if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('已看保存失败，集号指定已保留')));}
    if(mounted) {
      final unit=_project(binding).units.where((u)=>u.resources.any((r)=>r.file.identity.id==row.file.identity.id)).firstOrNull;
      if(unit!=null)node('unit:${binding.identity}:${unit.key}').requestFocus();
    }
  }
  Future<void> _unitStateMenu(EpisodeSourceBinding binding, EpisodeUnit unit) async {
    final slot=smartEpisodeSlot(unit.locator,widget.content.contentType);
    await _resourceDetails(slot:slot,binding:binding,unit:unit);
  }
  Future<void> _trackingMenu() async {
    await showDialog(context:context,builder:(ctx)=>AlertDialog(title:const Text('自动检查新集'),content:Column(mainAxisSize:MainAxisSize.min,children:[
      for(final choice in [('auto','开启'),('paused','暂停'),('finished','已完结')])
        TvTile(autofocus:choice.$1==model.refreshPolicy?.mode,onPressed:() async {
          try {await model.setTrackingMode(choice.$1);if(ctx.mounted)Navigator.pop(ctx);}
          catch(_) {if(ctx.mounted)ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content:Text('保存失败，请重试')));}
        },child:Padding(padding:const EdgeInsets.all(12),child:Text(choice.$2)))
    ])));
    if(mounted && node('tracking').context!=null)node('tracking').requestFocus();
  }
  FocusNode _managementFocus() => widget.embedded
      ? node('more')
      : node(model.current?.userConfirmed == false && !model.loading
          ? 'confirm'
          : 'raw');
  List<String> get _managementActions {
    final b = model.current;
    final tabs=widget.embedded?<String>[]:['tab-live','tab-history','tab-owned',if(model.resourceTab!='live')'verify-history',if(model.resourceTab=='owned')'resume-transfers'];
    if (b == null)
      return [...tabs, 'search', if (model.manualAssignments.isNotEmpty) 'manual'];
    return [
      ...tabs,
      if (!b.userConfirmed) 'confirm',
      if (b.confirmed && !b.active) 'activate',
      'raw',
      'transfer-selected',
      if (b.extracted && b.sourceArchives.isNotEmpty) 'original-zip',
      if (model.raw) 'selector',
      'refresh',
      if(model.refreshPolicy != null) 'tracking',
      'sources',
      'batch',
      if (model.manualAssignments.isNotEmpty) 'manual',
    ];
  }

  void _enterDirectoryContents(EpisodeSourceBinding b) {
    if (!model.raw) {
      _enterGrid(b);
      return;
    }
    if (b.snapshot.isEmpty) return;
    _beforeGrid = FocusManager.instance.primaryFocus;
    node('raw:${b.snapshot.first.file.identity.id}').requestFocus();
  }

  Widget action(String key, String label, VoidCallback callback,
          {bool enabled = true}) =>
      TvTile(
          key: ValueKey('serial-action:$key'),
          focusNode: node(key),
          onPressed: () {
            if (enabled && !_playing) callback();
          },
          onDirection: (k) {
            final direction = switch (k) {
              LogicalKeyboardKey.arrowUp => TraversalDirection.up,
              LogicalKeyboardKey.arrowDown => TraversalDirection.down,
              LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
              LogicalKeyboardKey.arrowRight => TraversalDirection.right,
              _ => null,
            };
            if (direction == null) return KeyEventResult.ignored;
            // Let Flutter traverse the actual wrapped rows before entering files.
            if (direction == TraversalDirection.down) _beforeGrid = node(key);
            if (!node(key).focusInDirection(direction) &&
                direction == TraversalDirection.down && model.current != null) {
              _enterDirectoryContents(model.current!);
            }
            return KeyEventResult.handled;
          },
          child: Padding(
              padding: const EdgeInsets.all(8),
              child: Text(label,
                  style: TextStyle(
                      color: enabled ? Colors.white : Colors.white38))));
  Widget rawDirectory(EpisodeSourceBinding b) =>
      ListView(key:PageStorageKey('raw-directory:${b.identity}'),cacheExtent: 600, children: [
        for (final row in b.snapshot)
          Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: TvTile(
                  key: ValueKey('raw:${row.file.identity.id}'),
                  focusNode: node('raw:${row.file.identity.id}'),
                  ensureVisible: false,
                  onFocusChanged: (focused) {
                    if (focused)
                      _revealResource(node('raw:${row.file.identity.id}'));
                  },
                  onDirection: (k) {
                    final index = b.snapshot.indexOf(row);
                    if (k == LogicalKeyboardKey.arrowUp) {
                      if (index == 0)
                        _leaveGrid();
                      else
                        node('raw:${b.snapshot[index - 1].file.identity.id}')
                            .requestFocus();
                      return KeyEventResult.handled;
                    }
                    if (k == LogicalKeyboardKey.arrowDown) {
                      if (index + 1 < b.snapshot.length)
                        node('raw:${b.snapshot[index + 1].file.identity.id}')
                            .requestFocus();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  onPressed: () {
                    if (!_playing) {
                      if (row.file.directory) {
                        _openDirectory(b,row.file);
                      } else {
                        play(row);
                      }
                    }
                  },
                  onLongPress: () => rescueMenu(b, row),
                  child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Text(
                          '${row.file.directory ? '📁 ' : ''}${row.file.name}${_watchedSuffix(row.file,binding:b)}${row.available ? '' : ' · 暂不可用'}${row.file.directory ? '' : '\n${quality(row.file)}'}'))))
      ]);
  Widget compactRaw(EpisodeSourceBinding b) {
    final rows = b.snapshot;
    final columns = b.kind == 'variety' ? 5 : 8;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
          height: 26,
          child: ValueListenableBuilder<String?>(
              valueListenable: _focusedKey,
              builder: (_, focusedId, __) {
                final focused =
                    rows.where((r) => r.file.identity.id == focusedId).firstOrNull;
                return Text(
                    focused == null
                        ? '原始文件 · 名称保留'
                        : '${focused.file.name} · ${quality(focused.file)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Colors.white70));
              })),
      Expanded(
          child: GridView.count(
              key:PageStorageKey('compact-raw:${b.identity}'),
              cacheExtent: 600,
              crossAxisCount: columns,
              childAspectRatio: b.kind == 'variety' ? 3.2 : 2.0,
              crossAxisSpacing: 6,
              mainAxisSpacing: 6,
              children: [
            for (var i = 0; i < rows.length; i++)
              TvTile(
                  key: ValueKey('detail-raw:${rows[i].file.identity.id}'),
                  focusNode: node('detail-raw:${rows[i].file.identity.id}'),
                  focusOutline: true,
                  ensureVisible: false,
                  onFocusChanged: (f) {
                    if (f) {
                      _revealResource(
                          node('detail-raw:${rows[i].file.identity.id}'));
                      _focused = rows[i].file.identity.id;
                    }
                  },
                  onDirection: (k) {
                    if (k == LogicalKeyboardKey.arrowUp) {
                      if (i < columns)
                        _leaveGrid();
                      else
                        node('detail-raw:${rows[i - columns].file.identity.id}')
                            .requestFocus();
                    } else if (k == LogicalKeyboardKey.arrowDown) {
                      if (i + columns < rows.length)
                        node('detail-raw:${rows[i + columns].file.identity.id}')
                            .requestFocus();
                    } else if (k == LogicalKeyboardKey.arrowLeft) {
                      if (i % columns > 0)
                        node('detail-raw:${rows[i - 1].file.identity.id}')
                            .requestFocus();
                    } else if (k == LogicalKeyboardKey.arrowRight) {
                      if (i % columns < columns - 1 && i + 1 < rows.length)
                        node('detail-raw:${rows[i + 1].file.identity.id}')
                            .requestFocus();
                    } else
                      return KeyEventResult.ignored;
                    return KeyEventResult.handled;
                  },
                  onPressed: () {
                    if (!_playing) {
                      if (rows[i].file.directory)
                        _openDirectory(b,rows[i].file);
                      else
                        play(rows[i]);
                    }
                  },
                  onLongPress: () => rescueMenu(b, rows[i]),
                  child: Center(
                      child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Text(
                              '${rows[i].file.directory ? '📁 ' : ''}${b.kind == 'variety' || rows[i].file.directory ? rows[i].file.name : tvEpisodeDisplayLabel(rows[i].file.name)}${_watchedSuffix(rows[i].file,binding:b)}${rows[i].available ? '' : ' ×'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: UiStyle.action))))
          ]))
    ]);
  }

  Widget selector(EpisodeSourceBinding b) {
    final projection = _project(b, verifiedVideos: _verifiedVideos);
    if (projection.units.isEmpty)
      return widget.embedded ? compactRaw(b) : rawDirectory(b);
    final seasons = projection.units
        .map((u) => u.locator.season)
        .whereType<int>()
        .toSet()
        .toList()
      ..sort();
    final season =
        _season != null && seasons.contains(_season) ? _season : null;
    final units = projection.units
        .where((u) => season == null || u.locator.season == season)
        .toList();
    final visible = units;
    final columns = b.kind == 'variety' ? 5 : 8;
    Widget item(EpisodeUnit unit) => TvTile(
        key: ValueKey('unit:${b.identity}:${unit.key}'),
        onLongPress: () => _unitStateMenu(b,unit),
        focusNode: node('unit:${b.identity}:${unit.key}'),
        focusOutline: true,
        ensureVisible: false,
        selected: model.lastPlayedUnit == unit.key,
        onFocusChanged: (f) {
          if (f) {
            _revealResource(node('unit:${b.identity}:${unit.key}'));
            _focused = unit.key;
          }
        },
        onDirection: (k) {
          final i = visible.indexOf(unit);
          if (k == LogicalKeyboardKey.arrowUp) {
            if (i < columns)
              _leaveGrid();
            else
              node('unit:${b.identity}:${visible[i - columns].key}')
                  .requestFocus();
          } else if (k == LogicalKeyboardKey.arrowDown) {
            if (i + columns < visible.length) {
              node('unit:${b.identity}:${visible[i + columns].key}').requestFocus();
            } else return KeyEventResult.ignored;
          } else if (k == LogicalKeyboardKey.arrowLeft) {
            if (i % columns > 0)
              node('unit:${b.identity}:${visible[i - 1].key}').requestFocus();
            else return KeyEventResult.ignored;
          } else if (k == LogicalKeyboardKey.arrowRight) {
            if (i % columns < columns - 1 && i + 1 < visible.length)
              node('unit:${b.identity}:${visible[i + 1].key}').requestFocus();
            else return KeyEventResult.ignored;
          } else {
            return KeyEventResult.ignored;
          }
          return KeyEventResult.handled;
        },
        onPressed: () => selectUnit(unit, binding: b),
        child: Padding(
            padding: const EdgeInsets.all(4),
            child: Center(
                child: Text(
                    '${b.kind != 'variety' ? tvEpisodeDisplayLabel(unit.resources.first.file.name, episodes: unit.locator.episodes) : unit.locator.scheme == 'unknown' ? unit.resources.first.file.name : unit.locator.label}${unit.resources.any((r)=>_watchedSuffix(r.file,unit:unit,binding:b).isNotEmpty) ? ' ✓' : ''}${unit.available && !_unavailableManual.contains(unit.resources.first.file.identity.id) ? '' : ' ×'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: UiStyle.action))));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (seasons.length > 1)
        Wrap(spacing: 8, children: [
          TvTile(
              onPressed: () => setState(() {
                    _season = null;
                    _segment = 0;
                    _focused = null;
                  }),
              child: const Padding(
                  padding: EdgeInsets.all(7), child: Text('全部季'))),
          for (final s in seasons)
            TvTile(
                selected: _season == s,
                onPressed: () => setState(() {
                      _season = s;
                      _segment = 0;
                      _focused = null;
                    }),
                child: Padding(
                    padding: const EdgeInsets.all(7),
                    child: Text(s == 0 ? '特别篇' : '第$s季')))
        ]),
      SizedBox(
          height: 26,
          child: ValueListenableBuilder<String?>(
              valueListenable: _focusedKey,
              builder: (_, focusedKey, __) => Text(
                  units
                          .where((u) => u.key == focusedKey)
                          .firstOrNull
                          ?.resources
                          .first
                          .file
                          .name ??
                      '选择集数或期数',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: Colors.white70,
                      fontSize: widget.detailPresentation ? 9 : 12)))),
      Expanded(
          child: GridView.builder(
              key:PageStorageKey('serial-units:${b.identity}:$_season:$_segment'),
              cacheExtent: 600,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisSpacing: 6,
                  crossAxisSpacing: 6,
                  childAspectRatio: b.kind == 'variety' ? 3.2 : 2.0),
              itemCount: visible.length,
              itemBuilder: (_, i) => item(visible[i]))),
      if (projection.raw.isNotEmpty)
        Text('${projection.raw.length} 项其他文件可在原始目录查看',
            style: const TextStyle(color: Colors.white54, fontSize: 12)),
    ]);
  }

  Future<void> moreResources() async {
    _playToken?.cancel();
    model.showSources();
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => SerialContentPage(
            content: widget.content,
            controller: model,
            playFile: widget.playFile,
            startController: false,
            autoDiscover: true)));
    if (!mounted) return;
    // Presentation restores the persisted active selection; management owns
    // directory navigation, while the detail always presents the active show.
    setState(() {
      model.current =
          model.bindings.where((b) => b.active && b.confirmed).firstOrNull;
      model.raw = false;
      _season = null;
      _segment = 0;
      _focused = null;
    });
    if (widget.playFile == null) await _loadProof();
  }

  @override
  Widget build(BuildContext context) {
    _watchTransfer();
    _inProjectionBuild = true;
    _buildProjections.clear(); _buildFileUnits.clear(); _buildAssociations.clear();
    try {
    final localBinding = model.presentationBinding;
    final b = widget.embedded
        ? (localBinding == null || localBinding.directoryFid == 'smart:${widget.content.key}'
            ? smart?.familyBinding ?? localBinding : localBinding)
        : model.current;
    if(widget.embedded && widget.content.contentType=='variety' && smart!=null){
      return VarietyCatalogue(owner:smart!,primary:node('detail-play'),moreFocus:node('more'),libraryFocus:widget.libraryFocus??node('library'),above:widget.aboveFocus,
        moreResources:moreResources,library:widget.onLibrarySearch,details:(slot)=>_resourceDetails(slot:slot),
        play:(slot)async{final file=smart!.selectedMedia[slot];if(file==null)return;final binding=smart!.familyBinding ?? model.store.load(widget.content.key).where((b)=>b.directoryFid=='smart:${widget.content.key}').firstOrNull;_lastPlayFailure=null;final player=smart!.service;player.canSwitchBroken=true;await _playOnce(EpisodeSnapshotFile(file),binding:binding,slot:slot);player.canSwitchBroken=false;player.playerNotice=null;final failure=_lastPlayFailure;_lastPlayFailure=null;if(failure!=null)throw failure;if(player.takeBroken())throw const PlaybackFailure('MEDIA_BROKEN');},
        nextAfter:_varietyAfter);
    }
    if (widget.embedded) {
      final active = b != null && b.active && b.confirmed;
      EpisodeUnit? resumeUnit;
      SerialWatchState? recent;
      final watch = context.watch<MovieWatchStateStore?>();
      if (active && watch != null) {
        for (final unit
            in _project(b, verifiedVideos: _verifiedVideos).units) {
          for (final resource in unit.resources) {
            final state = watch
                .getSerial(_progressFor(resource.file, unit: unit, binding: b));
            if (state?.continuing == true &&
                state!.playedAt != null &&
                (recent == null || state.playedAt!.isAfter(recent.playedAt!))) {
              recent = state;
              resumeUnit = unit;
            }
          }
        }
      }
      final watchState=context.watch<MovieWatchStateStore?>();
      final projected=active ? _project(b,verifiedVideos:_verifiedVideos).units : <EpisodeUnit>[];
      final continuation=watchState?.serialContinuation(model.store.profile,widget.content,available:[
        for(final unit in projected) for(final resource in unit.resources) if(resource.available)
          _progressFor(resource.file,unit:unit,binding:b)]);
      EpisodeSnapshotFile? resumeRaw;
      if(continuation!=null) {
        resumeUnit=projected.where((unit)=>unit.resources.any((r)=>_progressFor(r.file,unit:unit,binding:b).key==continuation.targetKey)).firstOrNull;
        resumeRaw=(b?.snapshot ?? <EpisodeSnapshotFile>[]).where((r)=>r.available && _progressFor(r.file,binding:b).key==continuation.targetKey).firstOrNull;
        recent=resumeUnit!=null ? watchState?.getSerial(_progressFor(resumeUnit.resources.first.file,unit:resumeUnit,binding:b))
          : resumeRaw!=null ? watchState?.getSerial(_progressFor(resumeRaw.file,binding:b)) : null;
      }
      Widget primary(String label, FocusNode focus, VoidCallback callback,
              {bool initial = false}) =>
          SizedBox(
              height: widget.detailPresentation ? UiStyle.actionHeight : 32,
              child: TvTile(
                  focusNode: focus,
                  autofocus: initial,
                  // Style B: the play/prepare action is accent-filled.
                  focusColor: widget.detailPresentation
                      ? (focus == node('detail-play') ? UiStyle.textPrimary : UiStyle.accent)
                      : null,
                  surfaceColor: widget.detailPresentation && focus == node('detail-play') ? UiStyle.accent : null,
                  focusedSurfaceColor: widget.detailPresentation && focus == node('detail-play') ? UiStyle.accent : null,
                  onPressed: callback,
                  onLongPress: widget.detailPresentation&&focus==node('detail-play')
                      ?()=>_resourceDetails(slot:smart?.plan?.target):null,
                  onDirection: (k) {
                    final actions = (widget.detailPresentation
                        ? [
                            if(active || smart!=null) node('detail-play'),
                            node('more'),
                            if(_canCheckNew) node('check-new'),
                            widget.libraryFocus ?? node('library')
                          ]
                        : [
                            widget.libraryFocus ?? node('library'),
                            node('more'),
                            node('back')
                          ]).where((n)=>n.context!=null && n.canRequestFocus).toSet().toList();
                    final index = actions.indexOf(focus);
                    if (k == LogicalKeyboardKey.arrowLeft ||
                        k == LogicalKeyboardKey.arrowRight) {
                      final next =
                          index + (k == LogicalKeyboardKey.arrowRight ? 1 : -1);
                      if (next >= 0 &&
                          next < actions.length &&
                          actions[next].context != null)
                        actions[next].requestFocus();
                      else if (index == 0 && k == LogicalKeyboardKey.arrowLeft)
                        widget.leftFocus?.requestFocus();
                      return KeyEventResult.handled;
                    }
                    if (k == LogicalKeyboardKey.arrowUp) {
                      (widget.aboveFocus ?? widget.libraryFocus ?? _header)
                          .requestFocus();
                      return KeyEventResult.handled;
                    }
                    if (k == LogicalKeyboardKey.arrowDown && active) {
                      _enterGrid(b);
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: Center(child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: widget.detailPresentation && focus == node('detail-play')
                          ? UiStyle.action.copyWith(color: UiStyle.onAccent, fontWeight: FontWeight.w700)
                          : UiStyle.action))));
      return WillPopScope(
          onWillPop: () async {
            if (_inGrid) {
              _leaveGrid();
              return false;
            }
            return true;
          },
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (widget.secondaryActions != null) ...[
              widget.secondaryActions!,
              const SizedBox(height: 8)
            ],
            if(widget.detailPresentation && smart!=null) PreparationProgressView(smart!),
            if(widget.detailPresentation && smart?.discovering==true) Text(smart!.discoveryStatus,style:const TextStyle(color:Colors.amber)),
            if(widget.detailPresentation && smart?.queueStatus.isNotEmpty==true) Text(smart!.queueStatus,style:const TextStyle(color:Colors.white70)),
            if(widget.detailPresentation && smart?.error.isNotEmpty==true) Text(smart!.error,style:const TextStyle(color:Colors.amber)),
            if (widget.detailPresentation)
              Row(children: [
                if(active || smart!=null) SizedBox(
                    width: UiStyle.actionWidth,
                    child: primary(
                        smart!=null && smart!.progress<100 && !(smart!.plan==null && b?.confirmed==true && b?.active==true) ? smart!.progressText : continuation!=null && (continuation.targetKey==null || (resumeUnit==null && resumeRaw==null)) ? '查看选集' : recent?.continuing==true ? '继续观看' : continuation!=null ? continuation.label.replaceAll(' · 待播放','') : '立即播放', node('detail-play'),
                        () async {
                      if(smart?.sampleReady==true){
                        final action=await showDialog<String>(context:context,builder:(ctx)=>SimpleDialog(title:const Text('观看方案'),children:[
                          SimpleDialogOption(onPressed:()=>Navigator.pop(ctx,'play'),child:const Text('继续观看')),
                          SimpleDialogOption(onPressed:()=>Navigator.pop(ctx,'chooseStart'),child:const Text('更改起始集 / 期')),
                          SimpleDialogOption(onPressed:()=>Navigator.pop(ctx,smart!.plan!.cancelled?'resumePreparation':'stopPreparation'),child:Text(smart!.plan!.cancelled?'恢复后续准备':'停止后续准备')),
                          if(smart!.choices[smart!.plan!.target]?.backups.isNotEmpty==true)TvTile(onPressed:()=>Navigator.pop(ctx,'backup'),onLongPress:()=>_resourceDetails(slot:smart!.plan!.target,backup:true),child:const Padding(padding:EdgeInsets.all(12),child:Text('切换备用来源（长按查看）'))),
                        ]));
                        if(!mounted||action==null)return;
                        if(action=='chooseStart'){unawaited(_chooseSmartStart(null));return;}
                        if(action=='backup'){unawaited(_prepareSmart(backup:true));return;}
                        if(action=='stopPreparation'){smart!.cancelFuture();return;}
                        if(action=='resumePreparation'){unawaited(_prepareSmart(slot:smart!.plan!.target));return;}
                      }
                      if(smart!=null && smart!.progress<100 && !(smart!.plan==null && b?.confirmed==true && b?.active==true)){
                        final loc=resumeUnit?.locator;
                        final slot=widget.content.contentType=='movie'?'movie':loc==null?null:smartEpisodeSlot(loc,widget.content.contentType);
                        unawaited(_chooseSmartStart(slot));return;
                      }
                      if (!active) return;
                      if(continuation!=null && (continuation.targetKey==null || (resumeUnit==null && resumeRaw==null))) {_enterGrid(b);return;}
                      final units = _project(b, verifiedVideos: _verifiedVideos)
                          .units;
                      if (resumeUnit==null && resumeRaw!=null) {
                        play(resumeRaw,binding:b);
                      } else if (resumeUnit != null) {
                        selectUnit(resumeUnit, binding: b);
                      } else if (units.isNotEmpty) {
                        selectUnit(units.first, binding: b);
                      } else if (b.snapshot.isNotEmpty) {
                        play(b.snapshot.first, binding: b);
                      }
                    }, initial: true)),
                const SizedBox(width: 12),
                SizedBox(
                    width: _canCheckNew ? 120 : UiStyle.actionWidth,
                    child: primary(widget.content.contentType=='tv'?'查找资源':'更多资源', node('more'), moreResources)),
                if(_canCheckNew)...[
                  const SizedBox(width: 12),
                  SizedBox(width: 120, child: primary(smart!.discovering ? '检查中…' : '检查新集', node('check-new'), () {
                    final current = smart;
                    if (current == null || current.discovering) return;
                    unawaited(current.discover(owner: this).catchError((Object _) {}));
                  })),
                ],
                if (widget.onLibrarySearch != null) ...[
                  const SizedBox(width: 12),
                  SizedBox(
                      width: _canCheckNew ? 120 : UiStyle.actionWidth,
                      child: primary(
                          '片库查找',
                          widget.libraryFocus ?? node('library'),
                          widget.onLibrarySearch!)),
                ],
              ])
            else
              Row(children: [
                if (widget.onLibrarySearch != null)
                  SizedBox(
                      width: 126,
                      child: primary(
                          '片库查找',
                          widget.libraryFocus ?? node('library'),
                          widget.onLibrarySearch!,
                          initial: true)),
                const SizedBox(width: 8),
                SizedBox(
                    width: 166,
                    child: primary('寻找 / 选择资源', node('more'), moreResources)),
                if (widget.onBack != null) ...[
                  const SizedBox(width: 8),
                  SizedBox(
                      width: 82,
                      child: primary('返回', node('back'), widget.onBack!))
                ],
              ]),
            const SizedBox(height: 8),
            if (widget.detailPresentation && recent != null)
              Text(
                  '${recent.displaySlot} · ${Duration(milliseconds: recent.positionMs).toString().split('.').first}',
                  style:
                      const TextStyle(color: UiStyle.secondary, fontSize: 12)),
            if (_playing ||
                _playError != null ||
                model.manualError != null ||
                model.error != null)
              Text(_playError ?? model.manualError ?? model.error ?? '正在验证并播放…',
                  style: const TextStyle(color: Colors.amber, fontSize: 12)),
            if (active)
              Expanded(child: selector(b))
            else
              const Expanded(
                  child: Align(
                      alignment: Alignment.topLeft,
                      child: Text('尚未选择夸克片源',
                          style:
                              TextStyle(color: Colors.white54, fontSize: 13)))),
          ]));
    }
    return WillPopScope(
        onWillPop: () async {
          _playToken?.cancel();
          if (_backWithinResources()) return false;
          return true;
        },
        child: Scaffold(
            backgroundColor: const Color(0xFF12151C),
            body: SafeArea(
                child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(children: [
                            Expanded(
                                child: Text(widget.content.title,
                                    style: const TextStyle(fontSize: 24))),
                            TvTile(
                                focusNode: _header,
                                autofocus: true,
                                onDirection: (k) {
                                  if (k == LogicalKeyboardKey.arrowDown) {
                                    node(_managementActions.first)
                                        .requestFocus();
                                    return KeyEventResult.handled;
                                  }
                                  return KeyEventResult.ignored;
                                },
                                onPressed: back,
                                child: const Padding(
                                    padding: EdgeInsets.all(10),
                                    child: Text('返回')))
                          ]),
                          Wrap(spacing:8, children:[
                            for(final tab in const [('live','实时搜索'),('history','历史记录'),('owned','我的转存')])
                              action('tab-${tab.$1}', '${model.resourceTab==tab.$1 ? '✓ ' : ''}${tab.$2}', () => model.selectResourceTab(tab.$1)),
                            if(model.resourceTab!='live') action('verify-history',model.checkingHistory?'正在核实…':'一键验证历史资源',model.verifyHistory,enabled:!model.checkingHistory),
                            if(model.resourceTab=='owned') action('resume-transfers','核对 / 继续之前的转存',() async {
                              final service=context.read<PlaybackController>();
                              final account=await service.quark.workspaceAccount();
                              if(account==null)return;
                              final record=await service.discoveryStorage.readCritical('serial-transfer-batch:v1:$account:${model.store.profile}:${widget.content.key}');
                              final files=[for(final row in (record?['selected'] as List? ?? [])) if(row is Map)deserializeSerialFile(row,const ShareCandidate(shareId:'owned',name:'转存任务'))];
                              if(mounted)await Navigator.push(context,MaterialPageRoute(builder:(_)=>SerialTransferPage(service:service,target:widget.content,store:model.store,files:files)));
                              if(mounted){model.bindings..clear()..addAll(model.store.load(widget.content.key));setState((){});}
                            }),
                          ]),
                          SizedBox(
                              height: 30,
                              child: Text(
                                  _playError ??
                                      model.manualError ??
                                      model.error ??
                                      (_playing
                                          ? '正在验证并播放…'
                                          : model.loading
                                              ? b == null
                                                  ? '正在搜索，候选逐步追加…'
                                                  : '正在读取目录…'
                                              : b?.extracted == true &&
                                                      b!.snapshot.any(
                                                          (r) => !r.available)
                                                  ? '${b.extractionStatus} · 原始 ZIP / 重新解压可核实恢复'
                                                  : b?.complete == false
                                                      ? '当前目录为部分列表 · 不代表缺集'
                                                      : b == null &&
                                                              model.searched
                                                          ? (model.resourceCandidates
                                                                  .isEmpty
                                                              ? '搜索完成，暂无可读候选'
                                                              : '搜索完成 · 可选择候选目录')
                                                          : '仅显示当前目录，画质标签由名称推断'),
                                  style: const TextStyle(
                                      color: Colors.amber, fontSize: 13))),
                          if (b != null) ...[
                            Text(
                                '${b.confirmed ? (b.userConfirmed ? '✓ 你已确认' : '✓ 系统确认') : b.extracted ? b.extractionStatus : '疑似目录 · 未绑定'} · ${b.active ? '当前片源' : b.confirmed ? '备用片源' : '候选'} · ${b.directoryPath.isEmpty ? b.share.name : b.directoryPath}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: Colors.white70, fontSize: 13)),
                            Wrap(spacing: 8, children: [
                              if (!b.userConfirmed)
                                action(
                                    'confirm', '✓ 确认是《${widget.content.title}》',
                                    () {
                                  model.confirmCurrent();
                                },
                                    enabled: !_playing &&
                                        !model.loading &&
                                        b.lastRefresh != null),
                              if (b.confirmed && !b.active)
                                action('activate', '设为当前片源', () {
                                  model.activate(b);
                                }),
                              action('raw', '查看原始目录', _showRaw),
                              action('transfer-selected', '选择文件 / 批量转存', () async {
                                final files=b.snapshot.where((r)=>r.available && !r.file.directory && !r.file.accountOwned && (r.file.isVideo || r.file.name.toLowerCase().endsWith('.zip'))).map((r)=>r.file).toList();
                                final service=context.read<PlaybackController>();
                                await Navigator.push(context,MaterialPageRoute(builder:(_)=>SerialTransferPage(service:service,target:widget.content,store:model.store,files:files)));
                                if(mounted) { model.bindings..clear()..addAll(model.store.load(widget.content.key)); setState((){}); }
                              }),
                              if (b.extracted && b.sourceArchives.isNotEmpty)
                                action('original-zip', '原始 ZIP / 重新解压', () {
                                  final f = b.sourceArchives.first;
                                  model.openDirectory(
                                      f.share,
                                      f.parentId,
                                      f.path.substring(
                                          0, f.path.lastIndexOf('/')),
                                      push: true);
                                }),
                              if (model.raw)
                                action('selector', '选集视图',
                                    () => setState(() => model.raw = false)),
                              action('refresh', '刷新当前目录', () {
                                model.refresh();
                              }, enabled: !model.loading),
                              if(model.refreshPolicy != null)
                                action('tracking',model.refreshPolicy!.mode=='auto'?'自动检查：开':'自动检查：关',_trackingMenu),
                              action('sources', '片源与候选', () {
                                setState(() {
                                  model.showSources();
                                  _season = null;
                                  _segment = 0;
                                  _focused = null;
                                });
                              }),
                              if(model.hasSelection && b.kind=='tv')
                                action('release-selection','解除选源',() async {
                                  final release=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
                                    title:const Text('解除选源？'),content:const Text('保留片源、已看和续播记录；重新搜索后可再次选择。'),
                                    actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('返回')),
                                      TextButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('解除选源'))]));
                                  if(release==true && mounted) {try {await model.releaseSelection();} catch(_) {if(mounted)setState(()=>_playError='解除选源未完成，请重试');}}
                                }),
                              action('batch', '批量指定集数', () => assignFiles(b)),
                              if (model.manualAssignments.isNotEmpty)
                                action(
                                    'manual', '人工指定 / 取消', manageAssignments),
                            ]),
                            Expanded(
                                child:
                                    model.raw ? rawDirectory(b) : selector(b)),
                          ] else ...[
                            Row(children: [
                              action('search', model.loading ? '正在搜索…' : '重新搜索',
                                  () {
                                model.discover();
                              }, enabled: !model.loading),
                              if (model.manualAssignments.isNotEmpty)
                                action(
                                    'manual', '人工指定 / 取消', manageAssignments),
                              const SizedBox(width: 10),
                              const Expanded(
                                  child: Text('先查看目录，再确认节目；不需要先播放',
                                      style: TextStyle(
                                          color: Colors.white54, fontSize: 13)))
                            ]),
                            Expanded(
                                child: ListView(key:const PageStorageKey('serial-search-results'),children: [
                              for (final source in model.resourceCandidates)
                                Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: TvTile(
                                        key: ValueKey(source.identity),
                                        focusNode:node('source:${source.identity}'),
                                        onFocusChanged:(focused){if(focused)model.freezeCandidateOrder();},
                                        onPressed: () {_rememberNavigationFocus();model.view(source);},
                                        child: Padding(
                                            padding: const EdgeInsets.all(12),
                                            child: Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                                              Wrap(crossAxisAlignment:WrapCrossAlignment.center,spacing:8,children:[
                                                Text('${source.extracted ? '${source.active ? '✓ 当前片源 · ' : ''}${source.extractionStatus}' : source.active ? '✓ 当前片源' : source.confirmed ? '备用片源' : '候选目录'} · ${source.share.name}'),
                                                if(model.recommendedIdentity==source.identity) const Text('推荐',style:TextStyle(color:Colors.greenAccent,fontWeight:FontWeight.bold))]),
                                              Text('${model.verificationLabel(source)} · ${model.candidateDisplay(source).directoryPath} · ${model.candidateDisplay(source).snapshot.where((r) => r.file.isVideo && r.available).length} 个常规视频')]))))
                            ])),
                          ]
                        ])))));
    } finally {
      _inProjectionBuild = false;
      _buildProjections.clear(); _buildFileUnits.clear(); _buildAssociations.clear();
    }
  }

  @override
  void dispose() {
    smart?.releasePage(this);
    smart?.detachView(this);
    smart?.removeListener(_smartChanged);
    _smartRebuild?.cancel();
    if(smart?.onPublished==_publishPrepared)smart?.onPublished=null;
    _observedTransfer?.removeListener(_transferChanged);
    WidgetsBinding.instance.removeObserver(this);
    _playToken?.cancel();
    model.removeListener(_changed);
    if (widget.controller == null) model.dispose();
    _header.dispose();
    _focusedKey.dispose();
    for (final n in _nodes.values) n.dispose();
    super.dispose();
  }
}
