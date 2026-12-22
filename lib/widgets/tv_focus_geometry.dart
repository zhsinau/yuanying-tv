import 'package:flutter/widgets.dart';

/// Cross-row navigation uses actual mounted geometry, not a remembered column.
bool focusNearestX(Iterable<FocusNode> candidates, {FocusNode? from}) {
  final source = from ?? FocusManager.instance.primaryFocus;
  if (source?.context == null) return false;
  final x = source!.rect.center.dx;
  final nodes = candidates
      .where((n) =>
          n.context != null &&
          n.canRequestFocus &&
          n.rect.width > 0 &&
          n.rect.height > 0)
      .toList()
    ..sort((a, b) =>
        (a.rect.center.dx - x).abs().compareTo((b.rect.center.dx - x).abs()));
  if (nodes.isEmpty) return false;
  nodes.first.requestFocus();
  return true;
}
