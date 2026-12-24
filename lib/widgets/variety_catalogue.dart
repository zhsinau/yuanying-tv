import 'preparation_progress.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/services.dart';
import '../providers/variety_youtube.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/discovery_service.dart';
import '../playback/variety_catalogue.dart';
import '../playback/search_trace.dart';
import '../playback/resource.dart';
import '../playback/smart_preparation.dart';
import '../playback/smart_preparation_service.dart';
import 'tv_tile.dart';

class VarietyCatalogue extends StatefulWidget {
  final SmartPreparationService owner;
  final Future<void> Function(String) play;
  /// After a programme ended: the one to open next, or a message why not.
  final Future<(String?, String)> Function(String)? nextAfter;
  final Future<void> Function(String) details;
  final VoidCallback moreResources;
  final VoidCallback? library;
  final FocusNode? above, primary, moreFocus, libraryFocus;
  final VarietyYouTube Function()? youtubeFactory;
  const VarietyCatalogue(
      {super.key,
      required this.owner,
      required this.play,
      this.nextAfter,
      required this.details,
      required this.moreResources,
      this.library,
      this.youtubeFactory,
      this.above,
      this.primary,
      this.moreFocus,
      this.libraryFocus});
  @override
  State<VarietyCatalogue> createState() => _VarietyState();
}

class _VarietyState extends State<VarietyCatalogue> with WidgetsBindingObserver {
  bool _more = false, _busy = false;
  /// The programme the page opens on: see [SmartPreparationService.varietyCurrentSlot],
  /// else the first. Takes focus once, from the button row only.
  final _entryFocus = FocusNode(debugLabel: 'Variety entry programme');
  bool _entryFocused = false, _hasEntry = false;
  String? _entrySlot;
  final _opened = Stopwatch()..start();
  /// The page first focuses the button row (possibly after this widget's own
  /// first frame); move that once to the entry programme. A key pressed by
  /// the user on the page before the programmes exist is respected: the move
  /// only happens within the first seconds and only from the first button.
  bool _userKey = false;
  bool _keySeen(KeyEvent e) { if (e is KeyDownEvent) _userKey = true; return false; }
  void _toEntry() {
    if (_entryFocused || !_hasEntry || !mounted || _entryFocus.context == null) return;
    // Once the user pressed a key on this page, focus is theirs.
    if (_userKey) { _entryFocused = true; return; }
    final current = FocusManager.instance.primaryFocus;
    if (current != widget.primary && current != null && current.context != null) return;
    if (_opened.elapsed > const Duration(seconds: 20)) { _entryFocused = true; return; }
    _entryFocused = true;
    _entryFocus.requestFocus();
  }
  void _primaryFocusChanged() {
    if (widget.primary?.hasFocus == true) WidgetsBinding.instance.addPostFrameCallback((_) => _toEntry());
  }
  VarietyYouTube? _youtubeSource;
  bool _visible = false, _readForeground=true;
  int _youtubeEpoch = 0;
  Future<void>? _youtubeWork;
  Timer? _catalogueRetry;
  final _dialogLeases = <Object, SmartPreparationService>{};

  void _releaseDialogLeases() {
    for (final entry in _dialogLeases.entries) {
      entry.value.pageDiscovery.detach(entry.key);
    }
    _dialogLeases.clear();
  }

  Future<T> _withDiscoveryLease<T>(Future<T> Function() open) async {
    final owner = widget.owner;
    final lease = Object();
    if (_readForeground) {
      owner.pageDiscovery.attach(lease);
      _dialogLeases[lease] = owner;
    }
    try {
      return await open();
    } finally {
      // Give the detail route its lease back before removing the dialog lease.
      await WidgetsBinding.instance.endOfFrame;
      _dialogLeases.remove(lease)?.pageDiscovery.detach(lease);
    }
  }

