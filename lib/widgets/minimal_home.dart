import 'ui_style.dart';
import 'settings_appearance.dart';
import 'media_channel_page.dart';
import 'web_search_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import '../models/content_item.dart';
import '../providers/apps_service.dart';
import '../providers/dock_service.dart';
import '../providers/bilibili_recommendations.dart';
import '../providers/discovery_hub.dart';
import '../app_identity.dart';
import 'apps_browser.dart';
import 'date_time_widget.dart';
import 'content_connections.dart';
import 'dock_editor.dart';
import 'home_settings.dart';
import 'published_artwork.dart';
import 'tv_tile.dart';
import 'provider_discovery_page.dart';
import 'content_grid.dart';
import 'content_layout.dart';
import 'for_you_page.dart';
import 'app_presentation.dart';
import 'root_back_confirmation.dart';

class MinimalHome extends StatefulWidget {
  const MinimalHome({super.key});
  @override
  State<MinimalHome> createState() => _MinimalHomeState();
}

class _MinimalHomeState extends State<MinimalHome> with WidgetsBindingObserver {
  final _dockFocused = ValueNotifier<bool>(false);
  final _more = FocusNode(), _system = FocusNode(), _dockFirst = FocusNode();
  final _pages = List.generate(names.length, (i) => FocusNode(debugLabel: 'Page $i'));
  final _railSettings = FocusNode(debugLabel: 'Rail settings');
  final _apps = GlobalKey<_AppsPageState>();
  final _biliPage = GlobalKey<ProviderDiscoveryPageState>();
  final _channels = List.generate(3, (_) => GlobalKey<MediaChannelPageState>());
  final _webSearch = GlobalKey<WebSearchPageState>();
  final _forYou = GlobalKey<ForYouPageState>();
  final _published = GlobalKey<ContentGridState>();
  final _visited = <int>{0};
  final _bodies = <int, Widget>{};
  int _page = 0;
  int _homeEntry = 0;
  static const names = ['首页', '电影', '电视剧', '综艺', 'B站', '搜索', '应用'];
  static const _bilibili = 4, _search = 5, _appsPage = 6;
  /// Rail order (style B): page indexes, top to bottom. B站 can be hidden.
  static const _allRail = [0, _search, 1, 2, 3, _bilibili, _appsPage];
  List<int> _rail = _allRail;
  static const _railIcons = [
    Icons.home_rounded, Icons.movie_outlined, Icons.live_tv_outlined,
    Icons.mic_external_on_outlined, Icons.smart_display_outlined,
    Icons.search_rounded, Icons.apps_rounded];
  static const _homeChannel = MethodChannel('me.efesser.flauncher/method');
  void _consumeHome() async {
    try {
      if(await _homeChannel.invokeMethod<bool>('consumeHomeNavigation')!=true || !mounted) return;
      Navigator.of(context).popUntil((route)=>route.isFirst);
      if(_page!=0) _select(0);
      _pages[0].requestFocus();
    } catch(_) { /* Cold engine or old host: normal navigation remains available. */ }
  }
  @override void initState() {super.initState();WidgetsBinding.instance.addObserver(this);
    _homeChannel.setMethodCallHandler((call) async {if(call.method=='homeNavigation') _consumeHome();});
    WidgetsBinding.instance.addPostFrameCallback((_)=>_consumeHome());
  }
  @override void didChangeAppLifecycleState(AppLifecycleState state) {
    if(state==AppLifecycleState.resumed && _page==0) _forYou.currentState?.refreshContinuing();
    if(state==AppLifecycleState.resumed && _page>=1 && _page<=2 && ModalRoute.of(context)?.isCurrent==true) _channels[_page-1].currentState?.ensureVisible();
  }
  void _select(int i) {
    if(i==0)WidgetsBinding.instance.addPostFrameCallback((_){if(mounted && _page==0)_forYou.currentState?.refreshContinuing();});
    if (i == 0 && _page == 0) setState(() => _homeEntry++);
    if (_page != i)
      setState(() {
        _page = i;
        _visited.add(i);
      });
    if(i>=1 && i<=2) WidgetsBinding.instance.addPostFrameCallback((_){if(mounted && _page==i) _channels[i-1].currentState?.ensureVisible();});
    if(i==_search)WidgetsBinding.instance.addPostFrameCallback((_){if(mounted && _page==_search)_webSearch.currentState?.openInput();});
  }

