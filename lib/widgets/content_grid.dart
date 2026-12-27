import 'dart:async';
import 'focus_keyboard_listener.dart';
import 'discovery_filters.dart';
import 'grid_metadata_filter.dart';
import 'ui_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/content_item.dart';
import 'discovery_widgets.dart';
import 'tv_tile.dart';
import 'navigation_row.dart';
import 'cover_flow.dart';
import 'content_layout.dart';
import 'poster_rating.dart';

/// Shared bounded home preview and vertically scrolling TV content grid.
class ContentGrid extends StatefulWidget {
  final List<ContentItem> items;
  final Future<void> Function(ContentItem) onOpen;
  final Future<void> Function(ContentItem)? onLongPress;
  final VoidCallback? onUp, onDown, onMore, onLeft;
  final int? columnCount;
  final Future<void> Function()? loadMore;
  final Future<void> Function()? onRetry;
  final bool fullScreen, hasMore, loading, focusedTitleOnly, gridSubtitle;
  final bool overscan, balanceMoviePoster;
  /// Items from here on are from an earlier day and get replaced page by page.
  final int? freshCount;
  final Future<void> Function()? renewMore;
  final String? emptyMessage, sceneId;
  final Widget Function(ContentItem)? artwork;
  final String Function(ContentItem)? subtitle;
  const ContentGrid(
      {super.key,
      required this.items,
      required this.onOpen,
      this.onLongPress,
      this.onUp,
      this.onDown,
      this.onMore,
      this.onLeft,
      this.columnCount,
      this.loadMore,
      this.onRetry,
      this.fullScreen = false,
      this.gridSubtitle = false,
      this.overscan = true,
      this.balanceMoviePoster = false,
      this.freshCount,
      this.renewMore,
      this.hasMore = false,
      this.loading = false,
      this.focusedTitleOnly = false,
      this.artwork,
      this.subtitle,
      this.emptyMessage,
      this.sceneId});
  @override
  State<ContentGrid> createState() => ContentGridState();
}

