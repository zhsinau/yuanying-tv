import '../providers/daily_refresh_policy.dart';
import 'ui_style.dart';
import '../providers/watchlist.dart';
import '../providers/movie_discovery_visibility.dart';
import '../playback/movie_watch_state.dart';
import '../playback/episode_binding.dart';
import '../playback/serial_progress.dart';
import '../playback/serial_progress_association.dart';
import '../playback/serial_program_progress.dart';
import '../playback/manual_episode_assignment.dart';
import '../playback/playback_controller.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../models/content_item.dart';
import '../providers/content_feed.dart';
import '../providers/discovery_hub.dart';
import '../providers/discovery_service.dart';
import '../providers/personalization.dart';
import 'content_grid.dart';
import 'discovery_widgets.dart';
import 'tv_tile.dart';
import 'content_layout.dart';
import 'continue_strip.dart';

class ForYouPage extends StatefulWidget {
  final VoidCallback focusHeader, focusDock, showSettings;
  const ForYouPage(
      {super.key,
      required this.focusHeader,
      required this.focusDock,
      required this.showSettings});
  @override
  State<ForYouPage> createState() => ForYouPageState();
}

class ForYouPageState extends State<ForYouPage> with WidgetsBindingObserver {
  String? _loadedDay;
  Timer? _dayTimer, _retryTimer;
  Future<void>? _loadWork;
  bool _forceQueued=false;
  int _dailyFailures=0;
  String? _attemptDay;
  void _scheduleDay(){
    _dayTimer?.cancel();final now=DateTime.now();
    final next=DateTime(now.year,now.month,now.day+1);
    _dayTimer=Timer(next.difference(now)+const Duration(seconds:1),(){_checkDay();_scheduleDay();});
  }
  @override void didChangeAppLifecycleState(AppLifecycleState state){if(state==AppLifecycleState.resumed)_checkDay();}
  void _checkDay(){
    final today=localDay(DateTime.now());
    if(mounted&&!_loading&&_loadedDay!=today&&(_attemptDay!=today||_dailyFailures<3))unawaited(_load());
  }
  final _profile = FocusNode();
  final _another = FocusNode(debugLabel: 'Another batch');
  bool _changing = false;
  Future<void> _anotherBatch() async {
    if (_changing) return;
    setState(() => _changing = true);
    try {
      await context.read<Personalization>().nextBatch();
      // The posters have changed already; a slow network must not block the next press.
      if (mounted) await _load(force: true).timeout(const Duration(seconds: 8), onTimeout: () {});
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }
  final _continueTab = FocusNode();
  bool _viewContinuing = false, _viewWanted = false;
  final _manualSeries=<String,Map<String,ManualEpisodeAssignment>>{};
  final _manualLoading=<String>{};
  int _manualGeneration=0;
  final _wanted = GlobalKey<ContentGridState>();
  final _grid = GlobalKey<ContentGridState>();
  final _continuing = GlobalKey<ContentGridState>();
  final _strip = GlobalKey<ContinueStripState>();
  bool _hasStrip = false;

  final List<ContentFeed> _feeds = [];
  final _publicFeeds = <String, ContentFeed>{};
  final List<ContentItem> _candidates = [];
  bool _loading = false;
  bool _qualityWarmed = false;
  String? _loadedProfileId;
  int _generation = 0;
  void focusNavigation() => _profile.requestFocus();
  void focusContent() {
    if (!_viewWanted && !_viewContinuing && _hasStrip) {
      _strip.currentState?.focusContent();
      return;
    }
    (_viewWanted ? _wanted : _viewContinuing ? _continuing : _grid).currentState?.focusContent();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scheduleDay();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load({bool force=false}) {
    if(_loadWork!=null){if(force)_forceQueued=true;return _loadWork!;}
    late final Future<void> work;
    work=_readDaily(force:force).whenComplete((){if(identical(_loadWork,work)){_loadWork=null;if(mounted && (_forceQueued || _loadedProfileId!=context.read<Personalization>().activeId)){final force=_forceQueued;_forceQueued=false;unawaited(_load(force:force));}}});
    _loadWork=work;return work;
  }
  Future<void> _readDaily({bool force=false}) async {
    final startedDay=localDay(DateTime.now());
    if(_attemptDay!=startedDay){_attemptDay=startedDay;_dailyFailures=0;}
    final token = ++_generation;
    final people = context.read<Personalization>(),
        hub = context.read<DiscoveryHub>();
    setState(() => _loading = true);
    // Shared public queries may finish/cache after a Profile switch. Only the
    // active Profile's selected feeds contribute to its current candidates.
    _feeds.clear();
    final profile = people.active;
    _loadedProfileId = profile.id;
    try {await people.ensureDailyRound();} catch (_) {
      if(mounted){setState(()=>_loading=false);if(++_dailyFailures<3){_retryTimer?.cancel();_retryTimer=Timer(Duration(seconds:15*_dailyFailures),_checkDay);}}
      return;
    }
    if(!mounted || token!=_generation)return;
    final tmdb=context.read<DiscoveryService>();
    if(tmdb.initialized && tmdb.hasCredential)await tmdb.prepareQualityCandidates(force:force);
    if(!mounted || token!=_generation)return;

    final requests = <FeedRequest>[
      if (profile.id == 'dad') ...[
        const FeedRequest('filters',
            {'type': '电影', 'genre': '悬疑', 'score': '8', 'sort': 'S'}),
        const FeedRequest('filters',
            {'type': '电影', 'genre': '爱情', 'score': '8', 'sort': 'S'}),
        const FeedRequest('filters',
            {'type': '电视剧', 'genre': '犯罪', 'score': '8', 'sort': 'S'}),
      ] else if (profile.id == 'mom')
        const FeedRequest('filters', {'type': '综艺', 'score': '7', 'sort': 'U'})
      else if (profile.id == 'daughter') ...[
        const FeedRequest('filters',
            {'type': '电影', 'genre': '动画', 'score': '8', 'sort': 'S'}),
        const FeedRequest('filters',
            {'type': '电视剧', 'genre': '纪录片', 'score': '8', 'sort': 'S'}),
      ] else ...[
        const FeedRequest('movies'),
        const FeedRequest('tv')
      ],
      const FeedRequest('filters', {'type': '电影', 'score': '8', 'sort': 'S'}),
      const FeedRequest('filters', {'type': '电视剧', 'score': '8', 'sort': 'S'}),
      const FeedRequest('filters', {'type': '综艺', 'score': '8', 'sort': 'S'}),
      if (profile.movieSeeds.contains('美食纪录片') ||
          profile.tvSeeds.contains('美食纪录片'))
        const FeedRequest('filters',
            {'type': '电影', 'genre': '纪录片', 'score': '8', 'sort': 'S'}),
      if (profile.tvSeeds.contains('恋爱综艺'))
        const FeedRequest('filters',
            {'type': '电影', 'genre': '爱情', 'score': '8', 'sort': 'S'}),
    ];
    if (hub.douban.enabled) {
      final tasks = <Future<void>>[];
      for (final request in requests) {
        final feed = _publicFeeds.putIfAbsent(request.key, () {
          final source = ContentFeed(hub.douban.api,
              storage: hub.douban.storage, daily: true, localDaily: true);
          source.addListener(_candidatesChanged);
          return source;
        });
        _feeds.add(feed);
        tasks.add(force && feed.request.key==request.key ? feed.refresh(force:true) : feed.select(request));
      }
      await Future.wait(tasks);
    }

    if (mounted && token == _generation) {
      _candidatesChanged();
      if(_feeds.every((f)=>f.error==null) && (!tmdb.hasCredential || tmdb.qualityCurrentToday)){
        _loadedDay=startedDay;_dailyFailures=0;_retryTimer?.cancel();
      } else if(++_dailyFailures<3){
        _retryTimer?.cancel();_retryTimer=Timer(Duration(seconds:15*_dailyFailures),_checkDay);
      }
    }
  }

  void _candidatesChanged() {
    if (!mounted) return;
    setState(() {
      _candidates.clear();
      _candidates.addAll(_feeds.expand((f) => f.items));
      _loading = _feeds.any((f) => f.loading);
    });
  }

  Future<void> _profiles() async {
    final people = context.read<Personalization>();
    final selection = await showDialog<String>(
        context: context,
        builder: (ctx) => Dialog(
            child: SizedBox(
                width: 360,
                child: Padding(
                    padding: const EdgeInsets.all(22),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Text('当前观看用户', style: TextStyle(fontSize: 24)),
                      for (final profile in people.profiles)
                        Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: TvTile(
                                autofocus: profile.id == people.activeId,
                                selected: profile.id == people.activeId,
                                onPressed: () => Navigator.pop(ctx, profile.id),
                                child: Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Text(profile.name)))),
                      const SizedBox(height: 10),
                      TvTile(
                          onPressed: () => Navigator.pop(ctx, '+'),
                          child: const Padding(
                              padding: EdgeInsets.all(12),
                              child: Text('＋ 新增用户'))),
                    ])))));
    if (!mounted || selection == null) return;
    if (selection == '+') {
      final input = TextEditingController();
      final name = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
                  title: const Text('新增用户'),
                  content: TextField(
                      controller: input,
                      maxLength: 20,
                      autofocus: true,
                      decoration: const InputDecoration(labelText: '名字')),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('取消')),
                    TextButton(
                        onPressed: () => Navigator.pop(ctx, input.text),
                        child: const Text('新增'))
                  ]));
      input.dispose();
      if (name != null) await people.addProfile(name);
    } else {
      await people.switchProfile(selection);
    }
    if (mounted) {
      if (_loadedProfileId != people.activeId) _load();
      _profile.requestFocus();
    }
  }

  Future<void> _open(ContentItem item, {String? reason}) async {
    final hub = context.read<DiscoveryHub>(),
        tmdb = context.read<DiscoveryService>(),
        people = context.read<Personalization>();
    final owner = people.activeId;
    await showDialog(
        context: context,
        builder: (_) => MediaDetails(
            media: item,
            recommendationReason: reason,
            loadDetail: item.originProvider == 'douban'
                ? (item) => hub.detail('douban', item, tmdb)
                : null,
            feedback: reason == null
                ? null
                : (watched) =>
                    people.feedback(item, watched: watched, profileId: owner)));
    refreshContinuing();
  }

  Future<void> _resume(ContentItem item) => _open(item);
  Future<void> _hideContinue(ContentItem item) async {
    final watch=context.read<MovieWatchStateStore>(),owner=context.read<Personalization>().activeId;
    final confirmed=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text('从继续观看移除「${item.title}」？'),content:const Text('保留观看进度和已选资源。'),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('取消')),
        TextButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('移除'))]));
    if(confirmed!=true || !mounted)return;
    try {await watch.hideContinue(owner,item);} catch(_) {if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('保存失败，请重试')));}
    if(mounted){setState((){});_continuing.currentState?.focusContent();}
  }

  void refreshContinuing() {
    _checkDay();
    _checkDay();
    _manualGeneration++;_manualSeries.clear();_manualLoading.clear();
    if(mounted)setState((){});
  }
  Iterable<SerialProgressContext> _availableSeries(String owner,ContentItem item,MovieWatchStateStore watch) {
    final bindings=EpisodeBindingStore(watch.preferences,profile:owner).load(item.key);
    final binding=bindings.where((b)=>b.confirmed && b.active).firstOrNull;
    if(binding==null) return [];
    final scope=serialProgramKey(owner,item.key),generation=_manualGeneration;
    final service=context.read<PlaybackController?>();
    if(service!=null && !_manualSeries.containsKey(scope) && _manualLoading.add(scope)) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        Map<String,ManualEpisodeAssignment> rows;
        try {rows=await ManualEpisodeStore(service.discoveryStorage,profile:owner).load(item.key,'tv');}
        catch(_) {rows={};}
        if(mounted && generation==_manualGeneration) setState(() {_manualSeries[scope]=rows;_manualLoading.remove(scope);});
      });
    }
    final assignments=_manualSeries[scope]?.values ?? <ManualEpisodeAssignment>[];
    final projection=applyManualEpisodes(binding,EpisodeProjection.fromBinding(binding),assignments);
    // No new proof reads or waits: use only this page's existing local evidence.
    // MP3s without admission evidence here remain unavailable as next targets.
    final association=_manualSeries.containsKey(scope)?SerialProgressAssociation(profile:owner,
      content:item,binding:binding,watch:watch,knownBindings:bindings,
      manuallyAssignedFiles:assignments.map((a)=>a.file.identity.id).toSet()):null;
    return [for(final unit in projection.units) for(final row in unit.resources) if(row.available)
      if(association==null) SerialProgressContext.forFile(profile:owner,content:item,file:row.file,binding:binding,unit:unit,
        assignment:assignments.where((a)=>a.file.identity.id==row.file.identity.id && a.season==unit.locator.season
          && unit.locator.episodes.length==1 && a.episode==unit.locator.episodes.single).firstOrNull)
      else association.resolve(SerialProgressContext.forFile(profile:owner,content:item,file:row.file,binding:binding,unit:unit,
        assignment:assignments.where((a)=>a.file.identity.id==row.file.identity.id && a.season==unit.locator.season
          && unit.locator.episodes.length==1 && a.episode==unit.locator.episodes.single).firstOrNull),row.file),
      for(final row in projection.raw) if(row.available && row.file.isVideo && association!=null)
        association.resolve(SerialProgressContext.forFile(profile:owner,content:item,file:row.file,binding:binding),row.file)];
  }

  ContinueCardData _continueCard(
      ContentItem item,
      String owner,
      MovieWatchStateStore watch,
      List<SerialProgramContinuation> series,
      List<SerialWatchState> serialUnfinished) {
    String remaining(int position, int duration) {
      final minutes = ((duration - position) / 60000).ceil();
      return minutes >= 60
          ? '剩余 ${minutes ~/ 60} 小时 ${minutes % 60} 分'
          : '剩余 $minutes 分钟';
    }
    if (item.contentType == 'tv') {
      final entry = series.where((s) => s.state.contentKey == item.key).firstOrNull;
      if (entry != null)
        return ContinueCardData(item, item.title, entry.label, null);
    }
    if (item.isTv) {
      final state = serialUnfinished.where((s) => s.item!.key == item.key).firstOrNull;
      if (state != null)
        return ContinueCardData(item, '${item.title} · ${state.displaySlot}',
            remaining(state.positionMs, state.durationMs),
            state.positionMs / state.durationMs);
    }
    final movie = watch.getForMovie(owner, item);
    if (movie != null && movie.durationMs > 0)
      return ContinueCardData(item, item.title,
          remaining(movie.positionMs, movie.durationMs),
          movie.positionMs / movie.durationMs);
    return ContinueCardData(item, item.title,
        item.contentType == 'variety' ? '综艺' : item.isTv ? '电视剧' : '电影', null);
  }

  @override
  Widget build(BuildContext context) {
    final people = context.watch<Personalization>(),
        tmdb = context.watch<DiscoveryService>(),
        hub = context.watch<DiscoveryHub>(),
        watch = context.watch<MovieWatchStateStore>();
    if (!_qualityWarmed && tmdb.initialized && tmdb.hasCredential) {
      _qualityWarmed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) tmdb.prepareQualityCandidates();
      });
    }
    if (_loadedProfileId != people.activeId)
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _loadedProfileId != people.activeId) _load();
      });
    final owner = people.activeId, round = people.currentRound;
    final batch = people.rank(
        [
          if (hub.douban.enabled) ..._candidates,
          ...tmdb.availableCandidates,
          if (hub.douban.enabled) ...hub.douban.items,
        ].where((item) => !watch.isWatched(owner, item)),
        limit: 6);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && batch.isNotEmpty)
        people.rememberBatch(batch, profileId: owner, round: round);
    });
    final serialPrograms=watch.serialPrograms(owner).where((p)=>!watch.isContinueHidden(owner,p.item)).toList();
    final serialUnfinished=watch.serialContinuing(owner).where((s)=>s.item?.contentType!='tv').toList();
    final series=[for(final p in serialPrograms)
      watch.serialContinuation(owner,p.item,available:_availableSeries(owner,p.item,watch))]
      .whereType<SerialProgramContinuation>().where((c)=>!c.finished).toList();
    final unfinished = <(ContentItem,DateTime)>[
      ...watch.continuing(owner).map((s)=>(s.item,s.playedAt)),
      ...serialUnfinished.map((s)=>(s.item!,s.playedAt!)),
      ...series.map((s)=>(s.state.item,s.state.playedAt!)),
    ].where((row)=>!watch.isContinueHidden(owner,row.$1)).toList()..sort((a,b)=>b.$2.compareTo(a.$2));
    final wants = context.watch<WatchlistStore?>();
    String subtitle(ContentItem item) {
      if(_viewContinuing && item.contentType=='tv') {
        final entry=series.where((s)=>s.state.contentKey==item.key).firstOrNull;
        if(entry!=null)return entry.label;
      }
      if(_viewContinuing && item.isTv) {
        final matches=serialUnfinished.where((s)=>s.item!.key==item.key);
        if(matches.isNotEmpty) {
          final state=matches.first;
          return '${state.displaySlot} · ${Duration(milliseconds:state.positionMs).toString().split('.').first}';
        }
      }
      return '${item.contentType == 'variety' ? '综艺' : item.isTv ? '电视剧' : '电影'} · ${item.year}';
    }
    final cards = <ContinueCardData>[
      for (final row in unfinished.take(4))
        _continueCard(row.$1, owner, watch, series, serialUnfinished)
    ];
    _hasStrip = cards.isNotEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SecondaryNavigation(
          onUp: widget.focusHeader,
          onDown: focusContent,
          child: Row(children: [
            SizedBox(
                width: 140,
                height: 28,
                child: TvTile(
                    focusNode: _profile,
                    onPressed: _profiles,
                    // An icon: some boxes have no font with a small arrow.
                    child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Flexible(
                          child: Text('首页 · ${people.active.name}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: UiStyle.category)),
                      const Icon(Icons.arrow_drop_down, size: 18),
                    ]))),
            const SizedBox(width: 12),
            SizedBox(
                width: 75,
                height: 28,
                child: TvTile(
                    selected: !_viewContinuing && !_viewWanted,
                    onFocusChanged: (focused) {
                      if (focused) setState(() { _viewContinuing = false; _viewWanted = false; });
                    },
                    onPressed: () => setState(() { _viewContinuing = false; _viewWanted = false; }),
                    child: const Center(child: Text('今日推荐',style:UiStyle.category)))),
            const SizedBox(width: 8),
            SizedBox(
                width: 110,
                height: 28,
                child: TvTile(
                    focusNode: _continueTab,
                    selected: _viewContinuing,
                    onFocusChanged: (focused) {
                      if (focused) setState(() { _viewContinuing = true; _viewWanted = false; });
                    },
                    onPressed: () => setState(() { _viewContinuing = true; _viewWanted = false; }),
                    child: Center(child: Text('继续播放 (${unfinished.length})',style:UiStyle.category,maxLines:1,overflow:TextOverflow.ellipsis)))),
            if (wants != null) Padding(padding: const EdgeInsets.only(left: 8), child: SizedBox(width: 80, height: 28, child: TvTile(selected: _viewWanted,
              onFocusChanged: (value) { if (value) setState(() => _viewWanted = true); },
              onPressed: () => setState(() => _viewWanted = true), child: Center(child: Text(wants.hasNew(owner) ? '想看 NEW!' : '想看',style:UiStyle.category,maxLines:1,overflow:TextOverflow.ellipsis))))),
            const Spacer(),
            IconButton(
                onPressed: widget.showSettings,
                icon: const Icon(Icons.settings_outlined)),
          ])),
      Expanded(
          child: HomeContentFrame(
              child: _viewWanted && wants != null
                  ? ContentGrid(key: _wanted, fullScreen: true, items: wants.items(owner), sceneId: '$owner:wanted', onOpen: (item) => _open(item), onUp: _profile.requestFocus, onDown: widget.focusDock, subtitle: (item) => wants.available(item) ? '有资源 ${wants.quality(item)}' : '等待资源', emptyMessage: '在电影详情中点击 ♡ 想看')
                  : _viewContinuing
                  ? ContentGrid(
                      key: _continuing,
                      items: unfinished.map((s) => s.$1).toList(),
                      onOpen: _resume,
                      onLongPress: _hideContinue,
                      sceneId: '$owner:continue',
                      onUp: _continueTab.requestFocus,
                      onDown: widget.focusDock,
                      subtitle: subtitle,
                      emptyMessage: '暂无继续播放记录。有效观看后会显示在这里')
                  : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      if (cards.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        const Text('继续观看', style: UiStyle.shelfTitle),
                        const SizedBox(height: 8),
                        ContinueStrip(
                            key: _strip,
                            cards: cards,
                            onOpen: _resume,
                            onLongPress: _hideContinue,
                            onUp: _profile.requestFocus,
                            onDown: () => _grid.currentState?.focusContent()),
                      ],
                      const SizedBox(height: 12),
                      Row(children: [
                        const Text('今日推荐', style: UiStyle.shelfTitle),
                        const SizedBox(width: 14),
                        SizedBox(
                            width: 96,
                            height: 26,
                            child: TvTile(
                                focusNode: _another,
                                onPressed: _anotherBatch,
                                onDirection: (key) {
                                  if (key == LogicalKeyboardKey.arrowDown) {
                                    _grid.currentState?.focusContent();
                                  } else if (key == LogicalKeyboardKey.arrowUp) {
                                    _hasStrip ? _strip.currentState?.focusContent() : _profile.requestFocus();
                                  } else if (key != LogicalKeyboardKey.arrowRight) {
                                    return KeyEventResult.ignored;
                                  }
                                  return KeyEventResult.handled;
                                },
                                child: Center(
                                    child: Text(_changing ? '正在换…' : '换一批',
                                        style: UiStyle.category)))),
                      ]),
                      const SizedBox(height: 6),
                      Expanded(
                          child: ContentGrid(
              key: _grid,
              items: primaryMovieDiscoveryItems(batch.map((r) => r.item)),
              sceneId: '$owner:tonight',
              loading: _loading,
              subtitle: subtitle,
              emptyMessage:
                  _loading ? '正在准备适合你的内容…' : '暂时没有达到质量要求的候选，请稍后重试',
              onOpen: (item) => _open(item,
                  reason: batch
                      .firstWhere((r) => r.item.key == item.key)
                      .reason),
              onUp: _another.requestFocus,
              onDown: widget.focusDock))
                    ])))
    ]);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _dayTimer?.cancel();_retryTimer?.cancel();
    _generation++;
    for (final f in _publicFeeds.values) {
      f.dispose();
    }
    _profile.dispose();
    _another.dispose();
    _continueTab.dispose();

    super.dispose();
  }
}