  // Style B has no bottom Dock: favourite apps live on the Apps page.
  void _focusDock() {}

  void _focusNavigation() {
    if (_page >= 1 && _page <= 3) {
      _channels[_page - 1].currentState?.focusNavigation();
    } else if (_page == 0) {
      _forYou.currentState?.focusNavigation();
    } else if (_page == _bilibili) {
      _biliPage.currentState?.focusNavigation();
    } else if (_page == _appsPage) {
      _apps.currentState?.focusFirst();
    } else {
      _webSearch.currentState?.focusNavigation();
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

  Future<void> _showMore() async {
    await showDialog(context: context, builder: (_) => const AppsBrowser());
    if (mounted) _apps.currentState?.focusMore();
  }

  Future<void> _showSettings() async {
    await showDialog(context: context, builder: (_) => const SettingsAppearance(child: HomeSettings()));
    if (mounted) _focusNavigation();
  }

  Future<void> _editDock() async {
    await showDialog(context: context, builder: (_) => const DockEditor());
    if (mounted) _apps.currentState?.focusFirst();
  }

  Widget _pageBody(int i) {
    if (!_visited.contains(i)) return const SizedBox();
    return _bodies.putIfAbsent(i, () => _createPage(i));
  }

  Widget _createPage(int i) {
    if (i == _appsPage)
      return _AppsPage(
          key: _apps,
          more: _more,
          first: _dockFirst,
          showMore: _showMore,
          editDock: _editDock,
          focusRail: () => _pages[_appsPage].requestFocus());
    if (i >= 1 && i <= 3)
      return MediaChannelPage(
          key: _channels[i - 1],
          type: ['movie', 'tv', 'variety'][i - 1],
          focusHeader: _pages[i].requestFocus,
          focusDock: _focusDock,
          showSettings: _showSettings);
    if (i == _search)
      return WebSearchPage(
          key: _webSearch,
          onInputExit:(){_select(0);_pages[0].requestFocus();},
          focusHeader: _pages[_search].requestFocus,
          focusDock: _focusDock,
          showSettings: _showSettings);
    if (i == _bilibili)
      return ProviderDiscoveryPage(
          key: _biliPage,
          provider: 'bilibili',
          focusHeader: _pages[_bilibili].requestFocus,
          focusDock: _focusDock,
          showSettings: _showSettings,
          focusPublished: () => _published.currentState?.focusContent(),
          refreshPublished: () =>
              context.read<BilibiliRecommendations>().refresh(),
          publishedBuilder: (height) => _publishedGrid());
    return ForYouPage(
        key: _forYou,
        focusHeader: _pages[0].requestFocus,
        focusDock: _focusDock,
        showSettings: _showSettings);
  }

  ContentItem _publishedItem(PublishedProgram p) => ContentItem(
      id: 'preview:${p.id}',
      isTv: false,
      kind: 'video',
      title: p.title,
      overview: '',
      date: '',
      poster: p.artwork);
  Future<void> _openPublished(ContentItem item) async {
    final service = context.read<BilibiliRecommendations>();
    final program =
        service.programs.where((p) => 'preview:${p.id}' == item.id).firstOrNull;
    final opened = program != null && await service.open(program);
    if (!opened && mounted)
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('此推荐未提供可用的打开链接')));
  }