class ContentGridState extends State<ContentGrid>
    with SingleTickerProviderStateMixin {
  final _nodes = <String, FocusNode>{};
  final _scroll = ScrollController();
  final _more = FocusNode(debugLabel: 'Content more');
  final _empty = FocusNode(debugLabel: 'Empty content');
  final _carousel = FocusNode(debugLabel: 'Content carousel');
  final _scope = FocusScopeNode(debugLabel: 'Content layer');
  late final AnimationController _position;
  @override
  void initState() {
    super.initState();
    _position = AnimationController.unbounded(vsync: this);
  }

  String? _last;
  final _sceneSelections = <String, String?>{};
  int _center = 0;
  int _target = 0, _focusEpoch = 0, _gridColumns = 1;
  double _step = 0, _artHeight = 0;
  /// Where the wall is gliding to, or came to rest.
  double? _goal;
  /// A step was taken and its frame has not been drawn yet.
  bool _stepping = false;
  bool _loadingMore = false, _endNoticeShown = false;
  int? _autoLoadLength;
  Timer? _renew;
  List<ContentItem> get _visible =>
      widget.fullScreen ? widget.items : widget.items.take(10).toList();
  FocusNode node(ContentItem item) => _nodes.putIfAbsent(
      item.key, () => FocusNode(debugLabel: 'Content ${item.key}'));
  bool get _wide =>
      widget.items.isNotEmpty &&
      widget.items.first.contentType == 'video';
  void focusContent() {
    if (widget.items.isEmpty) {
      if (_empty.context != null) {
        _empty.requestFocus();
      } else if (!widget.fullScreen) {
        _carousel.requestFocus();
      }
      return;
    }
    if (!widget.fullScreen) {
      final i = _last == '@more'
          ? _visible.length
          : _visible.indexWhere((item) => item.key == _last);
      _focus(i < 0 ? 0 : i);
      return;
    }
    final items = _visible;
    if (_last == '@more' && !widget.fullScreen && widget.onMore != null) {
      focusMore();
      return;
    }
    final i = items.indexWhere((item) => item.key == _last);
    _focus(i < 0 ? 0 : i);
  }

  void focusFirst() => _focus(0);

  /// Whether the posters may change places without moving the one in use.
  bool get hasContentFocus => _scope.hasFocus;
  bool get atTop =>
      !_scope.hasFocus ||
      _visible.take(_gridColumns).any((item) => _nodes[item.key]?.hasFocus == true);

  void focusMore() {
    if (widget.fullScreen) {
      focusContent();
      return;
    }
    _last = '@more';
    _focus(_visible.length);
  }

  void _focus(int i) {
    final items = _visible;
    if (!widget.fullScreen) {
      final length = items.length + (widget.onMore != null ? 1 : 0);
      if (length > 0) {
        _center = i % length;
        _target = _center;
        _position.value = _target.toDouble();
        _last = _center == items.length ? '@more' : items[_center].key;
      }
      _carousel.debugLabel = _last == '@more'
          ? 'Content more'
          : 'Content ${items.isEmpty ? 'empty' : items[_center].key}';
      _carousel.requestFocus();
      if (!widget.overscan) _reveal(_carousel);
      if (mounted) setState(() {});
      return;
    }
    if (i < 0 || i >= items.length) return;
    _stepping = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _stepping = false);
    WidgetsBinding.instance.ensureVisualUpdate();
    final target = node(items[i]);
    final epoch = ++_focusEpoch;
    // A held key is faster than the glide. Finish the last step first: the next
    // row is then in place already, and each step adds one row. Left behind, the
    // wall would jump to a place where no row exists yet and make them all anew.
    if (_goal != null && _scroll.hasClients && _scroll.position.isScrollingNotifier.value) {
      _scroll.jumpTo(_goal!.clamp(0, _scroll.position.maxScrollExtent));
    }
    if (target.context == null && _scroll.hasClients) {
      _scroll.jumpTo(_centred(i));
    }
    if (target.context != null && target.canRequestFocus) {
      target.requestFocus();
      _glide(_centred(i));
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          epoch == _focusEpoch &&
          target.context != null &&
          target.canRequestFocus &&
          ModalRoute.of(context)?.isCurrent != false) {
        target.requestFocus();
        _reveal(target);
      }
    });
  }

  double _centred(int i) => (ContentGeometry.gridMargin + (i ~/ _gridColumns) * _step + _artHeight / 2 -
          _scroll.position.viewportDimension / 2)
      .clamp(0.0, _scroll.position.maxScrollExtent);

  void _glide(double goal) {
    if (!_scroll.hasClients) return;
    _goal = goal;
    if ((_scroll.offset - goal).abs() < 1) return;
    _scroll.animateTo(goal, duration: const Duration(milliseconds: 80), curve: Curves.ease);
  }

  void _reveal(FocusNode target) {
    final epoch = _focusEpoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          epoch != _focusEpoch ||
          !target.hasFocus ||
          target.context == null) return;
      if (widget.fullScreen && _scroll.hasClients) {
        final at = _visible.indexWhere((item) => identical(_nodes[item.key], target));
        if (at >= 0) {
          // Already on its way there.
          if (_goal != _centred(at) || !_scroll.position.isScrollingNotifier.value) _glide(_centred(at));
          return;
        }
      }
      // Explicit alignment works in both directions; keepVisibleAtEnd only
      // protected the lower boundary and left upward focus offscreen.
      Scrollable.ensureVisible(target.context!,
          alignment: .5,
          duration: const Duration(milliseconds: 80),
          alignmentPolicy: ScrollPositionAlignmentPolicy.explicit);
    });
  }

  @override
  void didUpdateWidget(covariant ContentGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sceneChanged = oldWidget.sceneId != widget.sceneId;
    if (sceneChanged || oldWidget.items.length != widget.items.length) {
      _endNoticeShown = false;
      _autoLoadLength = null;
    }
    if (sceneChanged) {
      if (oldWidget.sceneId != null)
        _sceneSelections[oldWidget.sceneId!] = _last;
      _last = _sceneSelections[widget.sceneId];
      _center = _last == '@more'
          ? _visible.length
          : _visible
              .indexWhere((e) => e.key == _last)
              .clamp(0, _visible.length);
    }
    final keys = _visible.map((e) => e.key).toSet();
    final stale = _nodes.keys.where((k) => !keys.contains(k)).toList();
    final contentOwnedFocus =
        _empty.hasFocus || stale.any((k) => _nodes[k]!.hasFocus);
    stale.forEach(_cards.remove);
    final detached = stale.map((k) => _nodes.remove(k)!).toList();
    if (_last != '@more' && !keys.contains(_last)) {
      _last = null;
      _center = 0;
    }
    if (!widget.fullScreen) {
      _center = (_last == '@more' && widget.onMore != null)
          ? _visible.length
          : _visible
              .indexWhere((e) => e.key == _last)
              .clamp(0, _visible.length);
      if (sceneChanged ||
          oldWidget.items.length != widget.items.length ||
          oldWidget.items.take(10).map((e) => e.key).join('|') !=
              _visible.map((e) => e.key).join('|')) {
        _target = _center;
        _position.value = _target.toDouble();
      }
      _carousel.debugLabel = _last == '@more'
          ? 'Content more'
          : 'Content ${_visible.isEmpty ? 'empty' : _visible[_center.clamp(0, _visible.length - 1)].key}';
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final n in detached) {
        n.dispose();
      }
      // Preserve an explicitly entered content layer, never steal menu focus.
      if (mounted && sceneChanged && !widget.fullScreen && _scroll.hasClients) {
        _scroll.jumpTo(
            (_center * _step).clamp(0, _scroll.position.maxScrollExtent));
      }
      if (mounted &&
          widget.fullScreen &&
          contentOwnedFocus &&
          _scope.hasFocus &&
          ModalRoute.of(context)?.isCurrent != false) focusContent();
    });
  }

  Future<void> _load({bool automatic = false}) async {
    if (_loadingMore ||
        widget.loading ||
        !widget.hasMore ||
        widget.loadMore == null ||
        (automatic && _autoLoadLength == widget.items.length)) return;
    if (automatic) _autoLoadLength = widget.items.length;
    _loadingMore = true;
    try {
      await widget.loadMore!();
    } finally {
      _loadingMore = false;
    }
  }

  /// The focused row is near the end of today's pages while older posters
  /// follow: nothing is missing on screen, so wait until the keys rest.
  void _renewSoon(int index, int columns) {
    _renew?.cancel();
    final fresh = widget.freshCount;
    if (fresh == null || widget.renewMore == null || fresh >= widget.items.length ||
        index < fresh - columns * 5) return;
    _renew = Timer(const Duration(milliseconds: 700), () async {
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      await widget.renewMore!();
      if (mounted && widget.freshCount != fresh && !(_renew?.isActive ?? false)) _renewSoon(index, columns);
    });
  }

  Future<void> _nextPage(int index, int columns, int length) async {
    final epoch = _focusEpoch;
    final key = widget.items[index].key;
    await _load();
    if (mounted &&
        epoch == _focusEpoch &&
        widget.items.length > length &&
        index < widget.items.length &&
        widget.items[index].key == key &&
        node(widget.items[index]).hasFocus &&
        ModalRoute.of(context)?.isCurrent != false) {
      _focus((index + columns).clamp(0, widget.items.length - 1));
    }
  }

  KeyEventResult _direction(
      LogicalKeyboardKey key, int i, int columns, int length) {
    if (key == LogicalKeyboardKey.arrowUp) {
      if (!widget.fullScreen || i < columns) {
        _focusEpoch++;
        widget.onUp?.call();
      } else {
        _focus(i - columns);
      }
    } else if (key == LogicalKeyboardKey.arrowDown) {
      if (!widget.fullScreen) {
        widget.onDown?.call();
      } else if (i + columns < length) {
        _focus(i + columns);
      } else if ((i ~/ columns) < ((length - 1) ~/ columns)) {
        _focus(length - 1);
      } else if (widget.hasMore) {
        _nextPage(i, columns, length);
      } else if (!widget.loading &&
          !_endNoticeShown &&
          widget.items.isNotEmpty) {
        _endNoticeShown = true;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(
            duration: Duration(milliseconds: 1200), content: Text('没有更多内容了')));
      }
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      if (!widget.fullScreen || i % columns > 0)
        _focus((i - 1).clamp(0, length - 1));
      else if (widget.onLeft != null) widget.onLeft!();
      // Unhandled at the left edge so the home rail can take focus.
      else return KeyEventResult.ignored;
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (!widget.fullScreen || i % columns < columns - 1)
        _focus((i + 1).clamp(0, length - 1));
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  KeyEventResult _homeKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent)
      return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      _focusEpoch++;
      (key == LogicalKeyboardKey.arrowUp ? widget.onUp : widget.onDown)?.call();
      return KeyEventResult.handled;
    }
    final items = _visible;
    final length =
        items.length + (widget.onMore != null && items.isNotEmpty ? 1 : 0);
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      if (length > 0) {
        // Style B shelf is flat: no wrap-around. Left at the first card
        // leaves the row (the home rail takes it).
        final next = _center + (key == LogicalKeyboardKey.arrowLeft ? -1 : 1);
        if (next < 0) {
          if (widget.onLeft != null) {
            widget.onLeft!();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        }
        if (next >= length) return KeyEventResult.handled;
        _target = next;
        _center = _target;
        _last = _center == items.length ? '@more' : items[_center].key;
        _carousel.debugLabel =
            _last == '@more' ? 'Content more' : 'Content ${items[_center].key}';
        // Retarget immediately, even mid-animation. No awaiting or input lock.
        _position.animateTo(_target.toDouble(),
            duration: const Duration(milliseconds: 135),
            curve: Curves.easeOutCubic);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent && items.isNotEmpty) _openHome(_center);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _openHome(int index) async {
    final scene = widget.sceneId;
    final items = _visible;
    final more = index == items.length;
    final key = more ? '@more' : items[index].key;
    if (more) {
      await Future.sync(widget.onMore ?? () {});
    } else {
      await widget.onOpen(items[index]);
    }
    if (mounted &&
        scene == widget.sceneId &&
        ModalRoute.of(context)?.isCurrent != false &&
        _carousel.canRequestFocus) {
      _last = key;
      focusContent();
    }
  }

  Widget _homeCard(ContentItem? item, int index) {
    final more = item == null;
    final title = Align(
        alignment: Alignment.centerLeft,
        child: Text(more ? '全部内容' : item.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: UiStyle.posterTitle));
    return GestureDetector(
        key: ValueKey(more ? 'content-more' : item.key),
        onLongPress: more || widget.onLongPress==null ? null : ()=>widget.onLongPress!(item),
        onTap: () {
          _focus(index);
          _openHome(index);
        },
        child: Column(children: [
          Expanded(
              child: ValueListenableBuilder<double>(
                  valueListenable: _position,
                  builder: (_, __, child) => DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(UiStyle.posterRadius),
                          border: _carousel.hasFocus && _center == index
                              ? Border.all(color: UiStyle.accent, width: UiStyle.focusWidth + .5)
                              : null),
                      child: child),
                  child: ClipRRect(
                      borderRadius: BorderRadius.circular(UiStyle.posterRadius),
                      child: more
                          ? const ColoredBox(
                              color: UiStyle.surface,
                              child: Center(
                                  child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                    Icon(Icons.grid_view_rounded, size: 44),
                                    SizedBox(height: 12),
                                    Text('更多', style: TextStyle(fontSize: 27)),
                                    SizedBox(height: 6),
                                    Text('浏览全部',
                                        style:
                                            TextStyle(color: Colors.white60)),
                                  ])))
                          : SizedBox.expand(
                              child: RatedPoster(
                                  item: item,
                                  child: widget.artwork?.call(item) ??
                                      PosterImage(media: item)))))),
          const SizedBox(height: 6),
          SizedBox(
              height: 20,
              child: !widget.focusedTitleOnly
                  ? title
                  : ValueListenableBuilder<double>(
                      valueListenable: _position,
                      child: title,
                      builder: (_, __, child) => AnimatedOpacity(
                        opacity:
                            (_carousel.hasFocus && _center == index) ? 1 : 0,
                        duration: const Duration(milliseconds: 70),
                        child: child,
                      ),
                    )),
          SizedBox(height:12,width:double.infinity,child:!more && widget.subtitle!=null ? Text(widget.subtitle!(item),maxLines:1,style:const TextStyle(fontSize:9.5,height:1.17,color:UiStyle.textSecondary)) : null),
        ]));
  }

  // Loading a page rebuilds the wall two or three times. A card whose inputs are
  // the same is handed back as is, so Flutter leaves it alone.
  final _cards = <String, (Object, Widget)>{};
  Widget _wallCard(ContentItem item, int index, int columns) {
    final inputs = (
      item, index, columns, _wide, widget.gridSubtitle, widget.artwork,
      widget.onLongPress == null, widget.subtitle?.call(item)
    );
    final known = _cards[item.key];
    if (known != null && known.$1 == inputs) return known.$2;
    if (_cards.length > 150) _cards.clear();
    final card = _card(item, index, columns);
    _cards[item.key] = (inputs, card);
    return card;
  }

  Widget _card(ContentItem? item, int index, int columns) {
    final more = item == null;
    return Column(key: ValueKey(more ? 'content-more' : item.key), children: [
      Expanded(
          child: TvTile(
              focusNode: more ? _more : node(item),
              ensureVisible: false,
              enlarge: true,
              focusScale: 1.03,
              chrome: false,
              focusOutline: widget.fullScreen && !_wide,
              focusColor: UiStyle.accent,
              onFocusChanged: (focused) {
                if (!focused) return;
                _last = more ? '@more' : item.key;
                if (widget.fullScreen) {
                  _reveal(more ? _more : node(item));
                  // Ask for the next page five rows early: Douban takes 1-2 s per page.
                  if (index >= _visible.length - columns * 5) _load(automatic: true);
                  _renewSoon(index, columns);
                }
                if (!widget.fullScreen) {
                  setState(() => _center = index);
                  if (_scroll.hasClients)
                    _scroll.animateTo(
                        (index * _step)
                            .clamp(0, _scroll.position.maxScrollExtent),
                        duration: const Duration(milliseconds: 110),
                        curve: Curves.easeOutCubic);
                }
              },
              acceptRepeat: () => !_stepping,
              onDirection: (key) => _direction(key, index, columns, _visible.length),
              onLongPress: more || widget.onLongPress==null ? null : ()=>widget.onLongPress!(item),
              onPressed: () async {
                if (more) {
                  await Future.sync(widget.onMore ?? () {});
                } else {
                  await widget.onOpen(item);
                }
                if (!mounted) return;
                if (more) {
                  focusMore();
                } else if (_visible.isEmpty) {
                  focusContent();
                } else {
                  final current = _visible.indexWhere((e) => e.key == item.key);
                  _focus(current >= 0
                      ? current
                      : index.clamp(0, _visible.length - 1));
                }
              },
              child: Center(
                  child: AspectRatio(
                      aspectRatio: _wide ? 16 / 9 : 2 / 3,
                      child: ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: more
                              ? Container(
                                  color: const Color(0xFF1C212B),
                                  child: const Center(
                                      child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                        Icon(Icons.grid_view_rounded, size: 40),
                                        SizedBox(height: 12),
                                        Text('更多',
                                            style: TextStyle(fontSize: 25)),
                                        SizedBox(height: 5),
                                        Text('浏览全部',
                                            style: TextStyle(
                                                color: Colors.white54))
                                      ])))
                              : SizedBox.expand(
                                  child: RatedPoster(
                                      item: item,
                                      child: widget.artwork?.call(item) ??
                                          PosterImage(media: item)))))))),
      const SizedBox(height: 6),
      SizedBox(
          height: 22,
          child: Text(more ? '全部内容' : item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: UiStyle.gridTitle)),
      if (!more && widget.gridSubtitle && widget.subtitle != null)
        Text(widget.subtitle!(item),maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(fontSize:8.5,color:Colors.white54)),
    ]);
  }

  @override
  Widget build(BuildContext context) => FocusScope(
      node: _scope,
      child: widget.fullScreen
          ? _surface(context)
          : FocusKeyboardListener(
              onPressed:widget.onLongPress==null ? null : (key)=>_homeKey(_carousel,KeyDownEvent(logicalKey:key,physicalKey:PhysicalKeyboardKey.enter,timeStamp:Duration.zero)),
              onLongPress:widget.onLongPress==null ? null : (_) {
                final items=_visible;
                if(items.isNotEmpty && _center<items.length) widget.onLongPress!(items[_center]);
                return KeyEventResult.handled;
              },
              builder:(context)=>Focus(
              focusNode: _carousel,
              onKeyEvent: widget.onLongPress==null ? _homeKey : null,
              onFocusChange: (_) {
                if (mounted) setState(() {});
              },
              child: _surface(context))));

  Widget _surface(BuildContext context) =>
      LayoutBuilder(builder: (context, box) {
        // Indexed/transition layouts can briefly give an inactive page no space.
        if (box.maxWidth < 100 || box.maxHeight < 80)
          return const SizedBox.shrink();
        if (widget.items.isEmpty &&
            !widget.fullScreen &&
            widget.onRetry == null) {
          return Center(
              child: Text(
                  widget.emptyMessage ??
                      (widget.loading ? '正在获取内容…' : '暂无可用内容'),
                  textAlign: TextAlign.center));
        }
        if (widget.items.isEmpty)
          return Center(
              child: SizedBox(
                  width: box.maxWidth * .8,
                  child: TvTile(
                      focusNode: _empty,
                      onPressed: () async {
                        if (!widget.loading) await widget.onRetry?.call();
                      },
                      onDirection: (key) => _direction(key, 0, 1, 1),
                      child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Text(
                              widget.emptyMessage ??
                                  (widget.loading ? '正在获取内容…' : '暂无可用内容'),
                              textAlign: TextAlign.center)))));
        final visible = _visible;
        if (!widget.fullScreen) {
          return AnimatedOpacity(
              opacity: _carousel.hasFocus ? 1 : .9,
              duration: const Duration(milliseconds: 80),
              child: PosterShelf(
                  position: _position,
                  center: _center,
                  focused: _carousel.hasFocus,
                  aspectRatio: _wide ? 16 / 9 : 2 / 3,
                  cards: [
                    for (var i = 0; i < visible.length; i++)
                      _homeCard(visible[i], i),
                    if (widget.onMore != null) _homeCard(null, visible.length)
                  ]));
        }
        final columns = widget.columnCount ?? (_wide
            ? ContentGeometry.videoColumns
            : ContentGeometry.portraitColumns);
        const margin = ContentGeometry.gridMargin;
        const horizontal = ContentGeometry.gridCrossSpacing;
        const vertical = ContentGeometry.gridRowSpacing;
        final label = widget.gridSubtitle && widget.subtitle != null ? 46.0 : ContentGeometry.gridLabelHeight;
        final width =
            (box.maxWidth - margin * 2 - (columns - 1) * horizontal) / columns;
        final maximumArt = ((box.maxHeight - margin * 2 - vertical) / 2 - label)
            .clamp(40.0, 600.0);
        final artHeight =
            (width / (_wide ? 16 / 9 : 2 / 3)).clamp(1.0, maximumArt);
        final extent = artHeight + label;
        _gridColumns = columns;
        _step = extent + vertical;
        _artHeight = artHeight;
        if (visible.length <= columns * 2 && widget.hasMore) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && ModalRoute.of(context)?.isCurrent != false)
              _load(automatic: true);
          });
        }
        return NotificationListener<ScrollNotification>(
            onNotification: (n) {
              if (n.metrics.extentAfter < extent * 4 && widget.hasMore)
                _load(automatic: true);
              return false;
            },
            // Builder: cards are created only as they scroll into view, not
            // for every loaded page on each rebuild.
            child: GridView.builder(
                controller: _scroll,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisSpacing: vertical,
                    crossAxisSpacing: horizontal,
                    childAspectRatio: width / extent),
                padding: const EdgeInsets.all(margin),
                itemCount: visible.length,
                itemBuilder: (_, i) =>
                    _wallCard(visible[i], i, columns)));
      });
  @override
  void dispose() {
    _renew?.cancel();
    _position.dispose();
    _carousel.dispose();
    _scope.dispose();
    _scroll.dispose();
    _more.dispose();
    _empty.dispose();
    for (final n in _nodes.values) {
      n.dispose();
    }
    super.dispose();
  }
}