  String _quarkStatus(SmartPreparationService owner, String slot) {
    if (owner.selectedMedia.containsKey(slot)) return '夸克：已准备，可核验播放';
    if (owner.choices.containsKey(slot)) return '夸克：已发现，尚未准备';
    if (owner.discovering) return '夸克：搜索中';
    if (owner.pageDiscovery.wasCancelled) return '夸克：探查已取消';
    if (owner.discoveryFailure != null) return '夸克：探查失败';
    if (owner.pageDiscovery.finished && !owner.discoveryComplete) return '夸克：探查未完成';
    if (owner.pageDiscovery.finished || owner.checked != null) return '夸克：本次尚未发现对应节目';
    return '夸克：尚未搜索';
  }
  Stopwatch? _youtubeClock;
  List<VarietyVideo> _youtube = [];
  String _youtubeStatus = '探查官方YouTube节目中';
  String _error = '';
  DateTime? _lastMeasure;
  int _measuredCount = -1, _projectionRevision=-1;
  SmartPreparationService? _projectionOwner;
  List<VarietyVideo>? _projectionYoutube;
  bool? _projectionMore;
  Set<String> _projectionFailed={};
  Map<String,String> _airLabels=const {};
  Map<String,String>? _projectionAir;
  String? _airFor;
  final _parsedCache=<String,VarietyEpisode>{};
  Map<String,List<String>> _groupsCache={};
  List<String> _visibleCache=[];

