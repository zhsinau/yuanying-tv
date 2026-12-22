import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class FieldFocusDiagnostics {
  static bool _installed = false;
  static int _sequence = 0;
  static Map<String, Object?> point(FocusNode? n) {
    if (n == null || n.context == null) return {'id': null};
    final r = n.rect;
    return {
      'id': identityHashCode(n),
      'kind': (n.debugLabel ?? n.runtimeType.toString()).split(':').first,
      'rect': [
        r.left.round(),
        r.top.round(),
        r.width.round(),
        r.height.round()
      ],
      'primary': n.hasPrimaryFocus
    };
  }

  static void install() {
    if (_installed || !const bool.fromEnvironment('LTV_NUVIO_TEST')) return;
    _installed = true;
    FocusManager.instance.addEarlyKeyEventHandler((event) {
      if (event is! KeyDownEvent ||
          !const [
            LogicalKeyboardKey.arrowUp,
            LogicalKeyboardKey.arrowDown,
            LogicalKeyboardKey.arrowLeft,
            LogicalKeyboardKey.arrowRight,
            LogicalKeyboardKey.enter,
            LogicalKeyboardKey.select
          ].contains(event.logicalKey)) return KeyEventResult.ignored;
      final seq = ++_sequence,
          before = point(FocusManager.instance.primaryFocus);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        debugPrint('LtvFocus ${jsonEncode({
              'sequence': seq,
              'key': event.logicalKey.keyLabel,
              'before': before,
              'after': point(FocusManager.instance.primaryFocus)
            })}');
      });
      WidgetsBinding.instance.scheduleFrame();
      return KeyEventResult.ignored;
    });
  }
}
