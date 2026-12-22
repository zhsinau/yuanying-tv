import 'ui_style.dart';
import '../providers/movie_discovery_visibility.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../models/content_item.dart';
import '../providers/content_feed.dart';
import '../providers/discovery_hub.dart';
import '../providers/bilibili_recommendations.dart';
import '../models/provider_catalog.dart';
import '../providers/bilibili_handoff.dart';
import '../providers/discovery_service.dart';
import '../providers/poster_cache.dart';
import 'discovery_widgets.dart';
import 'discovery_filters.dart';
import 'provider_menu_editor.dart';
import 'tv_tile.dart';
import 'content_layout.dart';
import 'navigation_commit.dart';
import 'content_grid.dart';

class ProviderDiscoveryPage extends StatefulWidget {
  final String provider;
  final VoidCallback focusHeader, focusDock, showSettings;
  final Widget Function(double height)? publishedBuilder;
  final VoidCallback? focusPublished, refreshPublished;
  const ProviderDiscoveryPage(
      {super.key,
      required this.provider,
      required this.focusHeader,
      required this.focusDock,
      required this.showSettings,
      this.publishedBuilder,
      this.focusPublished,
      this.refreshPublished});
  @override
  State<ProviderDiscoveryPage> createState() => ProviderDiscoveryPageState();
}

