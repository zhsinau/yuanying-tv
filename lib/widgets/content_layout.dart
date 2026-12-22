import 'ui_style.dart';

import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'navigation_row.dart';

/// The existing global-discovery menu is the reference for every home page.
class SecondaryNavigation extends StatelessWidget {
  final Widget child;
  final VoidCallback onUp, onDown;
  const SecondaryNavigation(
      {super.key,
      required this.child,
      required this.onUp,
      required this.onDown});
  @override
  Widget build(BuildContext context) => SizedBox(
      height: 34,
      child: DefaultTextStyle.merge(
          style: UiStyle.category,
          child: NavigationRow(onUp: onUp, onDown: onDown, child: child)));
}

class HomeContentStatus extends StatelessWidget {
  final String text;
  const HomeContentStatus(this.text, {super.key});
  @override
  Widget build(BuildContext context) => SizedBox(
      width: double.infinity,
      height: 20,
      child: Align(
          alignment: Alignment.topLeft,
          child: Text(text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, color: Colors.white38))));
}

/// Status paints in the spare top corner, without resizing the carousel when
/// cached/loading/error text changes or another provider becomes active.
class DockFocusSignal extends InheritedNotifier<ValueNotifier<bool>> {
  const DockFocusSignal(
      {super.key, required ValueNotifier<bool> signal, required super.child})
      : super(notifier: signal);
  static bool active(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<DockFocusSignal>()
          ?.notifier
          ?.value ??
      false;
}

class HomeContentFrame extends StatelessWidget {
  final Widget child;
  final String status;
  const HomeContentFrame({super.key, required this.child, this.status = ''});
  @override
  Widget build(BuildContext context) => AnimatedOpacity(
      opacity: DockFocusSignal.active(context) ? .42 : 1,
      duration: const Duration(milliseconds: 160),
      child: Stack(clipBehavior: Clip.none, fit: StackFit.expand, children: [
        child,
        if (status.isNotEmpty)
          Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: IgnorePointer(child: HomeContentStatus(status))),
      ]));
}

class ContentGeometry {
  static const labelHeight = 34.0, centerOffset = 0.0;
  static const homeOverscan = 48.0;
  static const portraitColumns = 6, videoColumns = 3;
  static const gridMargin = 12.0,
      gridCrossSpacing = 16.0,
      gridRowSpacing = 18.0,
      gridLabelHeight = 28.0;
  static double posterHeight(Size viewport, Size available) => math.max(
      1,
      math.min(viewport.height * .52,
          available.height - labelHeight - centerOffset * 2));

  /// The existing poster baseline and 34px caption remain fixed. Increase art
  /// upward until its top gap matches the caption-to-Dock gap (8px safety).
  static Rect moviePoster(Size viewport, Size available, {double overscan = homeOverscan}) {
    final oldHeight = posterHeight(viewport, available);
    final oldTop = (available.height - oldHeight - labelHeight) / 2 + centerOffset;
    final bottom = oldTop + oldHeight;
    // Dock: existing 8px gap, 66px shelf, icon bottom=6 and region height=48.
    final dockTop = available.height - overscan + 8 + 66 - 6 - 48;
    final bottomGap = dockTop - (bottom + labelHeight);
    final top = math.min(oldTop, math.max(8.0, bottomGap));
    final height = bottom - top;
    return Rect.fromLTWH(0, top, height * 2 / 3, height);
  }
}
