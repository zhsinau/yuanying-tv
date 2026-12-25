import '../playback/playback_priority.dart';
import '../playback/local_range_proxy.dart';
import '../playback/manual_resource_preference.dart';
import '../playback/context_qualification.dart';
import 'package:flutter/services.dart';
import 'ui_style.dart';
import '../providers/watchlist.dart';
import 'manual_archive_resources.dart';
import 'web_search_page.dart';
import '../playback/search_provider.dart';

import '../playback/candidate_display_policy.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/content_item.dart';
import '../providers/personalization.dart';
import '../playback/movie_session.dart';
import '../playback/movie_watch_state.dart';
import '../playback/playback_controller.dart';
import '../playback/resource.dart';
import '../playback/pansou.dart';
import '../playback/search_trace.dart';
import 'navigation_row.dart';
import 'tv_tile.dart';
import 'source_health_panel.dart';

class MoviePlaybackActions extends StatefulWidget {
  final ContentItem movie;
  final VoidCallback? onLibrarySearch, onBack, focusUp, focusLeft;
  final Future<void> Function()? onPrimaryPlay;
  final FocusNode? libraryFocus, primaryFocus;
  final bool detailPresentation;
  const MoviePlaybackActions(
      {super.key,
      required this.movie,
      this.onLibrarySearch,
      this.onBack,
      this.focusUp,
      this.focusLeft,
      this.onPrimaryPlay,
      this.libraryFocus,
      this.primaryFocus,
      this.detailPresentation = false});
  @override
  State<MoviePlaybackActions> createState() => _MoviePlaybackActionsState();
}