class ProviderDiscoveryPageState extends State<ProviderDiscoveryPage> {
  final _commit = NavigationCommit();
  bool _openingBilibili = false;
  final _grid = GlobalKey<ContentGridState>();
  final _columnsScroll = ScrollController();
  final _columns = <String, FocusNode>{};
  final _tools = <String, FocusNode>{};
  final _emptyAction = FocusNode();
  final _settings = FocusNode(debugLabel: 'Provider settings');
  String? _selected;
  Map<String, String> _filters = {};
  DiscoveryHub get hub => context.read<DiscoveryHub>();
  ContentFeed get feed => hub.feed(widget.provider);
  FocusNode _columnNode(String id) =>
      _columns.putIfAbsent(id, () => FocusNode(debugLabel: 'Column $id'));
  bool get _published => _selected == 'recommendations';
  /// A TV system without Android TV recommendations (many vendor boxes) can
  /// never fill the 推荐 column, so it is not offered there at all.
  List<ProviderColumn> _visibleColumns(DiscoveryHub h, {bool listen = false}) {
    final all = h.columns(widget.provider);
    if (widget.provider != 'bilibili') return all;
    bool unsupported;
    try {
      final r = listen
          ? context.watch<BilibiliRecommendations>()
          : context.read<BilibiliRecommendations>();
      unsupported = r.systemUnsupported;
    } on ProviderNotFoundException catch (_) {
      unsupported = false;
    }
    if (!unsupported) return all;
    final rest = all.where((c) => c.id != 'recommendations').toList();
    return rest.isEmpty ? all : rest;
  }
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _filters =
          widget.provider == 'douban' ? {} : hub.filters(widget.provider);
      final columns = _visibleColumns(hub);
      final saved =
          hub.preferences.getString('discovery.last-column.${widget.provider}');
      _select(columns.any((column) => column.id == saved)
          ? saved!
          : columns.first.id);
    });
  }

  void focusNavigation() {
    final id = _selected;
    if (id != null) _columnNode(id).requestFocus();
  }

  void focusContent() {
    if (!_published && !feed.enabled) {
      _emptyAction.requestFocus();
      return;
    }
    if (_published) {
      widget.focusPublished?.call();
      return;
    }
    _grid.currentState?.focusContent();
  }

  void _toDock() {
    widget.focusDock();
  }

  void _select(String id) {
    if (_selected == id) return;
    setState(() {
      _selected = id;
    });
    hub.preferences.setString('discovery.last-column.${widget.provider}', id);
    if (id != 'recommendations')
      _commit.schedule(() => feed.select(FeedRequest(id, _filters)));
  }

  Future<void> _configure() async {
    final selection = await showDialog<Map<String, String>>(
        context: context,
        builder: (_) => DiscoveryFilters(
            provider: widget.provider,
            initial: _filters,
            column: _selected ?? 'filters'));
    if (!mounted || selection == null) return;
    _filters = selection;
    await hub.saveFilters(widget.provider, selection);
    if (!mounted) return;
    await feed.select(FeedRequest(_selected!, _filters));
    if (mounted) focusNavigation();
  }

  Future<void> _showGrid() async {
    final id = _selected!;
    final title =
        hub.columns(widget.provider).firstWhere((c) => c.id == id).title;
    // A filtered full list owns its request; it never changes the home column.
    final gridFeed = widget.provider == 'douban'
        ? ContentFeed(feed.api, storage: feed.storage, daily: true)
        : feed;
    var filters = hub.filters('douban.$id');
    String? type = switch (id) {
      'movies' => '电影',
      'tv' => '电视剧',
      'variety' => '综艺',
      _ => null
    };
    Future<void> applyFilter() async {
      final result = await showDialog<Map<String, String>>(
          context: context,
          builder: (_) => DiscoveryFilters(
              provider: 'douban', initial: filters, column: id));
      if (result == null || !mounted) return;
      filters = {...result, 'type': type!};
      await hub.saveFilters('douban.$id', filters);
      await gridFeed.select(FeedRequest('filters', filters));
    }

    if (gridFeed != feed) {
      gridFeed.select(type != null && filters.isNotEmpty
          ? FeedRequest('filters', {...filters, 'type': type})
          : FeedRequest(id));
    }
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => ContentGridPage(
                title: title,
                listenable: gridFeed,
                items: () => primaryMovieDiscoveryItems(gridFeed.items),
                hasMore: () => gridFeed.hasMore,
                loading: () => gridFeed.loading,
                error: () => gridFeed.error,
                loadMore: gridFeed.loadMore,
                onOpen: _open,
                filter: widget.provider == 'douban' && type != null
                    ? applyFilter
                    : null)));
    if (gridFeed != feed) gridFeed.dispose();
    if (mounted) _grid.currentState?.focusMore();
  }

  Future<void> _menus() async {
    await showDialog(
        context: context,
        builder: (_) =>
            ProviderMenuEditor(hub: hub, provider: widget.provider));
    if (!mounted) return;
    final columns = _visibleColumns(hub);
    if (!columns.any((column) => column.id == _selected))
      _select(columns.first.id);
    setState(() {});
    focusNavigation();
  }

  Future<void> _open(ContentItem item) async {
    if (widget.provider == 'bilibili') {
      if (_openingBilibili) return;
      _openingBilibili = true;
      String? failure;
      try {
        final uri = await hub.bilibiliHandoff.uri(item);
        if (!mounted ||
            WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed)
          return;
        final result = await const MethodChannel('ltv/content')
            .invokeMapMethod<String, dynamic>(
                'openBilibiliContent', {'uri': uri.toString()});
        if (result?['status'] != 'opened') {
          final status = result?['status'] ?? 'unknown';
          debugPrint('LtvBilibiliHandoff status=$status content=${item.id}');
          failure = switch (status) {
            'not_installed' => '未安装云视听小电视',
            'unresolved' => '此版本云视听小电视未提供可用的内容打开入口',
            'permission_denied' => '云视听小电视拒绝了内容打开请求',
            _ => '无法打开云视听小电视内容，请重试',
          };
        }
      } on BilibiliHandoffFailure catch (error) {
        debugPrint(
            'LtvBilibiliHandoff status=${error.code} content=${item.id}');
        failure = error.message;
      } catch (error) {
        debugPrint(
            'LtvBilibiliHandoff status=channel_error error=${error.runtimeType}');
        failure = '内容打开失败，请重试';
      } finally {
        _openingBilibili = false;
      }
      if (mounted && failure != null)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(failure)));
    } else {
      final discovery = context.read<DiscoveryService>();
      await showDialog(
          context: context,
          builder: (_) => MediaDetails(
              media: item,
              loadDetail: (item) =>
                  hub.detail(widget.provider, item, discovery)));
    }
  }

  KeyEventResult _vertical(
      LogicalKeyboardKey key, VoidCallback up, VoidCallback down) {
    if (key == LogicalKeyboardKey.arrowUp) {
      up();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      down();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final menuHub = context.watch<DiscoveryHub>();
    final columns = _visibleColumns(menuHub, listen: true);
    if (_selected != null && !columns.any((c) => c.id == _selected))
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !columns.any((c) => c.id == _selected))
          _select(columns.first.id);
      });
    return AnimatedBuilder(
        animation: feed,
        builder: (context, _) {
          return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SecondaryNavigation(
                    onUp: widget.focusHeader,
                    onDown: focusContent,
                    child: Row(children: [
                      Expanded(
                          child: SizedBox(
                              height: 28,
                              child: ListView(
                                  controller: _columnsScroll,
                                  scrollDirection: Axis.horizontal,
                                  children: [
                                    for (var index = 0;
                                        index < columns.length;
                                        index++)
                                      Padding(
                                          padding:
                                              const EdgeInsets.only(right: 8),
                                          child: SizedBox(
                                              width: columns[index].id ==
                                                      'animation'
                                                  ? 84
                                                  : 64,
                                              child: TvTile(
                                                  key: ValueKey(
                                                      '${widget.provider}-column-${columns[index].id}'),
                                                  focusNode: _columnNode(
                                                      columns[index].id),
                                                  selected: _selected ==
                                                      columns[index].id,
                                                  onFocusChanged: (value) {
                                                    if (value)
                                                      _select(
                                                          columns[index].id);
                                                  },
                                                  onPressed: () {
                                                    _select(columns[index].id);
                                                    if (columns[index].id ==
                                                        'filters') _configure();
                                                  },
                                                  onDirection: (key) {
                                                    if (key ==
                                                            LogicalKeyboardKey
                                                                .arrowRight &&
                                                        index ==
                                                            columns.length -
                                                                1) {
                                                      final hasFilter = _selected ==
                                                              'filters' ||
                                                          (widget.provider ==
                                                                  'bilibili' &&
                                                              ![
                                                                'recommendations',
                                                                'popular'
                                                              ].contains(
                                                                  _selected));
                                                      _tools[hasFilter
                                                              ? '筛选 / 排序'
                                                              : '刷新']
                                                          ?.requestFocus();
                                                      return KeyEventResult
                                                          .handled;
                                                    }
                                                    if (key ==
                                                            LogicalKeyboardKey
                                                                .arrowLeft ||
                                                        key ==
                                                            LogicalKeyboardKey
                                                                .arrowRight) {
                                                      final next = (index +
                                                              (key ==
                                                                      LogicalKeyboardKey
                                                                          .arrowLeft
                                                                  ? -1
                                                                  : 1))
                                                          .clamp(
                                                              0,
                                                              columns.length -
                                                                  1);
                                                      _columnNode(
                                                              columns[next].id)
                                                          .requestFocus();
                                                      return KeyEventResult
                                                          .handled;
                                                    }
                                                    return _vertical(key, () {
                                                      widget.focusHeader();
                                                    }, focusContent);
                                                  },
                                                  child: Center(
                                                      child: Text(
                                                          columns[index].title,
                                                          style:
                                                              UiStyle.category)))))
                                  ]))),
                      if (_selected == 'filters' ||
                          (widget.provider == 'bilibili' &&
                              !['recommendations', 'popular']
                                  .contains(_selected)))
                        _button(Icons.tune, _configure, '筛选 / 排序'),
                      _button(Icons.refresh, () {
                        PosterCache.instance.retryFailed();
                        if (_published)
                          widget.refreshPublished?.call();
                        else
                          feed.refresh(force: true);
                      }, '刷新'),
                      _button(Icons.view_list_outlined, _menus, '栏目管理'),
                      _button(
                          Icons.settings_outlined, widget.showSettings, '设置',
                          node: _settings),
                    ])),
                const SizedBox(height: 8),
                Expanded(
                    child: HomeContentFrame(
                        status: _published || feed.updatedAt == null
                            ? ''
                            : '数据更新：${feed.updatedAt!.year} 年 ${feed.updatedAt!.month} 月 ${feed.updatedAt!.day} 日${feed.loading ? ' · 正在更新' : feed.error != null ? ' · 更新失败，显示缓存' : ''}',
                        child: LayoutBuilder(builder: (context, box) {
                          if (_published)
                            return widget.publishedBuilder
                                    ?.call(box.maxHeight) ??
                                const SizedBox();
                          if (!feed.enabled)
                            return Center(
                                child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                  const Text('此数据源已关闭'),
                                  const SizedBox(height: 12),
                                  SizedBox(
                                      width: 180,
                                      height: 42,
                                      child: TvTile(
                                          focusNode: _emptyAction,
                                          onPressed: () async {
                                            await hub.enable(
                                                widget.provider, true);
                                            await feed.refresh();
                                          },
                                          child: const Center(
                                              child: Text('启用数据源')))),
                                ]));
                          return ContentGrid(
                              key: _grid,
                              sceneId: feed.request.key,
                              items: primaryMovieDiscoveryItems(feed.items),
                              loading: feed.loading,
                              emptyMessage: feed.loading
                                  ? '正在获取内容…'
                                  : feed.error ?? '此条件下暂无内容 · 可使用右上角刷新',
                              onOpen: _open,
                              onUp: focusNavigation,
                              onDown: _toDock,
                              hasMore: feed.hasMore,
                              onMore: _showGrid);
                        }))),
              ]);
        });
  }

  Widget _button(IconData icon, VoidCallback action, String label,
          {FocusNode? node}) =>
      Padding(
          padding: const EdgeInsets.only(left: 8),
          child: SizedBox(
              width: 38,
              height: 28,
              child: TvTile(
                  key: ValueKey('provider-control-${widget.provider}-$label'),
                  focusNode: node ??
                      _tools.putIfAbsent(
                          label,
                          () =>
                              FocusNode(debugLabel: 'Provider control $label')),
                  onDirection: (key) =>
                      _vertical(key, widget.focusHeader, focusContent),
                  onPressed: action,
                  child:
                      Tooltip(message: label, child: Icon(icon, size: 20)))));
  @override
  void dispose() {
    _columnsScroll.dispose();
    _emptyAction.dispose();
    _settings.dispose();
    for (final node in _tools.values) node.dispose();
    for (final node in _columns.values) node.dispose();
    _commit.dispose();
    super.dispose();
  }
}
