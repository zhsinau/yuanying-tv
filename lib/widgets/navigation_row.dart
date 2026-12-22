import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Keep menu navigation in its own layer, including ordinary Material buttons.
class NavigationRow extends StatelessWidget {
  final Widget child;
  final VoidCallback onUp, onDown;
  const NavigationRow(
      {super.key,
      required this.child,
      required this.onUp,
      required this.onDown});
  @override
  Widget build(BuildContext context) => Focus(
      canRequestFocus: false,
      onKeyEvent: (scope, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent)
          return KeyEventResult.ignored;
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.arrowUp) {
          onUp();
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowDown) {
          onDown();
          return KeyEventResult.handled;
        }
        if (key != LogicalKeyboardKey.arrowLeft &&
            key != LogicalKeyboardKey.arrowRight) return KeyEventResult.ignored;
        final nodes = scope.descendants
            .where((n) =>
                n.canRequestFocus &&
                !n.skipTraversal &&
                n.context != null &&
                n.rect.width > 0)
            .toList()
          ..sort((a, b) => a.rect.center.dx.compareTo(b.rect.center.dx));
        final current = nodes.indexWhere((n) => n.hasPrimaryFocus);
        // Left from the first item leaves the row, so the home rail can take it.
        if (current == 0 && key == LogicalKeyboardKey.arrowLeft)
          return KeyEventResult.ignored;
        if (current >= 0) {
          final next =
              (current + (key == LogicalKeyboardKey.arrowLeft ? -1 : 1))
                  .clamp(0, nodes.length - 1);
          nodes[next].requestFocus();
        }
        return KeyEventResult.handled;
      },
      child: child);
}
