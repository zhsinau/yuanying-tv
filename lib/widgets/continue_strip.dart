import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/content_item.dart';
import '../providers/poster_cache.dart';
import 'tv_tile.dart';
import 'ui_style.dart';

class ContinueCardData {
  final ContentItem item;
  final String title, subtitle;
  /// Watched fraction 0..1, or null when unknown (series summary).
  final double? progress;
  const ContinueCardData(this.item, this.title, this.subtitle, this.progress);
}

/// Style B "继续观看": up to four wide cards with artwork, title, a progress
/// bar and time left. Remote: left/right inside the row, up/down leave it.
class ContinueStrip extends StatefulWidget {
  final List<ContinueCardData> cards;
  final Future<void> Function(ContentItem) onOpen;
  final Future<void> Function(ContentItem)? onLongPress;
  final VoidCallback onUp, onDown;
  const ContinueStrip(
      {super.key,
      required this.cards,
      required this.onOpen,
      required this.onUp,
      required this.onDown,
      this.onLongPress});
  static const columns = 4, gap = 12.0, text = 46.0;
  @override
  State<ContinueStrip> createState() => ContinueStripState();
}

class ContinueStripState extends State<ContinueStrip> {
  final _nodes = <String, FocusNode>{};
  String? _last;
  FocusNode _node(String key) =>
      _nodes.putIfAbsent(key, () => FocusNode(debugLabel: 'Continue $key'));

  void focusContent() {
    if (widget.cards.isEmpty) return;
    final i = widget.cards.indexWhere((c) => c.item.key == _last);
    _node(widget.cards[i < 0 ? 0 : i].item.key).requestFocus();
  }

  @override
  void didUpdateWidget(ContinueStrip old) {
    super.didUpdateWidget(old);
    final keys = widget.cards.map((c) => c.item.key).toSet();
    final stale = _nodes.keys.where((k) => !keys.contains(k)).toList();
    final focused = stale.any((k) => _nodes[k]!.hasFocus);
    final gone = [for (final k in stale) _nodes.remove(k)!];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final n in gone) {
        n.dispose();
      }
      if (mounted && focused) focusContent();
    });
  }

  @override
  void dispose() {
    for (final n in _nodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  KeyEventResult _direction(int i, LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.arrowUp) {
      widget.onUp();
    } else if (key == LogicalKeyboardKey.arrowDown) {
      widget.onDown();
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      if (i == 0) return KeyEventResult.ignored; // the home rail takes it
      _node(widget.cards[i - 1].item.key).requestFocus();
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (i < widget.cards.length - 1)
        _node(widget.cards[i + 1].item.key).requestFocus();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        const k = ContinueStrip.columns, gap = ContinueStrip.gap;
        final width = (box.maxWidth - gap * (k - 1)) / k;
        final art = width * 9 / 16;
        return SizedBox(
            height: art + ContinueStrip.text + 4,
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (var i = 0; i < widget.cards.length; i++) ...[
                if (i > 0) const SizedBox(width: gap),
                SizedBox(
                    width: width,
                    height: art + ContinueStrip.text,
                    child: _card(widget.cards[i], i, art)),
              ]
            ]));
      });

  Widget _card(ContinueCardData card, int i, double art) => TvTile(
      key: ValueKey('continue-${card.item.key}'),
      focusNode: _node(card.item.key),
      radius: UiStyle.cardRadius,
      surfaceColor: UiStyle.surface,
      focusedSurfaceColor: UiStyle.focusSurface,
      enlarge: true,
      focusScale: 1.04,
      ensureVisible: false,
      onFocusChanged: (focused) {
        if (focused) _last = card.item.key;
      },
      onDirection: (key) => _direction(i, key),
      onLongPress: widget.onLongPress == null
          ? null
          : () => widget.onLongPress!(card.item),
      onPressed: () => widget.onOpen(card.item),
      child: ClipRRect(
          borderRadius: BorderRadius.circular(UiStyle.cardRadius),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(height: art, child: _ContinueArt(item: card.item)),
            Expanded(
                child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(card.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 13, fontWeight: FontWeight.w700)),
                          if (card.progress != null)
                            ClipRRect(
                                borderRadius: BorderRadius.circular(1),
                                child: LinearProgressIndicator(
                                    value: card.progress!.clamp(0.0, 1.0),
                                    minHeight: 2,
                                    color: UiStyle.accent,
                                    backgroundColor: const Color(0xFF2E3543))),
                          Text(card.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 10, color: UiStyle.textSecondary)),
                        ]))),
          ])));
}

/// Backdrop (or poster) cropped to the card, decoded small.
class _ContinueArt extends StatefulWidget {
  final ContentItem item;
  const _ContinueArt({required this.item});
  @override
  State<_ContinueArt> createState() => _ContinueArtState();
}

class _ContinueArtState extends State<_ContinueArt> {
  Future<Uint8List>? _bytes;
  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(_ContinueArt old) {
    super.didUpdateWidget(old);
    if (old.item.key != widget.item.key) _start();
  }

  void _start() {
    final uri = widget.item.backdrop ?? widget.item.poster;
    _bytes = uri == null ? null : PosterCache.instance.load(uri);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
      future: _bytes,
      builder: (context, snapshot) => snapshot.hasData
          ? Image.memory(snapshot.data!,
              fit: BoxFit.cover,
              cacheWidth: 480,
              gaplessPlayback: true,
              errorBuilder: (_, __, ___) => const _ArtPlaceholder())
          : const _ArtPlaceholder());
}

class _ArtPlaceholder extends StatelessWidget {
  const _ArtPlaceholder();
  @override
  Widget build(BuildContext context) => const ColoredBox(
      color: Color(0xFF242A36),
      child: Center(
          child: Icon(Icons.play_circle_outline,
              size: 30, color: UiStyle.textSecondary)));
}
