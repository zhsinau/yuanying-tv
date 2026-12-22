import 'package:flutter/widgets.dart';

/// Paint the new menu focus before committing a potentially expensive content
/// selection. Repeated keys coalesce to the latest selection, never its focus.
class NavigationCommit {
  int _revision = 0;
  bool _disposed = false;
  void schedule(VoidCallback action) {
    final revision = ++_revision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_disposed && revision == _revision) action();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void dispose() {
    _disposed = true;
    _revision++;
  }
}
