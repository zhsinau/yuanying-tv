import '../providers/tmdb_channel_feed.dart';
import 'ui_style.dart';
import 'metadata_search_page.dart';
import '../providers/movie_discovery_visibility.dart';
import '../playback/metadata_sources.dart';
import '../playback/movie_watch_state.dart';
import '../providers/personalization.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/content_item.dart';
import '../providers/content_feed.dart';
import '../providers/discovery_hub.dart';
import '../providers/discovery_service.dart';
import '../playback/playback_controller.dart';
import '../playback/recent_releases.dart';
import '../playback/temporal_quality.dart';
import 'discovery_widgets.dart';
import 'discovery_filters.dart';
import 'content_grid.dart';
import 'tv_tile.dart';
import 'content_layout.dart';

class MediaChannelPage extends StatefulWidget {
  final String type;
  final VoidCallback focusHeader, focusDock, showSettings;
  const MediaChannelPage(
      {super.key,
      required this.type,
      required this.focusHeader,
      required this.focusDock,
      required this.showSettings});
  @override
  State<MediaChannelPage> createState() => MediaChannelPageState();
}

class MediaChannelPageState extends State<MediaChannelPage> {
  final _filterFocus = FocusNode();
  final _refreshFocus = FocusNode();
  final _tmdbFeeds = <ContentFeed>[];
  final _allFocus = FocusNode(debugLabel: 'Channel all movies');
  final _grid = GlobalKey<ContentGridState>();
  final _tabs = List.generate(8, (_) => FocusNode());
  int _selectedTab = 0;
  final _feeds = <ContentFeed>[];
  List<ContentItem> get _tmdb => _tmdbFeeds.isEmpty ? [] : _tmdbFeeds.first.items;
  final _categories = ValueNotifier<int>(0);
  ContentFeed? _all;
  RecentReleaseAvailabilityCache? _releases;
  bool _loaded = false;
  Map<String, String> _filters = {};
  static const _varietyGenres = ['真人秀', '脱口秀', '音乐', '喜剧'];
  String get _label => widget.type == 'movie'
      ? '电影'
      : widget.type == 'tv'
          ? '电视剧'
          : '综艺';
  void focusNavigation() => _tabs[_selectedTab].requestFocus();
  void focusContent() => _grid.currentState?.focusContent();
  Future<void> _showSearch() async {
    await Navigator.push(context,MaterialPageRoute(builder:(_)=>MetadataSearchPage(type:widget.type)));
  }
  Future<void> _showAll() async {
    final feed = _all;
    if (feed == null) return;
    unawaited(feed.refresh());
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => ContentGridPage(
                title: '全部$_label',
                listenable: feed,
                items: () => primaryMovieDiscoveryItems(feed.items),
                freshCount: () => feed.freshCount,
                renewMore: feed.renewMore,
                hasMore: () => feed.hasMore,
                loading: () => feed.loading,
                error: () => feed.items.isEmpty ? feed.error : null,
                loadMore: feed.loadMore,
                onOpen: _open,
                filter: _filter,
                refresh: () => feed.refresh(force:true),
                ensureFresh: feed.refresh,
                search: _showSearch,
                subtitle: _subtitle,
                doubleBackToExit: false)));
    if (mounted) {
      _allFocus.requestFocus();
    }
  }

  String _subtitle(ContentItem item) {
    final watch = context.read<MovieWatchStateStore>();
    final owner = context.read<Personalization>().activeId;
    return '${item.year}${item.contentType == 'movie' && watch.isWatched(owner, item) ? ' · ✓已看' : ''}';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  bool _onTop = true;
  void _changed() {
    if (!mounted) return;
    // While another page covers this one only that page needs the news; build
    // depends on the route, so this page catches up when it is shown again.
    if (_onTop) setState(() {});
    _categories.value++;
  }

  Future<void> _load() async {
    final hub = context.read<DiscoveryHub>(),
        tmdb = context.read<DiscoveryService>();
    _filters = hub.filters('v2-${widget.type}');
    if (widget.type == 'movie' && _releases == null) {
      _releases = context.read<PlaybackController>().releases;
      _releases!.addListener(_changed);
    }
    _all = ContentFeed(hub.douban.api, storage: hub.douban.storage, daily: widget.type=='variety', brisbaneDaily:widget.type!='variety', queueForcedRefresh:true, keepTail:true)
      ..addListener(_changed);
    final requests = <FeedRequest>[
      FeedRequest(widget.type == 'movie'
          ? 'movies'
          : widget.type == 'tv'
              ? 'domestic'
              : 'variety'),
      if (widget.type != 'variety')
        for (final era in [
          '',
          '${DateTime.now().year}',
          '${DateTime.now().year - 1}',
          '${DateTime.now().year - 2}',
          '${DateTime.now().year - 4}',
          '2010年代'
        ])
          FeedRequest('filters', {
            'type': _label,
            'score': '7',
            'sort': 'S',
            if (era.isNotEmpty) 'era': era
          }),
      // Variety browses by kind, as the filter dialog already offers.
      if (widget.type == 'variety')
        for (final genre in _varietyGenres)
          FeedRequest('filters', {'type': _label, 'genre': genre, 'sort': 'U'}),
    ];
    if (widget.type == 'tv')
      requests.add(const FeedRequest(
          'filters', {'type': '电视剧', 'region': '美国', 'sort': 'U'}));
    for (final request in requests) {
      final feed =
          ContentFeed(hub.douban.api, storage: hub.douban.storage, daily: widget.type=='variety', brisbaneDaily:widget.type!='variety', queueForcedRefresh:true, request:request)
            ..addListener(_changed);
      _feeds.add(feed);
      if(widget.type=='variety' && _feeds.length==1) unawaited(feed.select(request));
    }
    // The complete variety list shares the persisted filter feed.
    _all!.request=FeedRequest('filters', {'type': _label, ..._filters});
    if(widget.type=='variety') unawaited(_all!.refresh()); 
    if(widget.type!='variety') {
      final api=TmdbChannelFeed(tmdb), storage=hub.douban.storage;
      final year=DateTime.now().toUtc().add(const Duration(hours:10)).year;
      final requests=[FeedRequest(widget.type,{'american':'${widget.type=='tv'}'}),
        for(final years in [(0,1),(1,3),(3,5),(5,50)])
          FeedRequest(widget.type,{'quality':'true','year':'$year','afterYears':'${years.$2}','beforeYears':'${years.$1}'})];
      for(final request in requests) {
        _tmdbFeeds.add(ContentFeed(api,storage:storage,request:request,brisbaneDaily:true,queueForcedRefresh:true)..addListener(_changed));
      }
      unawaited(ensureVisible());
    }

    if (mounted) setState(() => _loaded = true);
  }

  List<ContentFeed> _scope(int index) {
    if(_feeds.isEmpty) return [];
    if(widget.type=='variety') return [_feeds[index.clamp(0, _feeds.length-1)]];
    if(widget.type=='tv' && index==1) return [_feeds.last,if(_tmdbFeeds.isNotEmpty) _tmdbFeeds.first];
    final quality=index==(widget.type=='tv'?2:1);
    return quality ? [..._feeds.skip(1).take(6),..._tmdbFeeds.skip(1)] : [_feeds.first,if(widget.type=='movie' && _tmdbFeeds.isNotEmpty) _tmdbFeeds.first];
  }
  Future<void> ensureVisible() async {
    await Future.wait(_scope(_selectedTab).map((f)=>f.refresh()));
  }
  Future<void> _refreshCurrent() async {
    await Future.wait(_scope(_selectedTab).map((f)=>f.refresh(force:true)));
  }
  Future<void> _filter({bool openAll = false}) async {
    final value = await showDialog<Map<String, String>>(
        context: context,
        builder: (_) => DiscoveryFilters(
            provider: 'douban', initial: _filters, column: widget.type == 'variety' ? 'variety' : 'filters'));
    if (value == null || !mounted) return;
    _filters = value;
    unawaited(
        context.read<DiscoveryHub>().saveFilters('v2-${widget.type}', value));
    unawaited(_all!.select(FeedRequest('filters', {'type': _label, ...value}), asked: true));
    if (openAll) {
      await _showAll();
    } else if (ModalRoute.of(context)?.isCurrent == true) {
      focusContent();
    }
  }

  Future<void> _open(ContentItem item) async {
    final hub = context.read<DiscoveryHub>(),
        tmdb = context.read<DiscoveryService>();
    await showDialog(
        context: context,
        builder: (_) => MediaDetails(
            media: item,
            loadDetail: item.originProvider == 'douban'
                ? (i) => hub.detail('douban', i, tmdb)
                : null));
    if(mounted) unawaited(ensureVisible());
  }

  List<(String, List<ContentItem>)> _categoryRows({bool full = false}) {
    final native = _feeds.isEmpty ? <ContentItem>[] : _feeds.first.items;
    if (widget.type == 'variety')
      return [('热门综艺', native),
        for (var i = 0; i < _varietyGenres.length && i + 1 < _feeds.length; i++)
          (_varietyGenres[i], _feeds[i + 1].items)];
    final high = temporalQuality(
        [..._feeds.skip(1).take(6).expand((f) => f.items), ..._tmdbFeeds.skip(1).expand((f)=>f.items)],
        limit: full ? 1000 : 10);
    final rows = <(String, List<ContentItem>)>[
      (
        widget.type == 'movie'
            ? '热门电影'
            : widget.type == 'tv'
                ? '热门国剧'
                : '热门综艺',
        widget.type == 'movie' ? [...native, ..._tmdb.take(20)] : native
      ),
      if (widget.type == 'tv')
        (
          '热门美剧',
          _tmdb.isNotEmpty
              ? [
                  ..._tmdb.take(20),
                  if (full && _feeds.isNotEmpty) ..._feeds.last.items
                ]
              : _feeds.isEmpty
                  ? <ContentItem>[]
                  : _feeds.last.items
        ),
      (
        widget.type == 'movie'
            ? '高分佳片'
            : widget.type == 'tv'
                ? '高分剧集'
                : '高分综艺',
        high
      ),

    ];
    return rows.map((r) => (r.$1, primaryMovieDiscoveryItems(r.$2))).toList();
  }

  Future<void> _showCategory(int index) async {
    final row = _categoryRows(full: true)[index];
    final high = row.$1.startsWith('高分');
    final recent = row.$1 == '近期新片';
    final american = row.$1 == '热门美剧';
    final feeds = widget.type == 'variety'
        ? _scope(index)
        : recent
        ? <ContentFeed>[]
        : high
            ? _feeds
                .skip(1)
                .where((f) => f.request.filters['region'] != '美国')
                .toList()
            : american
                ? (_feeds.isEmpty ? <ContentFeed>[] : [_feeds.last])
                : (_feeds.isEmpty ? <ContentFeed>[] : [_feeds.first]);
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => ContentGridPage(
                title: row.$1,
                allowMetadataFilter: true,
                refresh: () async {await Future.wait(_scope(index).map((f)=>f.refresh(force:true)));},
                ensureFresh: () async {await Future.wait(_scope(index).map((f)=>f.refresh()));},
                listenable: _categories,
                items: () =>
                    primarySourceItems(_categoryRows(full: true)[index].$2),
                hasMore: () => feeds.any((f) => f.hasMore),
                loading: () => feeds.any((f) => f.loading),
                error: () => _categoryRows(full: true)[index].$2.isNotEmpty ? null
                    : _scope(index).map((f) => f.error).nonNulls.firstOrNull,
                loadMore: () async {
                  await Future.wait(
                      feeds.where((f) => f.hasMore).map((f) => f.loadMore()));
                },
                onOpen: _open,
                search: _showSearch,
                subtitle: _subtitle,
                doubleBackToExit: false)));
    if (mounted) _grid.currentState?.focusMore();
  }

  @override
  Widget build(BuildContext context) {
    _onTop = ModalRoute.isCurrentOf(context) ?? true;
    final watch = context.watch<MovieWatchStateStore>();
    final owner = context.watch<Personalization>().activeId;
    String subtitle(ContentItem item) =>
        '${item.year}${item.contentType == 'movie' && watch.isWatched(owner, item) ? ' · ✓已看' : ''}';
    final rows = _categoryRows();
    final selected = rows[_selectedTab.clamp(0, rows.length - 1)];
    return Column(children: [
      SecondaryNavigation(
          onUp: widget.focusHeader,
          onDown: focusContent,
          child: Row(children: [
            for (var i = 0; i < rows.length; i++) ...[
              SizedBox(
                  width: 76,
                  height: 28,
                  child: TvTile(
                      focusNode: _tabs[i],
                      selected: _selectedTab == i,
                      focusedSurfaceColor: widget.type == 'movie' ? const Color(0xFF32343B) : null,
                      selectedColor: widget.type == 'movie' ? const Color(0xFF24262C) : null,
                      onFocusChanged: (focused) {
                        if (focused) {setState(() => _selectedTab = i); unawaited(ensureVisible());}
                      },
                      onPressed: () {
                        setState(() => _selectedTab = i);
                        unawaited(ensureVisible());
                        focusContent();
                      },
                      child: Center(
                          child: Text(rows[i].$1,
                              style: UiStyle.category)))),
              const SizedBox(width: 8),
            ],
            SizedBox(
                width: 60,
                height: 28,
                child: TvTile(
                    focusNode: _allFocus,
                    focusedSurfaceColor: widget.type == 'movie' ? const Color(0xFF32343B) : null,
                    onPressed: _showAll,
                    child: const Center(child: Text('全部', style: UiStyle.category)))),
            const Spacer(),
            SizedBox(width:70,height:28,child:TvTile(focusNode:_refreshFocus,onPressed:_refreshCurrent,child:const Center(child:Text('刷新')))),
            SizedBox(
                width: 70,
                height: 28,
                child: TvTile(
                    focusNode: _tabs[rows.length+1],
                    onPressed: _showSearch,
                    child: const Center(child: Text('搜索')))),
            IconButton(
                onPressed: widget.showSettings,
                icon: const Icon(Icons.settings_outlined)),
          ])),
      Expanded(
          child: HomeContentFrame(
              child: ContentGrid(
                  key: _grid,
                  balanceMoviePoster: false,
                  items: primarySourceItems(selected.$2),
                  subtitle: subtitle,
                  onOpen: _open,
                  sceneId: 'v2-${widget.type}-${selected.$1}',
                  loading: !_loaded || _scope(_selectedTab).any((f)=>f.loading),
                  onUp: focusNavigation,
                  onDown: widget.focusDock,
                  onMore: widget.type == 'variety' && _selectedTab == 0
                      ? _showAll
                      : () => _showCategory(_selectedTab),
                  onRetry: () async {
                    await Future.wait(_scope(_selectedTab).map((f) => f.refresh(force: true)));
                  },
                  emptyMessage: widget.type == 'variety'
                      ? (_scope(_selectedTab).any((f) => f.loading) ? '正在获取综艺…' : '暂无综艺内容，按确定重试')
                      : selected.$1 == '近期新片'
                      ? '暂无已确认可播放的新片，后台更新后会自动显示'
                      : '暂无内容'))),
    ]);
  }

  @override
  void dispose() {
    _refreshFocus.dispose();
    for(final feed in _tmdbFeeds) {feed.removeListener(_changed);feed.dispose();}
    _releases?.removeListener(_changed);
    for (final feed in _feeds) {
      feed.dispose();
    }
    _all?.dispose();
    _categories.dispose();
    _filterFocus.dispose();
    _allFocus.dispose();
    for (final node in _tabs) {
      node.dispose();
    }
    super.dispose();
  }
}