  String get _key =>
      'variety.catalogue.more.v1:${widget.owner.store.profile}:${widget.owner.target.key}';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.primary?.addListener(_primaryFocusChanged);
    HardwareKeyboard.instance.addHandler(_keySeen);
    _more = widget.owner.service.preferences.getBool(_key) ?? false;

  }

  @override void didChangeDependencies() {
    super.didChangeDependencies();
    _syncVisibility();
  }
  @override void didChangeAppLifecycleState(AppLifecycleState state) {
    _readForeground=state==AppLifecycleState.resumed;
    if (!_readForeground) _releaseDialogLeases();
    if(mounted)_syncVisibility();
  }
  void _syncVisibility() {
    final visible = _readForeground && (ModalRoute.of(context)?.isCurrent ?? true);
    if (visible == _visible) return;
    _visible = visible;
    if (visible) {
      widget.owner.attachView(this);
      unawaited(_discover());
      unawaited(_discoverYoutube());
      unawaited(_loadAirDates());
    } else {
      widget.owner.detachView(this);
      _catalogueRetry?.cancel();
      _stopYoutube();
    }
  }
  void _stopYoutube() {
    _youtubeEpoch++;
    _youtubeSource?.dispose();
    _youtubeSource = null;
    _youtubeWork = null;
    _youtubeClock = null;
  }
  @override void didUpdateWidget(VarietyCatalogue old) {
    super.didUpdateWidget(old);
    if (!identical(old.owner,widget.owner)) {
      _releaseDialogLeases();
      old.owner.detachView(this);
      _catalogueRetry?.cancel();
      _stopYoutube();_youtube=[];_airLabels=const {};_airFor=null;
      _more = widget.owner.service.preferences.getBool(_key) ?? false;
      if (_visible) {widget.owner.attachView(this);unawaited(_discover());unawaited(_discoverYoutube());unawaited(_loadAirDates());}
    }
  }
  /// One status line: an error or the current preparation step first, then
  /// the catalogue state and the official YouTube state.
  String _statusLine(SmartPreparationService owner, bool available, bool empty) {
    if (_error.isNotEmpty) return _error;
    if (_busy) return owner.phase;
    final parts = <String>[
      if (owner.discovering) available ? '节目目录可用 · 夸克仍在探查' : '节目目录探查中'
      else if (owner.checked != null && available) empty ? '节目目录已探查完' : '节目目录可用'
      else if (owner.discoveryFailure != null && !available) owner.discoveryFailure!
      else if (owner.checked != null && !available) owner.discoveryComplete ? '未找到可用资源' : '节目目录探查暂未完成，请重试',
      _youtubeStatus,
    ];
    return parts.join(' · ');
  }

  /// TMDB per-programme air dates, used to place date-named files.
  Future<void> _loadAirDates() async {
    final owner=widget.owner;
    unawaited(owner.refreshSavedCopies().catchError((Object _){}));
    if(_airFor==owner.target.key)return;
    _airFor=owner.target.key;
    DiscoveryService? discovery;
    try{discovery=context.read<DiscoveryService>();}catch(_){searchTrace('varietyAirDates',{'skip':'no_service'});return;}
    final labels=await discovery.varietyAirLabels(owner.target);
    if(!mounted || !identical(owner,widget.owner) || labels.isEmpty)return;
    setState(()=>_airLabels=labels);
  }
  Future<void> _discoverYoutube({bool force = false}) {
    if (!_visible) return Future.value();
    if (_youtubeWork!=null) return _youtubeWork!;
    late final Future<void> current;
    _youtubeClock = Stopwatch()..start();
    current = _readYoutube(force).whenComplete(() {
      if (!identical(_youtubeWork, current)) return;
      _youtubeWork = null;
      _youtubeClock = null;
      if (mounted && _visible) setState(() {});
    });
    _youtubeWork=current;
    return current;
  }
  Future<void> _readYoutube(bool force) async {
    final epoch=++_youtubeEpoch, owner=widget.owner;
    final source=_youtubeSource ??= widget.youtubeFactory?.call() ?? VarietyYouTube();
    try {
      final saved=await source.cached(owner.target);
      if (!mounted || !_visible || epoch!=_youtubeEpoch || !identical(owner,widget.owner)) return;
      if (saved.isNotEmpty) setState(()=>_youtube=saved);
      final rows=await source.discover(owner.target,force:force);
      if (mounted && _visible && epoch==_youtubeEpoch && identical(owner,widget.owner)) setState(() {
        _youtube=rows;_youtubeStatus=source.status;
      });
    } catch (_) { /* Cancellation never publishes a stale page result. */ }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _releaseDialogLeases();
    _catalogueRetry?.cancel();
    widget.owner.detachView(this);
    _stopYoutube();
    widget.primary?.removeListener(_primaryFocusChanged);
    HardwareKeyboard.instance.removeHandler(_keySeen);
    _entryFocus.dispose();
    super.dispose();
  }

  // v2: v1 recorded every YouTube open as a choice; only explicit choices count now.
  String _sourceKey(String group) => 'variety.source.v2:${jsonEncode([
    widget.owner.store.profile,widget.owner.target.key,widget.owner.account,group])}';
  String? _sourceChoice(String group) => widget.owner.service.preferences.getString(_sourceKey(group));
  Future<void> _saveSource(String group,String value) async {
    if(!await widget.owner.service.preferences.setString(_sourceKey(group),value))
      throw StateError('Source preference persistence failed');
    if(mounted)setState((){});
  }
  Future<void> _openYoutube(VarietyVideo video,{String? group,bool remember=true}) async {
    _releaseDialogLeases();
    final owner=widget.owner;
    try {
      final target = await const MethodChannel('ltv/content')
          .invokeMethod<String>('openYouTubeContent', {'videoId': video.id});
      if (target == 'opened') {if(!mounted || !identical(owner,widget.owner) || !remember)return;await _saveSource(group??video.episode.key,'youtube:${video.id}');return;}
    } catch (_) {}
    if (mounted) setState(() => _error = 'YouTube暂时无法打开，可长按选择夸克备用；没有伪造外部播放进度');
  }

  Future<void> _youtubeDetails(VarietyVideo video,{String? group}) async {
    final owner = widget.owner;
    await _withDiscoveryLease(() => showDialog<void>(
        context: context,
        builder: (ctx) => AnimatedBuilder(animation: owner, builder: (_, __) =>
            !mounted || !identical(widget.owner, owner)
                ? const AlertDialog(content: Text('节目已切换'))
                : SimpleDialog(title: const Text('节目来源详情'), children: [
              Text(_sourceChoice(group??video.episode.key)?.startsWith('quark:')==true?'当前主来源：夸克；备用：YouTube':'当前主来源：YouTube；备用：夸克'),
              Text(_quarkStatus(owner, video.episode.key)),
              SimpleDialogOption(onPressed:(){Navigator.pop(ctx);_openYoutube(video,group:group);},child:const Text('使用YouTube来源')),
              Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                      '${video.title}\n视频ID：${video.id}\n频道：${VarietyYouTube.channels[video.channel]}\n时长：${video.seconds ~/ 60}分钟\n外部SmartTube进度暂不读取')),
              if (widget.owner.choices.containsKey(video.episode.key))
                SimpleDialogOption(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _open(video.episode.key,group:group??video.episode.key);
                    },
                    child: Text(widget.owner.selectedMedia.containsKey(video.episode.key)?'使用已准备夸克（不重复转存）':'使用夸克备用（仅准备该项）')),
              if(widget.owner.choices.containsKey(video.episode.key))
                SimpleDialogOption(onPressed:(){Navigator.pop(ctx);_withDiscoveryLease(() => widget.details(video.episode.key));},child:const Text('查看夸克资源详情（只读）')),
              SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx), child: const Text('返回'))
            ]))));
  }

  Future<void> _discover({bool force=false, bool allowDeferred=true}) async {
    final owner = widget.owner;
    _catalogueRetry?.cancel();
    try {
      await owner.restore();
      if (!mounted || !_visible || !identical(owner, widget.owner)) return;
      if (force || owner.discoveryDue) {
        await owner.discover(owner: this);
      } else if (allowDeferred && owner.choices.isEmpty && !owner.discovering &&
          owner.checked != null) {
        final remaining = const Duration(minutes: 2) -
            DateTime.now().difference(owner.checked!);
        if (remaining > Duration.zero) {
          _catalogueRetry = Timer(remaining, () {
            if (mounted && _visible && identical(owner, widget.owner)) {
              unawaited(_discover(allowDeferred: false));
            }
          });
        }
      }
    } catch (_) {
      if (mounted && _visible && identical(owner,widget.owner)) setState(() => _error = '节目目录探查暂未完成，保留已有内容');
    }
  }

  VarietyEpisode _episode(SmartChoice c) =>
      VarietyEpisode.parse(widget.owner.files[c.selected.file]?.name ??
          c.selected.label.split('/').last, title: widget.owner.target.title);
  /// Opens [slot]; after one played to its end, the next main programme.
  Future<bool?> _open(String slot,{String? group}) async {
    final opened = await _openOne(slot, group: group);
    if (opened != true || widget.nextAfter == null) return opened;
    for (String? current = slot; current != null && mounted;) {
      final (next, message) = await widget.nextAfter!(current);
      if (!mounted) break;
      if (message.isNotEmpty) setState(() => _error = message);
      current = next != null && await _openOne(next) == true ? next : null;
    }
    return opened;
  }
  /// true: playing; false: Quark failed; null: busy, cancelled or switched.
  Future<bool?> _openOne(String slot,{String? group}) async {
    _releaseDialogLeases();
    if (_busy) return null;
    final owner=widget.owner;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final choice = owner.choices[slot];
      if (choice != null &&
          choice.selected.zip &&
          (!_episode(choice).known ||
              RegExp(r'全集|合集|整季')
                  .hasMatch(choice.selected.label.split('/').last))) {
        final approved = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
                    title: const Text('无法确认ZIP只含当前节目'),
                    content:
                        const Text('夸克云端会解压整个压缩包，可能产生其他节目文件；不会继续准备其他ZIP。是否继续？'),
                    actions: [
                      TextButton(
                          autofocus: true,
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('取消')),
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('继续当前压缩包'))
                    ]));
        if (!mounted || approved != true) return null;
      }
      final account=await owner.service.quark.workspaceAccount();
      if(!mounted || !identical(owner,widget.owner))return null;
      if(!owner.selectedMedia.containsKey(slot) || account==null || account!=owner.account || owner.varietyUpgrade(slot))
        await owner.prepare(slot: slot);
      final activeAccount=await owner.service.quark.workspaceAccount();
      if(!mounted || !identical(owner,widget.owner))return null;
      if(activeAccount==null || activeAccount!=owner.account){setState(()=>_error='账号已变化，请重新登录并选择资源');return null;}
      if (mounted && identical(owner,widget.owner) && owner.selectedMedia.containsKey(slot)) {
        // selectedMedia is published only after readiness and durable binding commit.
        await _saveSource(group??slot,'quark:$slot');
        if(mounted)await _playPrepared(owner,slot);
        return true;
      }
      else if (mounted && identical(owner,widget.owner))
        setState(() => _error = owner.error.isNotEmpty
            ? owner.error
            : '该节目尚未准备成功，可稍后重试');
      return false;
    } catch (e) {
      if (mounted && identical(owner,widget.owner)) setState(() => _error = e is PlaybackFailure
          ? e.message : '该节目准备暂未完成，未启动其他期数');
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// A prepared copy whose owned file was deleted fails at play time; move this
  /// programme alone to another verified copy instead of failing silently.
  Future<void> _playPrepared(SmartPreparationService owner,String slot) async {
    try {
      await widget.play(slot);
    } on PlaybackFailure catch (e) {
      if (!const ['RESOURCE_GONE','LINK_BAD'].contains(e.kind) ||
          !mounted || !identical(owner,widget.owner)) rethrow;
      setState(() => _error = '已准备的夸克文件已失效，正在自动尝试本期备用来源');
      if (!await owner.recoverUnavailableVariety(slot)) {
        if (mounted && identical(owner,widget.owner)) setState(() => _error = owner.error.isNotEmpty
            ? owner.error : '已准备的夸克文件已失效，本期暂无可自动替换的备用来源');
        return;
      }
      if (!mounted || !identical(owner,widget.owner)) return;
      setState(() => _error = '');
      await widget.play(slot);
    }
  }

  @override
  Widget build(BuildContext context) {
    final buildClock=Stopwatch()..start();
    final owner = widget.owner;
    final allKeys = {
      ...owner.choices.keys,
      ..._youtube.map((v) => v.episode.key)
    };
    final preferred = {for (final v in _youtube) v.episode.key: v};
    final changed=!identical(_projectionOwner,owner)||_projectionRevision!=owner.catalogueRevision||
      !identical(_projectionYoutube,_youtube)||!identical(_projectionAir,_airLabels);
    if(changed)_parsedCache.clear();
    final parsed=_parsedCache;
    VarietyEpisode episode(String key) => parsed.putIfAbsent(key,()=>
        VarietyEpisode.dated(preferred[key]?.episode ?? _episode(owner.choices[key]!),_airLabels));
    if(changed){_groupsCache=VarietyEpisode.groups(allKeys,episode);searchTrace('catalogueProjection',{'work':searchShareKey(owner.target.key),'revision':owner.catalogueRevision,'records':allKeys.length,'computeUs':buildClock.elapsedMicroseconds});}
    final groups=_groupsCache;
    final directoryAvailable = owner.selectedMedia.isNotEmpty || _youtube.isNotEmpty ||
        owner.choices.values.any((choice) => choice.selected.usable);
    String representative(String group) {
      final members=groups[group]!;
      final selected=_sourceChoice(group);
      if(selected?.startsWith('quark:')==true && members.contains(selected!.substring(6)) && owner.choices.containsKey(selected.substring(6)))return selected.substring(6);
      if(selected?.startsWith('youtube:')==true){
        final key=members.where((k)=>preferred[k]?.id==selected!.substring(8)).firstOrNull;
        if(key!=null)return key;
      }
      // Quark is the default source; official YouTube is the fallback.
      bool failed(String k)=>!owner.selectedMedia.containsKey(k) && !owner.savedCopySlots.contains(k) &&
        SmartPreparationService.varietyRecoverableStates.contains(owner.plan?.tasks[k]) &&
        // A network failure is retried on Quark, not treated as a dead copy.
        !SmartPreparationService.varietyNetworkStates.contains(owner.plan?.tasks[k]);
      return members.where(owner.selectedMedia.containsKey).firstOrNull ??
        members.where((k)=>owner.choices.containsKey(k) && !failed(k)).firstOrNull ??
        members.where(preferred.containsKey).firstOrNull ?? members.first;
    }
    VarietyEpisode groupEpisode(String group)=>episode(groups[group]!.where((k)=>episode(k).key==group).firstOrNull??representative(group));
    Future<void> details(String group) async {
      final members=groups[group]!;
      if(members.length==1){final k=members.single;if(preferred[k]!=null)await _youtubeDetails(preferred[k]!,group:group);else await _withDiscoveryLease(() => widget.details(k));return;}
      await _withDiscoveryLease(() => showDialog<void>(context:context,builder:(ctx)=>SimpleDialog(title:Text('${groupEpisode(group).label} · 可用来源'),children:[
        for(final key in members)...[
          SimpleDialogOption(onPressed:(){Navigator.pop(ctx);if(preferred[key]!=null)_youtubeDetails(preferred[key]!,group:group);else _withDiscoveryLease(() => widget.details(key));},
            child:Text('${preferred[key]!=null?'官方YouTube':'夸克'} · ${episode(key).original}（详情）')),
          SimpleDialogOption(onPressed:(){Navigator.pop(ctx);if(preferred[key]!=null)_openYoutube(preferred[key]!,group:group);else _open(key,group:group);},child:const Text('使用此来源（仅该节目）')),
        ],
      ])));
    }
    final failedWhole={for(final k in groups.keys)
      if(owner.plan?.tasks[k]!=null && !owner.selectedMedia.containsKey(k) &&
          SmartPreparationService.varietyRecoverableStates.contains(owner.plan!.tasks[k]) && groupEpisode(k).whole)
        groupEpisode(k).base};
    if(changed||_projectionMore!=_more||!setEquals(_projectionFailed,failedWhole))_visibleCache=VarietyEpisode.visible(groups.keys,groupEpisode,more:_more,failedWhole:failedWhole);
    _projectionFailed=failedWhole;
    final visibleKeys=_visibleCache;
    // Once the page has opened on it, the entry stays put.
    if(!_entryFocused)_entrySlot=owner.varietyCurrentSlot;
    final last=_entrySlot;
    final entryKey=visibleKeys.isEmpty?null:
        (visibleKeys.where((k)=>last!=null&&groups[k]!.contains(last)).firstOrNull??visibleKeys.first);
    _hasEntry=entryKey!=null;
    if(!_entryFocused&&_hasEntry)WidgetsBinding.instance.addPostFrameCallback((_)=>_toEntry());
    _projectionOwner=owner;_projectionRevision=owner.catalogueRevision;
    _projectionYoutube=_youtube;_projectionMore=_more;_projectionAir=_airLabels;
    final result=Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
            child: TvTile(
                focusNode: widget.primary,
                onPressed: () {
                  if (!_busy) {
                    _discover(force:true);
                    _discoverYoutube(force: true);
                  }
                },
                child: const Padding(
                    padding: EdgeInsets.all(7), child: Text('刷新节目目录')))),
        const SizedBox(width: 10),
        Expanded(
            child: TvTile(
                focusNode: widget.moreFocus,
                onPressed: widget.moreResources,
                child: const Padding(
                    padding: EdgeInsets.all(7), child: Text('更多资源')))),
        const SizedBox(width: 10),
        if (widget.library != null) ...[
          Expanded(
              child: TvTile(
                  focusNode: widget.libraryFocus,
                  onPressed: widget.library!,
                  child: const Padding(
                      padding: EdgeInsets.all(7), child: Text('片库查找')))),
          const SizedBox(width: 10),
        ],
        // In the button row, so DOWN from any button lands on the first programmes.
        SizedBox(width: 130, child: TvTile(
            onPressed: () async {
              final value = !_more;
              if (await owner.service.preferences.setBool(_key, value) && mounted)
                setState(() => _more = value);
            },
            child: Padding(
                padding: const EdgeInsets.all(7),
                child: Text('${_more ? '✓ ' : ''}花絮等'))))
      ]),
      const SizedBox(height: 4),
      // The full progress view only while nothing is listed yet; afterwards
      // every status shares one line so the programme grid keeps its room.
      if (_visible && !directoryAvailable && (owner.discovering || _youtubeWork != null))
        PreparationProgressView(owner, key: ObjectKey(owner), discovery: true,
            discoveryElapsed: () {
              final youtube = _youtubeClock?.elapsed ?? Duration.zero;
              final quark = owner.pageDiscovery.elapsed;
              return youtube > quark ? youtube : quark;
            },
            available: directoryAvailable),
      Text(_statusLine(owner, directoryAvailable, visibleKeys.isEmpty),
          maxLines: 1, overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12,
              color: _error.isNotEmpty || _busy ? Colors.amber : Colors.white70)),
      const SizedBox(height: 4),
      Expanded(
          child: visibleKeys.isEmpty
              ? Center(child: Text(groups.isEmpty
                  ? '暂未找到节目资源，可点“刷新节目目录”或“更多资源”'
                  : '找到 ${groups.length} 个条目，但未能识别期数，勾选“显示更多内容”可查看'))
              : GridView.count(
                  crossAxisCount: 4,
                  childAspectRatio: 4.2,
                  mainAxisSpacing: 6,
                  crossAxisSpacing: 6,
                  children: [
                      for (final key in visibleKeys)
                        TvTile(
                            focusNode: key==entryKey?_entryFocus:null,
                            onPressed: () async {final actual=representative(key);
                              final youtube=preferred[actual] ?? groups[key]!.map((k)=>preferred[k]).whereType<VarietyVideo>().firstOrNull;
                              final explicitYoutube=_sourceChoice(key)?.startsWith('youtube:')==true;
                              searchTrace('varietyTile',{'group':key,'actual':actual,'members':groups[key]!.length,'quark':owner.choices.containsKey(actual),'state':owner.plan?.tasks[actual],'saved':owner.savedCopySlots.contains(actual),'explicit':_sourceChoice(key)?.split(':').first,'youtube':youtube!=null,'memberStates':[for(final m in groups[key]!) owner.plan?.tasks[m] ?? (owner.choices.containsKey(m)?'quark':'yt')]});
                              for(final m in groups[key]!)searchTrace('varietyCandidates',{'slot':m,'copies':owner.debugSlotCandidates(m)});
                              if(owner.choices.containsKey(actual) && !(explicitYoutube && preferred[actual]!=null)){
                                final played=await _open(actual,group:key);
                                // Quark failed (not cancelled): fall back to official YouTube without
                                // remembering it, so the next press tries Quark again.
                                if(played==false && youtube!=null && mounted && identical(owner,widget.owner)){
                                  await _openYoutube(youtube,group:key,remember:false);
                                  if(mounted && _error.isEmpty)setState(()=>_error='夸克这一期暂不可用，已改用官方YouTube');
                                }
                              }
                              else if(youtube!=null)_openYoutube(youtube,group:key,remember:false);
                              else _open(actual,group:key);},
                            onLongPress: () => details(key),
                            child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                                child: Center(
                                    child: Text(groupEpisode(key).label,
                                        maxLines: 2,
                                        textAlign: TextAlign.center,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12, height: 1.25)))))
                    ])),
    ]);
    buildClock.stop();
    final now=DateTime.now();
    if (_lastMeasure==null || (_measuredCount!=allKeys.length || buildClock.elapsedMilliseconds>=32) && now.difference(_lastMeasure!)>=const Duration(seconds:30)) {
      _lastMeasure=now;_measuredCount=allKeys.length;
      searchTrace('catalogueBuild',{'work':searchShareKey(owner.target.key),'raw':allKeys.length,'groups':groups.length,'visible':visibleKeys.length,'buildUs':buildClock.elapsedMicroseconds});
    }
    return result;
  }
}
