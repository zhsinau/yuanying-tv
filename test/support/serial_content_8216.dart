// TEST ONLY: frozen8216 page comparison fixture.
import 'package:flauncher/widgets/ui_style.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/serial_candidate_ranking.dart';
import 'package:flauncher/playback/serial_playback.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/playback/archive_rescue.dart';
import 'package:flauncher/playback/scope_unknown_recovery.dart';
import 'package:flauncher/playback/candidate_display_policy.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'package:flauncher/widgets/serial_manual_rescue.dart';
import 'package:flauncher/widgets/episode_display_label.dart';
import 'package:flauncher/playback/manual_episode_assignment.dart';
import 'package:flauncher/widgets/manual_episode_assignment_page.dart';

/// Scoped to one show and its selected directories; no movie session, global
/// library scan, episode pre-signing or automatic next-episode queue.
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
  final _header = FocusNode(), _nodes = <String, FocusNode>{};
  Cancellation? _playToken;
  bool _playing = false;
  String? _playError;
  int _segment = 0;
  int? _season;
  String? _focused;
  final _unavailableManual = <String>{};
  final _verifiedVideos = <String>{};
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
  bool get _inGrid => _nodes.entries.any((e) =>
      (e.key.startsWith('unit:') || e.key.startsWith('detail-raw:')) &&
      e.value.hasFocus);
  void _leaveGrid() {
    final previous = _beforeGrid;
    if (previous != null && previous.context != null)
      previous.requestFocus();
    else if (widget.embedded)
      (widget.libraryFocus ?? node('more')).requestFocus();
    else
      _managementFocus().requestFocus();
  }

  void _enterGrid(EpisodeSourceBinding b) {
    final projection = model.projection(b, verifiedVideos: _verifiedVideos);
    if (projection.units.isEmpty) {
      if (b.snapshot.isNotEmpty) {
        _beforeGrid = FocusManager.instance.primaryFocus;
        node('${widget.embedded ? 'detail-raw' : 'raw'}:${b.snapshot.first.file.identity.id}')
            .requestFocus();
      }
      return;
    }
    _beforeGrid = FocusManager.instance.primaryFocus;
    final unit = projection.units.where((u) => u.key == _focused).firstOrNull ??
        projection.units.first;
    node('unit:${b.identity}:${unit.key}').requestFocus();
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
            final roots = <String, SerialDirectoryListing>{};
            final results = await service.manualResourceSearch.collect(
                SearchQuery(content.title,
                    title: content.title,
                    originalTitle: content.originalTitle,
                    year: content.year,
                    mediaType: content.contentType),
                cancellation: t,
                enough: 48,
                exhaustive: true, onAccepted: (r) {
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
              return listing.files.any((f) =>
                  f.directory ||
                  f.isVideo ||
                  RecoverableArchivePolicy.supported(f));
            });
            return [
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
      return SerialCandidateEvidence(provenVideos:proven,playedResources:played);
    };
    model.addListener(_changed);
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
      if (mounted && identical(current, model.current))
        setState(() {
          _verifiedVideos.clear();
          _verifiedVideos.addAll(known);
        });
    } catch (_) {
      if (mounted && identical(current, model.current)) {
        setState(() {
          _verifiedVideos.clear();
          _playError = '视频许可暂无法完整读取，请稍后重试';
        });
      }
    } finally {
      _loadingProof = false;
    }
  }

  FocusNode node(String key) {
    final primarySearch=key=='more' && widget.embedded && widget.detailPresentation &&
        widget.content.contentType=='tv' && model.presentationBinding==null;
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

  String quality(ShareFile f) {
    final inferred = RegExp(
            r'2160p|1080p|4k|\bdv\b|dovi|hdr10\+?|hdr|hevc|h[ ._-]?265|av1|remux|web[ ._-]*dl|atmos|truehd|dts[ .:_-]*(?:hd|x)',
            caseSensitive: false)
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
            : model
                .projection(b, verifiedVideos: _verifiedVideos)
                .units
                .where((u) => u.resources
                    .any((r) => r.file.identity.id == file.identity.id))
                .firstOrNull);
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
    return SerialProgressContext.forFile(
        profile: model.store.profile,
        content: widget.content,
        file: file,
        binding: b,
        unit: selected,
        assignment: assignment);
  }

  Future<void> play(EpisodeSnapshotFile row,
      {String? unit,
      EpisodeUnit? episodeUnit,
      EpisodeSourceBinding? binding}) async {
    if (_playing) return;
    if (!model.manualReady) {
      setState(() => _playError = model.manualError ?? '正在读取人工指定，请稍后再试');
      return;
    }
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
            assigned?.extensionRescue == true)) {
      await rescueVideo(row.file,
          progress:
              _progressFor(row.file, unit: episodeUnit, binding: binding));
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
        await service.play(media.file,
            preparedMedia: media,
            serialProgress:
                _progressFor(row.file, unit: episodeUnit, binding: binding));
      }
      token.check();
      if (assigned != null) _unavailableManual.remove(row.file.identity.id);
      if (mounted) setState(() => model.lastPlayedUnit = unit);
    } catch (e) {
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
      release?.call();
      token.cancel();
      if (identical(_playToken, token)) _playToken = null;
      if (mounted) setState(() => _playing = false);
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
    final available = unit.resources.where((r) => r.available).toList();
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
    if(state==AppLifecycleState.resumed && mounted && ModalRoute.of(context)?.isCurrent==true) unawaited(model.checkDaily());
  }
  Future<void> _confirmEpisodeWatched(EpisodeSourceBinding binding,EpisodeSnapshotFile row) async {
    final previousProgress=_progressFor(row.file,binding:binding);
    if(!await assignFiles(binding,single:row) || !mounted) return;
    final progress=_progressFor(row.file,binding:binding);
    if(!progress.logical) return;
    try {await context.read<MovieWatchStateStore>().markSerial(progress,true,confirmedPreviousContext:previousProgress);}
    catch(_) {if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('已看保存失败，集号指定已保留')));}
    if(mounted) {
      final unit=model.projection(binding).units.where((u)=>u.resources.any((r)=>r.file.identity.id==row.file.identity.id)).firstOrNull;
      if(unit!=null)node('unit:${binding.identity}:${unit.key}').requestFocus();
    }
  }
  Future<void> _unitStateMenu(EpisodeSourceBinding binding, EpisodeUnit unit) async {
    if(unit.resources.isEmpty) return;
    final progress=_progressFor(unit.resources.first.file,unit:unit,binding:binding);
    final watch=context.read<MovieWatchStateStore>();
    if(!progress.logical && (widget.content.contentType!='tv' || !watch.isSerialWatched(progress) && watch.serialRevision(progress)==0)) {
      await rescueMenu(binding,unit.resources.first);
      return;
    }
    final focus=node('unit:${binding.identity}:${unit.key}');
    await showDialog(context:context,builder:(ctx)=>AlertDialog(title:Text(unit.locator.label),content:Column(mainAxisSize:MainAxisSize.min,children:[
      TvTile(autofocus:true,onPressed:() async {
        try { await watch.markSerial(progress,!watch.isSerialWatched(progress)); if(ctx.mounted) Navigator.pop(ctx); }
        catch(_) {if(ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content:Text('保存失败，状态未改变')));}
      },child:Padding(padding:const EdgeInsets.all(12),child:Text(watch.isSerialWatched(progress)?'取消已看':'标记已看'))),
      TvTile(onPressed:()=>Navigator.pop(ctx),child:const Padding(padding:EdgeInsets.all(12),child:Text('返回')))
    ])));
    if(mounted && focus.context!=null) focus.requestFocus();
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
    if (b == null)
      return ['search', if (model.manualAssignments.isNotEmpty) 'manual'];
    return [
      if (!b.userConfirmed) 'confirm',
      if (b.confirmed && !b.active) 'activate',
      'raw',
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
            if (k == LogicalKeyboardKey.arrowUp) {
              _header.requestFocus();
              return KeyEventResult.handled;
            }
            if (k == LogicalKeyboardKey.arrowDown && model.current != null) {
              _enterDirectoryContents(model.current!);
              return KeyEventResult.handled;
            }
            if (k == LogicalKeyboardKey.arrowLeft ||
                k == LogicalKeyboardKey.arrowRight) {
              final keys = _managementActions;
              final index = keys.indexOf(key);
              final next = index + (k == LogicalKeyboardKey.arrowLeft ? -1 : 1);
              if (index >= 0 && next >= 0 && next < keys.length)
                node(keys[next]).requestFocus();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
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
    final focused =
        rows.where((r) => r.file.identity.id == _focused).firstOrNull;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
          height: 26,
          child: Text(
              focused == null
                  ? '原始文件 · 名称保留'
                  : '${focused.file.name} · ${quality(focused.file)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: Colors.white70))),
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
                      if (_focused != rows[i].file.identity.id)
                        setState(() => _focused = rows[i].file.identity.id);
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
    final projection = model.projection(b, verifiedVideos: _verifiedVideos);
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
            if (_focused != unit.key) setState(() => _focused = unit.key);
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
            if (i + columns < visible.length)
              node('unit:${b.identity}:${visible[i + columns].key}')
                  .requestFocus();
          } else if (k == LogicalKeyboardKey.arrowLeft) {
            if (i % columns > 0)
              node('unit:${b.identity}:${visible[i - 1].key}').requestFocus();
          } else if (k == LogicalKeyboardKey.arrowRight) {
            if (i % columns < columns - 1 && i + 1 < visible.length)
              node('unit:${b.identity}:${visible[i + 1].key}').requestFocus();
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
          child: Text(
              units
                      .where((u) => u.key == _focused)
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
                  fontSize: widget.detailPresentation ? 9 : 12))),
      Expanded(
          child: GridView.count(
              key:PageStorageKey('serial-units:${b.identity}:$_season:$_segment'),
              cacheExtent: 600,
              crossAxisCount: columns,
              mainAxisSpacing: 6,
              crossAxisSpacing: 6,
              childAspectRatio: b.kind == 'variety' ? 3.2 : 2.0,
              children: visible.map(item).toList())),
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
    final b = widget.embedded ? model.presentationBinding : model.current;
    if (widget.embedded) {
      final active = b != null && b.active && b.confirmed;
      EpisodeUnit? resumeUnit;
      SerialWatchState? recent;
      final watch = context.watch<MovieWatchStateStore?>();
      if (active && watch != null) {
        for (final unit
            in model.projection(b, verifiedVideos: _verifiedVideos).units) {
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
      final projected=active ? model.projection(b,verifiedVideos:_verifiedVideos).units : <EpisodeUnit>[];
      final continuation=watchState?.serialContinuation(model.store.profile,widget.content,available:[
        for(final unit in projected) for(final resource in unit.resources) if(resource.available)
          _progressFor(resource.file,unit:unit,binding:b)]);
      EpisodeSnapshotFile? resumeRaw;
      if(continuation!=null) {
        resumeUnit=projected.where((unit)=>unit.resources.any((r)=>_progressFor(r.file,unit:unit,binding:b).key==continuation.targetKey)).firstOrNull;
        resumeRaw=(b?.snapshot ?? <EpisodeSnapshotFile>[]).where((r)=>r.available && _progressFor(r.file,binding:b).key==continuation.targetKey).firstOrNull;
        recent=resumeUnit!=null ? watchState?.getSerial(_progressFor(resumeUnit!.resources.first.file,unit:resumeUnit,binding:b))
          : resumeRaw!=null ? watchState?.getSerial(_progressFor(resumeRaw!.file,binding:b)) : null;
      }
      Widget primary(String label, FocusNode focus, VoidCallback callback,
              {bool initial = false}) =>
          SizedBox(
              height: widget.detailPresentation ? UiStyle.actionHeight : 32,
              child: TvTile(
                  focusNode: focus,
                  autofocus: initial,
                  focusColor: widget.detailPresentation ? UiStyle.accent : null,
                  onPressed: callback,
                  onDirection: (k) {
                    final actions = widget.detailPresentation
                        ? [
                            if(active || widget.content.contentType!='tv') node('detail-play'),
                            node('more'),
                            widget.libraryFocus ?? node('library')
                          ]
                        : [
                            widget.libraryFocus ?? node('library'),
                            node('more'),
                            node('back')
                          ];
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
                  child: Center(child: Text(label, style: UiStyle.action))));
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
            if (widget.detailPresentation)
              Row(children: [
                if(active || widget.content.contentType!='tv') SizedBox(
                    width: UiStyle.actionWidth,
                    child: primary(
                        continuation!=null && (continuation.targetKey==null || (resumeUnit==null && resumeRaw==null)) ? '查看选集' : recent?.continuing==true ? '继续观看' : continuation!=null ? continuation.label.replaceAll(' · 待播放','') : '立即播放', node('detail-play'),
                        () {
                      if (!active) return;
                      if(continuation!=null && (continuation.targetKey==null || (resumeUnit==null && resumeRaw==null))) {_enterGrid(b);return;}
                      final units = model
                          .projection(b, verifiedVideos: _verifiedVideos)
                          .units;
                      if (resumeUnit==null && resumeRaw!=null) {
                        play(resumeRaw!,binding:b);
                      } else if (resumeUnit != null) {
                        selectUnit(resumeUnit!, binding: b);
                      } else if (units.isNotEmpty) {
                        selectUnit(units.first, binding: b);
                      } else if (b.snapshot.isNotEmpty) {
                        play(b.snapshot.first, binding: b);
                      }
                    })),
                const SizedBox(width: 12),
                SizedBox(
                    width: UiStyle.actionWidth,
                    child: primary(widget.content.contentType=='tv'?'查找资源':'更多资源', node('more'), moreResources)),
                const SizedBox(width: 12),
                SizedBox(
                    width: UiStyle.actionWidth,
                    child: primary(
                        '片库查找',
                        widget.libraryFocus ?? node('library'),
                        widget.onLibrarySearch ?? () {},
                        initial: true)),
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
            backgroundColor: const Color(0xFF0C111D),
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
                                                          ? (model.candidates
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
                              for (final source in model.candidates)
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
                                              Text('${model.candidateDisplay(source).directoryPath} · ${model.candidateDisplay(source).snapshot.where((r) => r.file.isVideo && r.available).length} 个常规视频')]))))
                            ])),
                          ]
                        ])))));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _playToken?.cancel();
    model.removeListener(_changed);
    if (widget.controller == null) model.dispose();
    _header.dispose();
    for (final n in _nodes.values) n.dispose();
    super.dispose();
  }
}
