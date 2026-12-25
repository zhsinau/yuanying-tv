import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'focus_keyboard_listener.dart';
import 'app_card_keys.dart';
import 'ui_style.dart';

/// One focusable surface; focus repaints this tile rather than its entire row.
class TvTile extends StatefulWidget {
  final Widget child;
  final VoidCallback onPressed;
  final VoidCallback? onLongPress;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool selected;
  final bool enlarge;
  final double focusScale;
  final bool chrome;
  final bool focusOutline;
  final bool ensureVisible;
  final Color? focusColor, surfaceColor, selectedColor, focusedSurfaceColor;
  final double radius;
  final ValueChanged<bool>? onFocusChanged;
  final KeyEventResult Function(LogicalKeyboardKey)? onDirection;
  /// Whether a held key may take another step now. Single presses always do.
  final bool Function()? acceptRepeat;
  const TvTile(
      {super.key,
      required this.child,
      required this.onPressed,
      this.onLongPress,
      this.focusNode,
      this.autofocus = false,
      this.selected = false,
      this.enlarge = false,
      this.focusScale = 1.2,
      this.chrome = true,
      this.focusOutline = false,
      this.ensureVisible = true,
      this.focusColor,
      this.surfaceColor,
      this.selectedColor,
      this.focusedSurfaceColor,
      this.radius = UiStyle.radius,
      this.onFocusChanged,
      this.onDirection,
      this.acceptRepeat});
  @override
  State<TvTile> createState() => _TvTileState();
}

class _TvTileState extends State<TvTile> {
  late final FocusNode _ownedNode = FocusNode();
  FocusNode get _node => widget.focusNode ?? _ownedNode;
  bool _focused = false;
  @override
  void didUpdateWidget(TvTile old) {
    super.didUpdateWidget(old);
    // A node that moved on to another tile no longer reports to this one.
    if (old.focusNode != widget.focusNode) _focused = _node.hasFocus;
  }

  @override
  void dispose() {
    _ownedNode.dispose();
    super.dispose();
  }

  KeyEventResult _pressed(LogicalKeyboardKey key) {
    if (AppCardKeys.validationKeys.contains(key)) {
      widget.onPressed();
      return KeyEventResult.handled;
    }
    return widget.onDirection?.call(key) ?? KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final surface = Focus(
      focusNode: _node,
      autofocus: widget.autofocus,
      onFocusChange: (value) {
        setState(() => _focused = value);
        widget.onFocusChanged?.call(value);
        if (value && widget.ensureVisible) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _node.hasFocus) {
              Scrollable.ensureVisible(context,
                  duration: const Duration(milliseconds: 80),
                  alignmentPolicy:
                      ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
            }
          });
        }
      },
      onKeyEvent: widget.onLongPress != null
          ? (_, event) => KeyEventResult.ignored
          : (_, event) {
              if (event is KeyRepeatEvent &&
                  AppCardKeys.validationKeys.contains(event.logicalKey))
                return KeyEventResult.handled;
              if (event is KeyRepeatEvent && widget.acceptRepeat?.call() == false)
                return KeyEventResult.handled;
              if (event is KeyDownEvent || event is KeyRepeatEvent)
                return _pressed(event.logicalKey);
              if (event is KeyUpEvent &&
                  AppCardKeys.validationKeys.contains(event.logicalKey))
                return KeyEventResult.handled;
              return KeyEventResult.ignored;
            },
      child: AnimatedScale(
        scale: _focused && widget.enlarge ? widget.focusScale : 1,
        duration: const Duration(milliseconds: 80),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(widget.radius),
            // Focus = neutral lift + accent ring (static colors, no shadow);
            // selection keeps its quiet accent tint when focus moves away.
            color: !widget.chrome
                ? Colors.transparent
                : _focused
                    ? widget.focusedSurfaceColor ?? UiStyle.focusSurface
                    : widget.selected
                    ? widget.selectedColor ?? accent.withOpacity(0.16)
                    : widget.surfaceColor ?? UiStyle.tileSurface,
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(widget.radius),
            border: (widget.chrome || widget.focusOutline)
                ? Border.all(
                    color: _focused
                        ? widget.focusColor ?? UiStyle.accent
                        : Colors.transparent,
                    width: UiStyle.focusWidth)
                : null,
          ),
          // Poster tiles show no press ripple, and a wall creates six per row:
          // leaving out the ripple layers makes a new row cheaper.
          child: !widget.chrome
              ? GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onPressed,
                  onLongPress: widget.onLongPress,
                  child: DefaultTextStyle(
                      style: Theme.of(context).textTheme.bodyMedium!,
                      child: widget.child))
              : Material(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                      canRequestFocus: false,
                      onTap: widget.onPressed,
                      onLongPress: widget.onLongPress,
                      borderRadius: BorderRadius.circular(10),
                      child: widget.child)),
        ),
      ),
    );
    if (widget.onLongPress == null) return surface;
    return FocusKeyboardListener(
        onPressed: _pressed,
        onLongPress: (_) {
          widget.onLongPress!();
          return KeyEventResult.handled;
        },
        builder: (_) => surface);
  }
}