class ContentGridPage extends StatefulWidget {
  final String title;
  final bool doubleBackToExit;
  final bool allowMetadataFilter;
  final Listenable listenable;
  final List<ContentItem> Function() items;
  final bool Function() hasMore, loading;
  final int Function()? freshCount;
  final Future<void> Function()? renewMore;
  final String? Function()? error;
  final Future<void> Function() loadMore;
  final Future<void> Function(ContentItem) onOpen;
  final Future<void> Function()? filter, search, refresh, ensureFresh;
  final Widget Function(ContentItem)? artwork;
  final String Function(ContentItem)? subtitle;
  const ContentGridPage(
      {super.key,
      required this.title,
      this.doubleBackToExit = false,
      this.allowMetadataFilter = false,
      required this.listenable,
      required this.items,
      required this.hasMore,
      required this.loading,
      required this.loadMore,
      required this.onOpen,
      this.freshCount,
      this.renewMore,
      this.filter,
      this.refresh, this.ensureFresh,
      this.search,
      this.artwork,
      this.subtitle,
      this.error});
  @override
  State<ContentGridPage> createState() => _ContentGridPageState();
}

class _ContentGridPageState extends State<ContentGridPage> with WidgetsBindingObserver {
  @override void initState() {super.initState();WidgetsBinding.instance.addObserver(this);WidgetsBinding.instance.addPostFrameCallback((_){if(mounted)widget.ensureFresh?.call();});}
  @override void didChangeAppLifecycleState(AppLifecycleState state) {
    if(state==AppLifecycleState.resumed && mounted && ModalRoute.of(context)?.isCurrent==true) widget.ensureFresh?.call();
  }
  // Expanded grids are ordinary child routes: one Back always pops once.
  Future<bool> _back() async => true;