  Future<void> _publishedMore() async {
    final service = context.read<BilibiliRecommendations>();
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => ContentGridPage(
                title: '云视听小电视 · 推荐',
                listenable: service,
                items: () => service.programs.map(_publishedItem).toList(),
                hasMore: () => false,
                loading: () => service.loading,
                loadMore: () async {},
                onOpen: _openPublished,
                artwork: (item) => PublishedArtwork(uri: item.poster))));
    if (mounted) _published.currentState?.focusMore();
  }

  Widget _publishedGrid() {
    final service = context.watch<BilibiliRecommendations>();
    return ContentGrid(
        key: _published,
        items: service.programs.map(_publishedItem).toList(),
        loading: service.loading,
        emptyMessage: recommendationStatus(service.status),
        onOpen: _openPublished,
        onUp: () => _biliPage.currentState?.focusNavigation(),
        onDown: _focusDock,
        onMore: _publishedMore,
        artwork: (item) => PublishedArtwork(uri: item.poster));
  }

  KeyEventResult _railKey(int i, LogicalKeyboardKey key) {
    final at = _rail.indexOf(i);
    if (key == LogicalKeyboardKey.arrowUp) {
      if (at > 0) _pages[_rail[at - 1]].requestFocus();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      (at < _rail.length - 1 ? _pages[_rail[at + 1]] : _railSettings)
          .requestFocus();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (i == _search && _page != _search) {
        _select(_search);
        return KeyEventResult.handled;
      }
      _focusNavigation();
      return KeyEventResult.handled;
    }
    return key == LogicalKeyboardKey.arrowLeft
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  Widget _railItem(int i) => Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: RailTile(
          key: ValueKey('page-$i'),
          focusNode: _pages[i],
          autofocus: i == 0,
          selected: _page == i,
          icon: _railIcons[i],
          label: names[i],
          onPressed: () => _select(i),
          onFocusChanged: (focused) {
            // Passing over Search must not open the keyboard.
            if (focused && i != _search) _select(i);
          },
          onDirection: (key) => _railKey(i, key)));

  Widget _railColumn() => Container(
      width: 128,
      color: UiStyle.rail,
      padding: const EdgeInsets.fromLTRB(10, 22, 10, 14),
      child: FocusTraversalGroup(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 0, 16),
            child: Align(
                alignment: Alignment.centerLeft,
                child: SvgPicture.asset('assets/wordmark.svg',
                    height: 22,
                    semanticsLabel: appName,
                    colorFilter:
                        ColorFilter.mode(UiStyle.accent, BlendMode.srcIn)))),
        for (final i in _rail) _railItem(i),
        const Spacer(),
        RailTile(
            key: const ValueKey('rail-settings'),
            focusNode: _railSettings,
            icon: Icons.settings_outlined,
            label: '设置',
            onPressed: _showSettings,
            onDirection: (key) {
              if (key == LogicalKeyboardKey.arrowUp) {
                _pages[_rail.last].requestFocus();
                return KeyEventResult.handled;
              }
              if (key == LogicalKeyboardKey.arrowRight) {
                _system.requestFocus();
                return KeyEventResult.handled;
              }
              return KeyEventResult.handled;
            }),
      ])));

  String get _greeting {
    final hour = DateTime.now().hour;
    return hour < 5
        ? '夜深了'
        : hour < 11
            ? '早上好'
            : hour < 13
                ? '中午好'
                : hour < 18
                    ? '下午好'
                    : '晚上好';
  }

  String get _date {
    final now = DateTime.now();
    return '${now.month}月${now.day}日 周${'一二三四五六日'[now.weekday - 1]}';
  }

  Widget _header() => SizedBox(
      height: 34,
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        Expanded(
            child: Text(_page == 0 ? _greeting : names[_page],
                maxLines: 1,
                style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: UiStyle.textPrimary))),
        Text(_date, style: const TextStyle(fontSize: 15, color: UiStyle.textSecondary)),
        const SizedBox(width: 10),
        const DateTimeWidget('HH:mm',
            animate: false,
            updateInterval: Duration(minutes: 1),
            textStyle: TextStyle(fontSize: 17, color: UiStyle.textPrimary)),
        const SizedBox(width: 12),
        SizedBox(
            width: 38,
            height: 32,
            child: TvTile(
              focusNode: _system,
              onDirection: (key) {
                if (key == LogicalKeyboardKey.arrowLeft) {
                  _pages[_page].requestFocus();
                  return KeyEventResult.handled;
                }
                return _vertical(key, () {}, _focusNavigation);
              },
              onPressed: () => context.read<AppsService>().openSettings(),
              child: const Tooltip(
                  message: '电视系统设置',
                  child: Icon(Icons.tv_outlined, size: 20)),
            )),
      ]));

  /// B站 turned off in settings: leave its page and drop it.
  void _applyRail(bool bilibili) {
    _rail = bilibili ? _allRail : [for (final i in _allRail) if (i != _bilibili) i];
    if (bilibili) return;
    _bodies.remove(_bilibili);
    _visited.remove(_bilibili);
    if (_page == _bilibili) {
      _page = 0;
      _homeEntry++;
    }
  }

  @override
  Widget build(BuildContext context) {
    _applyRail(context.select<DiscoveryHub, bool>((hub) => hub.bilibiliVisible));
    return _shell(context);
  }

  Widget _shell(BuildContext context) => RootBackConfirmation(
      handleLocalBack: () {
        // Back from inside a page returns to the rail first; Back on the rail
        // keeps its old meaning (exit confirmation).
        final onRail = _railSettings.hasFocus || _pages.any((n) => n.hasFocus);
        if (_page != _search) {
          if (onRail) return false;
          _pages[_page].requestFocus();
          return true;
        }
        if (_webSearch.currentState?.handleBack() != true) {
          _select(0);
          _pages[0].requestFocus();
        }
        return true;
      },
      child: Stack(fit: StackFit.expand, children: [
        // Style B: flat charcoal background. The blurred full-screen artwork
        // was the most expensive layer on the TV and is gone from home.
        const ColoredBox(color: UiStyle.background),
        Scaffold(
            resizeToAvoidBottomInset: false,
            backgroundColor: Colors.transparent,
            body: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _railColumn(),
              Expanded(
                  child: SafeArea(
                      left: false,
                      child: Padding(
                          padding: const EdgeInsets.fromLTRB(28, 18, 28, 10),
                          child: Column(children: [
                            _header(),
                            const SizedBox(height: 10),
                            Expanded(
                                // Left from the edge of a page returns to the rail.
                                child: Focus(
                                    canRequestFocus: false,
                                    skipTraversal: true,
                                    onKeyEvent: (_, event) {
                                      if ((event is KeyDownEvent ||
                                              event is KeyRepeatEvent) &&
                                          event.logicalKey ==
                                              LogicalKeyboardKey.arrowLeft) {
                                        _pages[_page].requestFocus();
                                        return KeyEventResult.handled;
                                      }
                                      return KeyEventResult.ignored;
                                    },
                                    child: DockFocusSignal(
                                        signal: _dockFocused,
                                        child: IndexedStack(index: _page, children: [
                                          for (var i = 0; i < names.length; i++)
                                            ExcludeFocus(
                                                excluding: i != _page,
                                                child: TickerMode(
                                                    enabled: i == _page,
                                                    child: RepaintBoundary(
                                                        child: _pageBody(i))))
                                        ])))),
                          ])))),
            ])),
      ]));
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final n in [_more, _system, _dockFirst, _railSettings, ..._pages]) {
      n.dispose();
    }
    _dockFocused.dispose();
    super.dispose();
  }

}