class _MoviePlaybackActionsState extends State<MoviePlaybackActions>
    with SingleTickerProviderStateMixin {
  late PlaybackController _service;
  late MovieSession _session;
  late final AnimationController _pulse = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1400));
  // The lamp only breathes while searching; an always-repeating controller
  // would keep the TV rendering frames on an idle detail page.
  void _syncPulse() {
    final breathing = _session.state == MovieResourceState.searching ||
        _session.state == MovieResourceState.playableSearching ||
        _session.state == MovieResourceState.suspectedOnly &&
            _session.discovering;
    if (breathing && !_pulse.isAnimating)
      _pulse.repeat(reverse: true);
    else if (!breathing) _pulse.stop();
  }
  bool _playing = false;
  VerifiedMovieResource? _historyResource;
  String? _manualSelectedId, _manualSelectedOwner, _historyOwner, _historyAccount;
  int _preferenceGeneration=0;
  Cancellation? _preferenceToken;
  VerifiedMovieResource? get _defaultResource=>_historyOwner==context.read<Personalization>().activeId && !_service.watch.isWatched(_historyOwner!,widget.movie) ? (_historyResource ?? _session.defaultResource) : _session.defaultResource;
  void _manualChoice(String id) {
    _preferenceGeneration++;_preferenceToken?.cancel();_historyResource=null;_manualSelectedId=id;_manualSelectedOwner=context.read<Personalization>().activeId;
  }
  Future<void> _restorePreference() => PlaybackPriority.shared.inBackground(_restorePreferenceBackground);
  Future<void> _restorePreferenceBackground() async {
    final generation=++_preferenceGeneration, session=_session;
    final token=Cancellation();_preferenceToken?.cancel();_preferenceToken=token;
    session.lifetime.attach(token.cancel);
    final owner=context.read<Personalization>().activeId;
    try {
      if(_service.watch.isWatched(owner,widget.movie))return;
      final account=await _service.quark.workspaceAccount();
      if(account==null || token.cancelled)return;
      final old=ManualResourcePreference(_service.preferences).readForMovie(account,owner,widget.movie,
        historical:_service.watch.getForMovie(owner,widget.movie)?.item);
      if(old==null)return;
      final files=await _service.quark.listResource(old,token);
      final fresh=files.where((f)=>ManualResourcePreference.sameFile(old,f)).firstOrNull;
      if(fresh==null)return;
      final media=await PlaybackPriority.shared.readOnly(token,()=>_service.mediaReadiness.prepare(_service.quark,fresh,token));token.check();
      if(!mounted || generation!=_preferenceGeneration || !identical(session,_session) || _playing || context.read<Personalization>().activeId!=owner)return;
      // Reuse the frozen qualifier for presentation; it does not select or rank resources here.
      final qualification=ContextQualifier.qualify(widget.movie,fresh,files);
      if(MovieCandidateDisplayPolicy.hardConflict(widget.movie,fresh,qualification))return;
      if(await _service.quark.workspaceAccount()!=account)return;
      if(!mounted || token.cancelled || generation!=_preferenceGeneration || context.read<Personalization>().activeId!=owner || _service.watch.isWatched(owner,widget.movie))return;
      setState((){_historyOwner=owner;_historyAccount=account;_historyResource=VerifiedMovieResource(fresh,qualification,media,userConfirmed:true);});
      _checkWish();
    } catch(_) {/* A transient miss never deletes the saved preference. */}
    finally {session.lifetime.detach(token.cancel);token.cancel();}
  }

  String? _failure, _lastUiState, _lastProgressUi;
  final _wantedFocus = FocusNode(), _moreFocus = FocusNode();
  @override
  void initState() {
    super.initState();
    _service = context.read<PlaybackController>();
    _attach();
    _syncPulse();
  }

  void _attach() {
    _session = _service.openMovie(widget.movie);
    _session.addListener(_updated);
    _historyResource=null;_manualSelectedId=null;
    unawaited(_restorePreference());
  }

  void _updated() {
    if (!mounted) return;
    _syncPulse();
    setState(() {});
    if (_waiting) _checkWish();
  }

  @override
  void didUpdateWidget(MoviePlaybackActions old) {
    super.didUpdateWidget(old);
    if (old.movie.key != widget.movie.key) {
      _dropWish();
      _session.removeListener(_updated);
      _service.leaveMovie(_session);
      _attach();
      _syncPulse();
    } else {
      _session.updateMetadata(widget.movie);
    }
  }

  /// Play was pressed before a source was ready: it starts by itself then.
  final _wish = Stopwatch(), _found = Stopwatch();
  Timer? _wishTick;
  bool get _waiting => _wishTick != null;
  void _startWish() {
    if (_waiting) return;
    searchTrace('moviePlayWish', {'sessionId': _session.id, 'state': _session.state.name});
    _wish..reset()..start();
    _found..stop()..reset();
    _failure = null;
    _wishTick = Timer.periodic(const Duration(seconds: 1), (_) => _checkWish());
    setState(() {});
  }

  void _dropWish() {
    _wishTick?.cancel();
    _wishTick = null;
  }

  void _checkWish() {
    if (!_waiting || !mounted) return;
    final life = WidgetsBinding.instance.lifecycleState;
    if (_playing || life != null && life != AppLifecycleState.resumed || ModalRoute.of(context)?.isCurrent == false) {
      setState(_dropWish);
      return;
    }
    if (_defaultResource != null) {
      _found.start();
      // Something better may be a moment away; nothing better is worth a long wait.
      if (_historyResource != null || !_session.discovering || _session.state == MovieResourceState.ready ||
          _found.elapsed >= const Duration(seconds: 3)) {
        _dropWish();
        unawaited(_play());
        return;
      }
    } else if (!_session.discovering) {
      _dropWish();
    }
    setState(() {});
  }

  Future<void> _play() => PlaybackPriority.shared.user(() async {
    for (var moves = 0; moves < 4; moves++) {
      final played = _defaultResource;
      await _play9016(notice: moves == 0 ? null : '上一个文件放不了，已自动换成另一个来源');
      if (!mounted || played == null || !_service.takeBroken()) return;
      _historyResource = null;
      _manualSelectedId = null;
      final next = _session.moveOnFrom(played);
      setState(() => _failure = next == null
          ? '这个文件放不了（文件坏了，或这台设备不支持它的格式），暂时没有其他来源，可稍后再试'
          : '这个文件放不了，正在换下一个来源…');
      if (next == null) return;
      // The page is only back a moment after the player has closed.
      for (var i = 0; i < 50 && mounted && WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (!mounted) return;
      setState(() => _failure = null);
    }
  });
  Future<void> _play9016({String? notice}) async {
    var resource = _defaultResource;
    if (_playing || resource == null) return;
    searchTrace('playStartup', {
      'stage': 'T0_play_pressed',
      'sessionId': _session.id,
      'monotonicMicros': TimelineClock.now,
      'filename': resource.file.name
    });
    final preferenceGeneration=++_preferenceGeneration;
    _preferenceToken?.cancel();
    final owner=context.read<Personalization>().activeId, started=DateTime.now();
    final explicitlySelected=_manualSelectedId==resource.file.identity.id && _manualSelectedOwner==owner;
    setState(() => _playing = true);
    _session.setPlaying(true);
    final token = Cancellation();
    _session.lifetime.attach(token.cancel);
    try {
      final preferenceAccount=explicitlySelected || identical(resource,_historyResource) ? await _service.quark.workspaceAccount() : null;
      if(identical(resource,_historyResource) && preferenceAccount!=_historyAccount) {
        _historyResource=null;resource=_session.defaultResource;
        if(!mounted || resource==null)return;
      }
      // Re-sign stale in-memory media; never resurrect a persisted CDN URL.
      var media = resource.media;
      if (!resource.fresh) {
        media = await _service.mediaReadiness.prepare(_service.quark,resource.file,token);
        token.check();
        _session.refreshVerifiedMedia(resource, media);
      }
      if (!mounted || context.read<Personalization>().activeId!=owner || preferenceGeneration!=_preferenceGeneration) return;
      _service.canSwitchBroken = _session.hasOther(resource);
      _service.playerNotice = notice;
      await _service.play(resource.file,
          movie: widget.movie,
          profileId: owner,
          preparedMedia: media);
      final saved=_service.watch.getForMovie(owner,widget.movie);
      if(explicitlySelected && preferenceGeneration==_preferenceGeneration && saved!=null &&
          (!saved.playedAt.isBefore(started) || saved.completedAt?.isBefore(started)==false) && saved.lastResourceId==resource.file.identity.id && (saved.positionMs>0 || saved.watched)) {
        final account=await _service.quark.workspaceAccount();
        if(account!=null && account==preferenceAccount && preferenceGeneration==_preferenceGeneration) {
          try {await ManualResourcePreference(_service.preferences).save(account,owner,widget.movie.key,resource.file,movie:widget.movie);} catch(_) {
            searchTrace('manualPreferenceSaveFailed',{'scope':'movie'});
          }
        }
      }
    } catch (e) {
      if(identical(_historyResource,resource))_historyResource=null;
      searchTrace('moviePlayFailure', {
        'sessionId': _session.id,
        'kind': e is PlaybackFailure ? e.kind : e.runtimeType.toString()
      });
      if (mounted)
        setState(
            () => _failure = e is PlaybackFailure ? e.message : '资源播放失败，请更换资源');
    } finally {
      _session.lifetime.detach(token.cancel);
      token.cancel();
      if (mounted) {
        _session.setPlaying(false);
        setState(() => _playing = false);
      }
    }
  }

  Future<void> _manualPlay(ShareFile file,{ResolvedMedia? media}) => PlaybackPriority.shared.user(()=>_manualPlay9016(file,media:media));
  Future<void> _manualPlay9016(ShareFile file,{ResolvedMedia? media}) async {
    _manualChoice(file.identity.id);
    final generation=_preferenceGeneration, owner=context.read<Personalization>().activeId, started=DateTime.now();
    final account=await _service.quark.workspaceAccount();
    if(!mounted || generation!=_preferenceGeneration)return;
    _session.setPlaying(true);
    try { await _service.play(file,movie:widget.movie,profileId:owner,preparedMedia:media); }
    finally { if(mounted)_session.setPlaying(false); }
    final saved=_service.watch.getForMovie(owner,widget.movie);
    if(account!=null && generation==_preferenceGeneration && saved!=null && (!saved.playedAt.isBefore(started) || saved.completedAt?.isBefore(started)==false) &&
        saved.lastResourceId==file.identity.id && (saved.positionMs>0 || saved.watched) && await _service.quark.workspaceAccount()==account) {
      try {await ManualResourcePreference(_service.preferences).save(account,owner,widget.movie.key,file,movie:widget.movie);} catch(_) {
        searchTrace('manualPreferenceSaveFailed',{'scope':'movie'});
      }
    }
  }

  CandidateDisplayPreset get _morePreset =>
      CandidateDisplayPreferences.load(_service.preferences, 'movie');
  Future<void> _more() async {
    if (_waiting) setState(_dropWish);
    final preferSuspected = _session.defaultResource == null &&
        _session.candidatesForDisplay(_morePreset).isNotEmpty;
    final selection = Cancellation();
    bool open = true, busy = false, manualBusy = false;
    String? failure;
    final manual = ValueNotifier<List<ShareCandidate>>([]);
    final manualState = ValueNotifier<String>('继续搜索人工候选…');
    final discovery = Cancellation();
    _session.attachDiscovery(discovery);
    Future<void> searchManual() async {
      if (manualBusy || !open) return;
      manualBusy = true;
      manualState.value = '继续搜索人工候选…';
      try {
        await PlaybackPriority.shared.inBackground(()=>_service.movieManualResourceSearch.collect(
            SearchQuery(widget.movie.title,
                title: widget.movie.title,
                originalTitle: widget.movie.originalTitle,
                year: widget.movie.year,
                mediaType: 'movie'),
            cancellation: discovery,
            exhaustive: true,
            liveOnly: true, enough: 48, onDiscovered: (r) {
          if (open &&
              !discovery.cancelled &&
              !manual.value.any((s) => s.shareId == r.candidate.shareId))
            manual.value = [...manual.value, r.candidate];
        }, accept: (r, t) async {
          final listing = await _service.quark
              .listSerialDirectory(r.candidate, '0', '', t, maxPages: 1);
          return listing.files.any((f) =>
              f.directory ||
              f.isVideo ||
              RecoverableArchivePolicy.supported(f));
        }));
        if (open && !discovery.cancelled)
          manualState.value = manual.value.isEmpty ? '人工搜索完成，暂无可读候选' : '人工搜索完成';
      } catch (e) {
        if (open && !discovery.cancelled)
          manualState.value = '部分来源或目录连接暂不可用；已有候选保留';
      } finally {
        manualBusy = false;
      }
    }

    unawaited(searchManual());
    _session.moreResources();
    try {
      await showDialog<void>(
          context: context,
          builder: (ctx) => StatefulBuilder(
              builder: (ctx, setDialog) => Dialog(
                  child: SizedBox(
                      width: 760,
                      height: 500,
                      child: AnimatedBuilder(
                          animation: _session,
                          builder: (context, _) => Column(children: [
                                const Padding(
                                    padding: EdgeInsets.all(14),
                                    child: Text('更多资源',
                                        style: TextStyle(fontSize: 24))),
                                Expanded(
                                    child: ListView(children: [
                                  if (_session.resources.isNotEmpty)
                                    const Padding(
                                        padding: EdgeInsets.all(10),
                                        child: Text('已确认资源',
                                            style: TextStyle(
                                                color: Colors.greenAccent))),
                                  for (final resource
                                      in _session.displayedResources)
                                    TvTile(
                                        autofocus: !preferSuspected &&
                                            identical(resource,
                                                _session.defaultResource),
                                        onPressed: () {
                                          if (busy) return;
                                          _manualChoice(resource.file.identity.id);
                                          _session.select(resource);
                                          Navigator.pop(ctx);
                                        },
                                        child: Padding(
                                            padding: const EdgeInsets.all(12),
                                            child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                      '${identical(resource, _session.defaultResource) ? '✓ ' : ''}${resource.label}${resource.userConfirmed ? ' · 已由你选择' : ''}'),
                                                  Text(resource.file.name,
                                                      style:
                                                          UiStyle.searchMain),
                                                ]))),
                                  for (final identityConfirmed in [
                                    true,
                                    false
                                  ]) ...[
                                    if (_session
                                        .candidatesForDisplay(_morePreset)
                                        .any((r) =>
                                            r.qualification.confirmed ==
                                            identityConfirmed))
                                      Padding(
                                          padding: const EdgeInsets.all(10),
                                          child: Text(
                                              identityConfirmed
                                                  ? '身份已确认 · 待播放验证'
                                                  : '可能匹配 · ${_session.candidatesForDisplay(_morePreset).where((r) => !r.qualification.confirmed).map((r) => r.file.share.shareId).toSet().length} 个分享',
                                              style: TextStyle(
                                                  color: identityConfirmed
                                                      ? Colors.greenAccent
                                                      : Colors.amber))),
                                    for (final candidate in _session
                                        .candidatesForDisplay(_morePreset)
                                        .where((r) =>
                                            r.qualification.confirmed ==
                                            identityConfirmed))
                                      TvTile(
                                          autofocus: preferSuspected &&
                                              candidate.file.identity.id ==
                                                  _session
                                                      .candidatesForDisplay(
                                                          _morePreset)
                                                      .first
                                                      .file
                                                      .identity
                                                      .id,
                                          onPressed: () async {
                                            if (busy) return;
                                            setDialog(() {
                                              busy = true;
                                              failure = null;
                                            });
                                            try {
                                              _manualChoice(candidate.file.identity.id);
                                              await _session.selectSuspected(
                                                  candidate,
                                                  cancellation: selection,
                                                  displayPreset: _morePreset);
                                              if (!open || !mounted) return;
                                              Navigator.pop(ctx);
                                              unawaited(_play());
                                            } catch (e) {
                                              if (open && mounted)
                                                setDialog(() => failure =
                                                    e is PlaybackFailure
                                                        ? e.message
                                                        : '验证失败，请选择其他资源');
                                            } finally {
                                              if (open && mounted)
                                                setDialog(() => busy = false);
                                            }
                                          },
                                          child: Padding(
                                              padding: const EdgeInsets.all(12),
                                              child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                        candidate.qualification
                                                                .confirmed
                                                            ? '已确认匹配 · 选择后验证播放'
                                                            : '疑似匹配 · 选择后验证播放',
                                                        style: TextStyle(
                                                            color: candidate
                                                                    .qualification
                                                                    .confirmed
                                                                ? Colors
                                                                    .greenAccent
                                                                : Colors
                                                                    .amber)),
                                                    Text(candidate.file.name,
                                                        style:
                                                            UiStyle.searchMain),
                                                    Text(
                                                        '${SourceHealthPanel.label(candidate.file.share.source)} · ${candidate.file.share.name}',
                                                        style: const TextStyle(
                                                            fontSize: 12,
                                                            color: Colors
                                                                .white70)),
                                                    Text(candidate.file.path,
                                                        style: const TextStyle(
                                                            fontSize: 12,
                                                            color: Colors
                                                                .white70)),
                                                    Text(
                                                        [
                                                          if (candidate
                                                                  .qualification
                                                                  .resolution !=
                                                              null)
                                                            '${candidate.qualification.resolution}P',
                                                          ...candidate
                                                              .qualification
                                                              .tags,
                                                          '${(candidate.file.size / 1e9).toStringAsFixed(1)} GB',
                                                          if (candidate.file
                                                                  .duration >
                                                              0)
                                                            '${(candidate.file.duration / 60).round()} 分钟'
                                                        ].join(' · '),
                                                        style: const TextStyle(
                                                            fontSize: 12)),
                                                  ]))),
                                  ],
                                  if (_session.manualArchives.isNotEmpty)
                                    const Padding(
                                        padding: EdgeInsets.all(10),
                                        child: Text('压缩包 · 尚未成为可播放资源',
                                            style: TextStyle(
                                                color: Colors.amber))),
                                  for (final archive in _session.manualArchives)
                                    TvTile(
                                        onLongPress: () async {
                                          if(busy || !await showArchiveActionMenu(ctx) || !ctx.mounted)return;
                                          setDialog(()=>busy=true);
                                          try {await showManualArchive(ctx,_service,widget.movie,archive,
                                            playFile:(file,media)=>_manualPlay(file,media:media));}
                                          finally {if(open && mounted)setDialog(()=>busy=false);}
                                        },
                                        onPressed: () async {
                                          if (busy) return;
                                          setDialog(() => busy = true);
                                          try {
                                            await showManualArchive(
                                                ctx,
                                                _service,
                                                widget.movie,
                                                archive,playFile:(file,media)=>_manualPlay(file,media:media));
                                          } finally {
                                            if (open && mounted)
                                              setDialog(() => busy = false);
                                          }
                                        },
                                        child: Padding(
                                            padding: const EdgeInsets.all(10),
                                            child: Text(
                                                '疑似 / 需解压 · ${archive.name} · ${(archive.size / 1e9).toStringAsFixed(1)} GB\n${archive.path}',
                                                style: const TextStyle(
                                                    fontSize: 12,
                                                    color: Colors.amber)))),
                                  ValueListenableBuilder<List<ShareCandidate>>(
                                      valueListenable: manual,
                                      builder:
                                          (context, rows, _) => Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment
                                                          .stretch,
                                                  children: [
                                                    if (rows.isNotEmpty)
                                                      const Padding(
                                                          padding:
                                                              EdgeInsets.all(
                                                                  10),
                                                          child: Text(
                                                              '人工候选目录 · 需自行选择与验证',
                                                              style: TextStyle(
                                                                  color: Colors
                                                                      .amber))),
                                                    for (final share in rows)
                                                      TvTile(
                                                          key: ValueKey(
                                                              'manual:${share.shareId}'),
                                                          onPressed: () async {
                                                            if (busy) return;
                                                            final browser =
                                                                GlobalKey<
                                                                    WebSearchPageState>();
                                                            await Navigator.push(
                                                                ctx,
                                                                MaterialPageRoute(
                                                                    builder: (page) => WillPopScope(
                                                                        onWillPop: () async =>
                                                                            !(browser.currentState?.handleBack() ??
                                                                                false),
                                                                        child: Scaffold(
                                                                            body: WebSearchPage(
                                                                                archiveTarget: widget.movie,
                                                                                key: browser,
                                                                                initialShare: share,
                                                                                playVideo:(file)=>_manualPlay(file),
                                                                                playPreparedVideo:(file,media)=>_manualPlay(file,media:media),
                                                                                focusHeader: () {},
                                                                                focusDock: () {},
                                                                                showSettings: () {})))));
                                                          },
                                                          child: Padding(
                                                              padding:
                                                                  const EdgeInsets
                                                                      .all(10),
                                                              child: Text(
                                                                  '${SourceHealthPanel.label(share.source)} · ${share.name}'))),
                                                  ])),
                                ])),
                                ValueListenableBuilder<String>(
                                    valueListenable: manualState,
                                    builder: (context, state, _) => Padding(
                                        padding: const EdgeInsets.all(6),
                                        child: Text(state,
                                            style: const TextStyle(
                                                fontSize: 12,
                                                color: Colors.amber)))),
                                Padding(
                                    padding: const EdgeInsets.all(10),
                                    child: Text(
                                        failure ??
                                            (busy
                                                ? '正在验证所选资源…'
                                                : _session.archiveLoading
                                                    ? '正在云解压片源…'
                                                    : _session.deepLoading
                                                        ? '继续寻找更多片源…'
                                                        : _session
                                                                .deepHadNewResources
                                                            ? '搜索完成'
                                                            : '未发现更多资源'),
                                        style: TextStyle(
                                            color: failure != null
                                                ? Colors.orangeAccent
                                                : null))),
                                Row(children: [
                                  if (!_session.deepLoading)
                                    Expanded(
                                        child: TvTile(
                                            onPressed: () {
                                              if (!busy) {
                                                setDialog(() => failure = null);
                                                _session.moreResources();
                                                unawaited(searchManual());
                                              }
                                            },
                                            child: const Padding(
                                                padding: EdgeInsets.all(10),
                                                child: Center(
                                                    child: Text('重新搜索'))))),
                                  Expanded(
                                      child: TvTile(
                                          autofocus:
                                              _session.resources.isEmpty &&
                                                  _session
                                                      .candidatesForDisplay(
                                                          _morePreset)
                                                      .isEmpty,
                                          onPressed: () => Navigator.pop(ctx),
                                          child: const Padding(
                                              padding: EdgeInsets.all(10),
                                              child: Center(
                                                  child: Text('返回详情'))))),
                                ]),
                              ]))))));
    } finally {
      open = false;
      selection.cancel();
      _session.detachDiscovery(discovery);
      discovery.cancel();
      manual.dispose();
      manualState.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final resource=_defaultResource;
    final state = resource!=null && identical(resource,_historyResource) ? MovieResourceState.ready : _session.state;
    final signature =
        '${state.name}:${_session.discovering}:${_session.suspectedShareCount}:${_session.resources.length}';
    if (signature != _lastUiState) {
      _lastUiState = signature;
      searchTrace('movieUiState', {
        'sessionId': _session.id,
        'movie': widget.movie.title,
        'state': state.name,
        'discovering': _session.discovering,
        'suspectedShares': _session.suspectedShareCount,
        'verified': _session.resources.length
      });
    }
    final watch = context.watch<MovieWatchStateStore>(),
        owner = context.read<Personalization>().activeId;
    final saved = watch.getForMovie(owner, widget.movie);
    final progressSignature =
        '$owner:${widget.movie.providerIds}:${saved?.positionMs}:${saved?.watched}';
    if (progressSignature != _lastProgressUi) {
      _lastProgressUi = progressSignature;
      final id = MovieWatchStateStore.movieId(widget.movie);
      searchTrace('movieProgressDetails', {
        'namespace': id == null
            ? 'none'
            : id.startsWith('douban:')
                ? 'douban'
                : 'tmdb',
        'tmdbPresent': widget.movie.providerIds['tmdb']?.isNotEmpty == true,
        'doubanPresent': widget.movie.providerIds['douban']?.isNotEmpty == true,
        'profile': searchShareKey(owner),
        'work': id == null ? null : searchShareKey(id),
        'positionMs': saved?.positionMs,
        'watched': saved?.watched,
        'continuing': saved?.continuing == true
      });
    }
    final breathing = state == MovieResourceState.searching ||
        state == MovieResourceState.playableSearching ||
        state == MovieResourceState.suspectedOnly && _session.discovering;
    final color = state == MovieResourceState.searching ||
            state == MovieResourceState.suspectedOnly ||
            state == MovieResourceState.temporarilyUnavailable
        ? Colors.amber
        : state == MovieResourceState.noResource
            ? Colors.redAccent
            : Colors.greenAccent;
    final text = state == MovieResourceState.suspectedOnly &&
            _session.displayedSuspected.every((r) => r.qualification.confirmed)
        ? '发现已确认片源 · 待播放验证'
        : state == MovieResourceState.suspectedOnly
            ? '发现 ${_session.suspectedShareCount} 个疑似资源${_session.discovering ? ' · 继续搜索中' : ''}'
            : state == MovieResourceState.searching
                ? (_session.archiveLoading ? '正在云解压片源…' : '正在寻找片源…')
                : state == MovieResourceState.temporarilyUnavailable
                    ? '资源连接暂时失败'
                    : state == MovieResourceState.noResource
                        ? '未找到资源'
                        : state == MovieResourceState.playableSearching
                            ? '${resource?.label ?? ''}${_session.loading || _session.deepLoading ? ' · 继续寻找 4K…' : ' · 可播放'}'
                            : resource?.label ?? '';
    if (widget.detailPresentation)
      return _detail(state, resource, saved, owner);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (_waiting) Text(_wishText, style: const TextStyle(fontSize: 13)),
      if (saved?.continuing == true)
        Text(
            '继续观看 ${Duration(milliseconds: saved!.positionMs).toString().split('.').first}',
            style: const TextStyle(fontSize: 13)),
      Row(children: [
        AnimatedBuilder(
            animation: _pulse,
            builder: (_, __) => Opacity(
                opacity: breathing ? .35 + .65 * _pulse.value : 1,
                child: Container(
                    width: 9,
                    height: 9,
                    decoration:
                        BoxDecoration(color: color, shape: BoxShape.circle)))),
        const SizedBox(width: 8),
        Expanded(
            child: Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13)))
      ]),
      if (resource != null)
        Text(resource.file.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: Colors.white70)),
      if (_failure != null || _session.error != null)
        Text(_failure ?? _session.error!,
            style: const TextStyle(fontSize: 13, color: Colors.orangeAccent)),
      const SizedBox(height: 6),
      NavigationRow(
          onUp: widget.focusUp ?? () {},
          onDown: () {},
          child: Row(children: [
            for (final action in <(String, VoidCallback, FocusNode?)>[
              (
                _playing
                    ? '正在启动…'
                    : state == MovieResourceState.suspectedOnly
                        ? '查看资源'
                        : state == MovieResourceState.noResource ||
                                state ==
                                    MovieResourceState.temporarilyUnavailable
                            ? '重试'
                            : '播放',
                () {
                  if (_playing || _waiting) return;
                  if (state == MovieResourceState.suspectedOnly) {
                    unawaited(_more());
                  } else if (state == MovieResourceState.noResource ||
                      state == MovieResourceState.temporarilyUnavailable) {
                    setState(() => _failure = null);
                    _session.retry();
                  } else if (resource != null) {
                    unawaited(_play());
                  } else {
                    _startWish();
                  }
                },
                null
              ),
              ('更多资源', _more, null),
              if (widget.onLibrarySearch != null)
                ('片库查找', widget.onLibrarySearch!, widget.libraryFocus),
              if (widget.onBack != null) ('返回', widget.onBack!, null),
            ]) ...[
              Expanded(
                  child: TvTile(
                      autofocus: ['播放', '重试', '查看资源'].contains(action.$1),
                      focusNode: action.$3,
                      onPressed: action.$2,
                      child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          child: Center(
                              child: Text(action.$1,
                                  style: TextStyle(
                                      fontSize: 14,
                                      color:
                                          action.$1 == '播放' && resource == null
                                              ? Colors.white38
                                              : Colors.white)))))),
              const SizedBox(width: 8)
            ],
          ])),
    ]);
  }

  Widget _resourceLamp(MovieResourceState state) {
    final breathing = state == MovieResourceState.searching ||
        state == MovieResourceState.playableSearching ||
        state == MovieResourceState.suspectedOnly && _session.discovering;
    final color = state == MovieResourceState.searching ||
            state == MovieResourceState.suspectedOnly ||
            state == MovieResourceState.temporarilyUnavailable
        ? Colors.amber
        : state == MovieResourceState.noResource
            ? Colors.redAccent
            : Colors.greenAccent;
    return AnimatedBuilder(
        animation: _pulse,
        builder: (_, __) => Opacity(
            key: const ValueKey('movie-resource-lamp'),
            opacity: breathing ? .35 + .65 * _pulse.value : 1,
            child: Container(
                width: 9,
                height: 9,
                decoration:
                    BoxDecoration(color: color, shape: BoxShape.circle))));
  }

  String get _wishText => _defaultResource != null
      ? '已找到，正在看有没有更好的，马上播放…'
      : '正在寻找资源，找到后自动播放 · 已等 ${_wish.elapsed.inSeconds} 秒';

  Widget _detail(MovieResourceState state, VerifiedMovieResource? resource,
      MovieWatchState? saved, String owner) {
    final wants = context.watch<WatchlistStore?>();
    final showWanted = state == MovieResourceState.noResource &&
        !_session.discovering &&
        wants != null;
    if (!showWanted && _wantedFocus.hasFocus)
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _wantedFocus.hasFocus)
          (widget.primaryFocus ?? widget.libraryFocus)?.requestFocus();
      });
    // Possible sources turn into playable ones while the search goes on. The
    // button must not change under the finger; the list is the one beside it.
    final onlyList = state == MovieResourceState.suspectedOnly && !_session.discovering;
    final label = _playing
        ? '正在启动…'
        : _waiting
            ? '找到就播'
        : onlyList
            ? '查看资源'
            : state == MovieResourceState.noResource ||
                    state == MovieResourceState.temporarilyUnavailable
                ? '重试'
                : '立即播放';
    void primary() {
      if (_playing || _waiting) return;
      if (onlyList) {
        unawaited(_more());
      } else if (state == MovieResourceState.noResource ||
          state == MovieResourceState.temporarilyUnavailable) {
        setState(() => _failure = null);
        _session.retry();
      } else if (resource != null) {
        unawaited(_play());
      } else {
        _startWish();
      }
    }

    final actions = [
      (label, primary, widget.primaryFocus),
      (
        '更多资源',
        () {
          unawaited(_more());
        },
        _moreFocus
      ),
      if (widget.onLibrarySearch != null)
        ('片库查找', widget.onLibrarySearch!, widget.libraryFocus)
    ];
    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
              height: 48,
              child: resource != null &&
                      [
                        MovieResourceState.playableSearching,
                        MovieResourceState.ready
                      ].contains(state)
                  ? Align(
                      alignment: Alignment.bottomLeft,
                      child: Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,children:[
                        Text(resource.file.name,
                          key: const ValueKey('default-movie-filename'),
                          maxLines: 1, overflow: TextOverflow.ellipsis,style: UiStyle.metadata),
                        Text('${resource.label} · ${SourceHealthPanel.label(resource.file.share.source)} · 媒体头已验证（规格来自目录）',
                          maxLines:1,overflow:TextOverflow.ellipsis,style:UiStyle.metadata),
                      ]))
                  : showWanted
                      ? Align(
                          alignment: Alignment.centerLeft,
                          child: SizedBox(
                              width: 150,
                              child: TvTile(
                                  chrome: false,
                                  focusOutline: true,
                                  focusColor: UiStyle.accent,
                                  focusNode: _wantedFocus,
                                  onDirection: (k) {
                                    if (k == LogicalKeyboardKey.arrowDown) {
                                      widget.primaryFocus?.requestFocus();
                                      return KeyEventResult.handled;
                                    }
                                    if (k == LogicalKeyboardKey.arrowUp) {
                                      widget.focusUp?.call();
                                      return KeyEventResult.handled;
                                    }
                                    return KeyEventResult.ignored;
                                  },
                                  onPressed: () {
                                    unawaited(
                                        wants.toggle(owner, widget.movie));
                                  },
                                  child: Text(
                                      wants.wanted(owner, widget.movie)
                                          ? '✓ 已加入想看'
                                          : '＋ 加入想看',
                                      style: UiStyle.metadata))))
                      : const SizedBox.shrink()),
          if (saved?.continuing == true)
            Text(
                '继续观看 ${Duration(milliseconds: saved!.positionMs).toString().split('.').first}',
                style: UiStyle.metadata),
          if (_failure != null || _session.error != null)
            Text(_failure ?? _session.error!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(color: Colors.orangeAccent, fontSize: 12)),
          if (_waiting || resource == null)
            Text(
                _waiting
                    ? _wishText
                    : state == MovieResourceState.searching || state == MovieResourceState.suspectedOnly && _session.discovering
                    ? '正在寻找资源…'
                    : state == MovieResourceState.noResource
                        ? '暂无可用资源'
                        : state == MovieResourceState.temporarilyUnavailable
                            ? '资源暂不可用'
                            : '资源等待确认或验证',
                style: const TextStyle(color: UiStyle.secondary, fontSize: 12)),
          const SizedBox(height: 8),
          Row(children: [
            for (var i = 0; i < actions.length; i++) ...[
              if (i > 0) const SizedBox(width: 14),
              SizedBox(
                  width: UiStyle.actionWidth,
                  height: UiStyle.actionHeight,
                  child: TvTile(
                      focusNode: actions[i].$3,
                      autofocus: i == 0,
                      // Style B: the primary action is accent-filled and
                      // takes a light ring when focused.
                      focusColor: i == 0 ? UiStyle.textPrimary : UiStyle.accent,
                      surfaceColor: i == 0 ? UiStyle.accent : null,
                      focusedSurfaceColor: i == 0 ? UiStyle.accent : null,
                      selectedColor: UiStyle.selected,
                      onDirection: (k) {
                        if (k == LogicalKeyboardKey.arrowUp) {
                          if (showWanted)
                            _wantedFocus.requestFocus();
                          else
                            widget.focusUp?.call();
                          return KeyEventResult.handled;
                        }
                        if (k == LogicalKeyboardKey.arrowLeft && i == 0) {
                          widget.focusLeft?.call();
                          return KeyEventResult.handled;
                        }
                        if (k == LogicalKeyboardKey.arrowLeft && i > 0) {
                          actions[i - 1].$3?.requestFocus();
                          return KeyEventResult.handled;
                        }
                        if (k == LogicalKeyboardKey.arrowRight && i < 2) {
                          actions[i + 1].$3?.requestFocus();
                          return KeyEventResult.handled;
                        }
                        return KeyEventResult.ignored;
                      },
                      onPressed: actions[i].$2,
                      child: Stack(fit: StackFit.expand, children: [
                        Center(
                            child: Text(actions[i].$1,
                                style: i == 0
                                    ? UiStyle.action.copyWith(
                                        color: UiStyle.onAccent,
                                        fontWeight: FontWeight.w700)
                                    : UiStyle.action)),
                        if (i == 0)
                          Positioned(
                              left: 14,
                              top: 0,
                              bottom: 0,
                              child: Center(child: _resourceLamp(state)))
                      ])))
            ]
          ])
        ]);
  }

  @override
  void dispose() {
    _dropWish();
    _preferenceGeneration++;_preferenceToken?.cancel();
    _session.removeListener(_updated);
    _service.leaveMovie(_session);
    _pulse.dispose();
    _wantedFocus.dispose();
    _moreFocus.dispose();
    super.dispose();
  }
}

class TimelineClock {
  static final Stopwatch _clock = Stopwatch()..start();
  static int get now => _clock.elapsedMicroseconds;
}