  final _viewFilters = <String, String>{};
  // Pages are merged and re-sorted by their sources (a later page can land
  // above posters already shown). Keep what is on screen where it is and add
  // new posters at the end, so loading more never reshuffles the wall.
  final _order = <String>[];
  List<ContentItem> _stable(List<ContentItem> items) {
    final byKey = {for (final i in items) i.key: i};
    _order.removeWhere((k) => !byKey.containsKey(k));
    final known = _order.toSet();
    for (final i in items) {
      if (known.add(i.key)) _order.add(i.key);
    }
    return [for (final k in _order) byKey[k]!];
  }
  int? _freshSeen;
  /// Today's first page puts new titles on top, unless someone is already
  /// further down the wall; they find them there next time.
  void _newDay() {
    final fresh = widget.freshCount?.call();
    if (fresh == null) return;
    final before = _freshSeen;
    _freshSeen = fresh;
    if (before == null || fresh >= before) return;
    final grid = _grid.currentState;
    if (grid == null || !grid.atTop) return;
    _order.clear();
    if (grid.hasContentFocus) WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.of(context)?.isCurrent != false) grid.focusFirst();
    });
  }
  Future<void> _filterView() async {
    final result = await showDialog<Map<String,String>>(context: context, builder: (_) => DiscoveryFilters(
      provider: 'douban', initial: _viewFilters, column: widget.items().any((i) => i.contentType == 'variety') ? 'variety' : 'filters',
      allowedFields: {...gridFilterFields(widget.items()), ..._viewFilters.keys}, title: '筛选当前分类已加载内容'));
    if (!mounted || result == null) return;
    setState(() { _viewFilters..clear()..addAll(result); _order.clear(); });
  }

  final _header = FocusNode();
  final _filter = FocusNode();
  final _grid = GlobalKey<ContentGridState>();
  @override
  Widget build(BuildContext context) => WillPopScope(
      onWillPop: _back,
      child: Scaffold(
          backgroundColor: UiStyle.background,
          body: SafeArea(
              child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
                  child: AnimatedBuilder(
                      animation: widget.listenable,
                      builder: (context, _) {
                        final items = widget.items();
                        // Not reached is not the same as nothing there.
                        final failed = items.isEmpty && widget.error?.call() != null;
                        _newDay();
                        return Column(children: [
                            NavigationRow(
                                onUp: () {},
                                onDown: () => _grid.currentState?.focusFirst(),
                                child: Row(children: [
                                  Text(widget.title,
                                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
                                  const Spacer(),
                                  if (widget.filter != null || widget.allowMetadataFilter && (_viewFilters.isNotEmpty || gridFilterFields(items).isNotEmpty))
                                    SizedBox(
                                        width: 64,
                                        height: 28,
                                        child: TvTile(
                                            focusNode: _filter,
                                            onPressed: widget.filter == null ? _filterView : () async {
                                              await widget.filter!();
                                              if (mounted) setState(_order.clear);
                                            },
                                            onDirection: (key) {
                                              if (key ==
                                                  LogicalKeyboardKey
                                                      .arrowDown) {
                                                _grid.currentState
                                                    ?.focusFirst();
                                                return KeyEventResult.handled;
                                              }
                                              return KeyEventResult.ignored;
                                            },
                                            child: const Center(
                                                child: Text('筛选',style:UiStyle.action)))),
                                  const SizedBox(width: 12),
                                  if(widget.refresh!=null) TextButton(onPressed:(){setState(_order.clear);widget.refresh!();},child:const Text('刷新')),
                        if(widget.search!=null) ...[
                                    SizedBox(width:64,height:28,child:TvTile(onPressed:widget.search!,child:const Center(child:Text('搜索',style:UiStyle.action)))),
                                    const SizedBox(width:12),
                                  ],
                                  SizedBox(
                                      width: 64,
                                      height: 28,
                                      child: TvTile(
                                          focusNode: _header,
                                          autofocus: true,
                                          onDirection: (key) {
                                            if (key ==
                                                LogicalKeyboardKey.arrowDown) {
                                              _grid.currentState?.focusFirst();
                                              return KeyEventResult.handled;
                                            }
                                            return KeyEventResult.ignored;
                                          },
                                          onPressed: () async {
                                            Navigator.pop(context);
                                          },
                                          child:
                                              const Center(child: Text('返回',style:UiStyle.action)))),
                                ])),
                            const SizedBox(height: 6),
                            if (items.isNotEmpty && widget.error?.call() != null)
                              Text(widget.error!.call()!,
                                  style:
                                      const TextStyle(color: Colors.white54)),
                            Expanded(
                                child: ContentGrid(
                                    key: _grid,
                                    fullScreen: true,
                                    gridSubtitle: widget.subtitle != null,
                                    items: _stable(filterGridItems(items, _viewFilters)),
                                    onOpen: widget.onOpen,
                                    hasMore: widget.hasMore(),
                                    loading: widget.loading(),
                                    freshCount: widget.freshCount?.call(),
                                    renewMore: widget.renewMore,
                                    emptyMessage: widget.loading()
                                        ? '正在获取内容…'
                                        : failed
                                            ? '这次没有取到内容，按确定键重试'
                                            : '此条件下暂无内容，请调整筛选或返回重试',
                                    onRetry: failed ? widget.refresh : null,
                                    loadMore: widget.loadMore,
                                    artwork: widget.artwork,
                                    onUp: _header.requestFocus,
                                    subtitle: widget.subtitle)),
                          ]);
                      })))));
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _header.dispose();
    _filter.dispose();
    super.dispose();
  }
}