/// Style B Apps page: the favourite (Dock) apps as large tiles, then
/// All apps and Edit. Replaces the bottom Dock of the old home.
class _AppsPage extends StatefulWidget {
  final FocusNode first, more;
  final VoidCallback showMore, editDock, focusRail;
  const _AppsPage(
      {super.key,
      required this.first,
      required this.more,
      required this.showMore,
      required this.editDock,
      required this.focusRail});
  @override
  State<_AppsPage> createState() => _AppsPageState();
}

class _AppsPageState extends State<_AppsPage> {
  final _edit = FocusNode(debugLabel: 'Apps edit');
  void focusFirst() =>
      (widget.first.context != null ? widget.first : widget.more).requestFocus();
  void focusMore() => widget.more.requestFocus();
  @override
  void dispose() {
    _edit.dispose();
    super.dispose();
  }

  Widget _tile(
          {required String id,
          required Widget icon,
          required String title,
          required VoidCallback onPressed,
          VoidCallback? onLongPress,
          FocusNode? focusNode}) =>
      // Without a key a tile takes over its neighbour's outline when apps are added or removed.
      SizedBox(
          key: ValueKey(id),
          width: 132,
          height: 112,
          child: TvTile(
              focusNode: focusNode,
              radius: UiStyle.cardRadius,
              surfaceColor: UiStyle.surface,
              enlarge: true,
              focusScale: 1.04,
              onPressed: onPressed,
              onLongPress: onLongPress,
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                icon,
                const SizedBox(height: 10),
                Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13))),
              ])));

  @override
  Widget build(BuildContext context) => Consumer2<AppsService, DockService>(
          builder: (context, appsService, dock, _) {
        final apps = dock.apps(appsService.applications);
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('常用应用',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text('长按应用可调整顺序', style: UiStyle.settingsAuxiliary),
          const SizedBox(height: 14),
          Expanded(
              child: SingleChildScrollView(
                  clipBehavior: Clip.none,
                  child: FocusTraversalGroup(
                      policy: ReadingOrderTraversalPolicy(),
                      child: Wrap(spacing: 14, runSpacing: 14, children: [
                        for (var i = 0; i < apps.length; i++)
                          _tile(
                              id: 'favorite $i',
                              focusNode: i == 0 ? widget.first : null,
                              icon: AppIcon(app: apps[i], size: 48),
                              title: displayAppName(apps[i]),
                              onPressed: () => launchFromHome(context, apps[i]),
                              onLongPress: widget.editDock),
                        _tile(
                            id: 'all apps',
                            focusNode: widget.more,
                            icon: const Icon(Icons.apps_rounded, size: 44),
                            title: '全部应用',
                            onPressed: widget.showMore),
                        _tile(
                            id: 'edit favorites',
                            focusNode: _edit,
                            icon: const Icon(Icons.edit_outlined, size: 40),
                            title: '编辑常用',
                            onPressed: widget.editDock),
                      ])))),
        ]);
      });
}

/// One entry of the left navigation rail (style B): accent fill when it is
/// the current page, accent ring when focused.
class RailTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected, autofocus;
  final FocusNode? focusNode;
  final VoidCallback onPressed;
  final ValueChanged<bool>? onFocusChanged;
  final KeyEventResult Function(LogicalKeyboardKey)? onDirection;
  const RailTile(
      {super.key,
      required this.icon,
      required this.label,
      required this.onPressed,
      this.selected = false,
      this.autofocus = false,
      this.focusNode,
      this.onFocusChanged,
      this.onDirection});
  @override
  Widget build(BuildContext context) {
    final fg = selected ? UiStyle.onAccent : UiStyle.textSecondary;
    return SizedBox(
        height: 34,
        child: TvTile(
            focusNode: focusNode,
            autofocus: autofocus,
            selected: selected,
            radius: UiStyle.cardRadius,
            surfaceColor: Colors.transparent,
            selectedColor: UiStyle.accent,
            focusedSurfaceColor: selected ? UiStyle.accent : UiStyle.focusSurface,
            focusColor: selected ? UiStyle.textPrimary : UiStyle.accent,
            onPressed: onPressed,
            onFocusChanged: onFocusChanged,
            onDirection: onDirection,
            child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(children: [
                  Icon(icon, size: 17, color: fg),
                  const SizedBox(width: 10),
                  Expanded(
                      child: Text(label,
                          maxLines: 1,
                          overflow: TextOverflow.clip,
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight:
                                  selected ? FontWeight.w700 : FontWeight.w400,
                              color: selected ? fg : UiStyle.textPrimary))),
                ]))));
  }
}
