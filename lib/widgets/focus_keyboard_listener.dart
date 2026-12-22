/*
 * FLauncher
 * Copyright (C) 2021  Étienne Fesser
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

import 'dart:async';

import 'package:flauncher/widgets/app_card_keys.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class FocusKeyboardListener extends StatefulWidget {
  final WidgetBuilder builder;
  final KeyEventResult Function(LogicalKeyboardKey)? onPressed;
  final KeyEventResult Function(LogicalKeyboardKey)? onLongPress;

  FocusKeyboardListener({
    Key? key,
    required this.builder,
    this.onPressed,
    this.onLongPress,
  }) : super(key: key);

  @override
  _FocusKeyboardListenerState createState() => _FocusKeyboardListenerState();
}

class _FocusKeyboardListenerState extends State<FocusKeyboardListener> {
  Timer? _longPressTimer;
  bool _longPressFired = false;
  LogicalKeyboardKey? _pressedKey;
  final Set<LogicalKeyboardKey> _handledKeys = {};

  @override
  void dispose() {
    _longPressTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
        canRequestFocus: false,
        onFocusChange: (focused) {
          if (!focused) { _resetPress(); _handledKeys.clear(); }
        },
        onKeyEvent: (_, keyEvent) => _handleKey(context, keyEvent),
        child: Builder(builder: widget.builder),
      );

  KeyEventResult _handleKey(BuildContext context, KeyEvent keyEvent) {
    if (keyEvent is KeyRepeatEvent) {
      final key = keyEvent.logicalKey;
      if (AppCardKeys.longPressableKeys.contains(key)) return KeyEventResult.handled;
      if (key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.arrowRight ||
          key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown) {
        final result = widget.onPressed?.call(key) ?? KeyEventResult.ignored;
        if (result == KeyEventResult.handled) {
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      }
    }

    switch (keyEvent.runtimeType) {
      case KeyDownEvent:
      case KeyRepeatEvent:
        return _keyDownEvent(context, keyEvent.logicalKey);
      case KeyUpEvent:
        return _keyUpEvent(context, keyEvent.logicalKey);
    }
    return KeyEventResult.handled;
  }

  void _resetPress() {
    _longPressTimer?.cancel();
    _longPressTimer = null;
    _pressedKey = null;
    _longPressFired = false;
  }

  KeyEventResult _keyDownEvent(BuildContext context, LogicalKeyboardKey key) {
    if (!AppCardKeys.longPressableKeys.contains(key)) {
      final result = widget.onPressed?.call(key) ?? KeyEventResult.ignored;
      if (result == KeyEventResult.handled) _handledKeys.add(key);
      return result;
    }
    // A repeat is never a new press, including after focus returns from a menu.
    // _handleKey filters repeats before this method; duplicate DOWN is consumed.
    if (_pressedKey != null) return KeyEventResult.handled;
    _pressedKey = key;
    _longPressFired = false;
    if (AppCardKeys.menuKeys.contains(key)) {
      _longPressFired = true;
      return widget.onLongPress?.call(key) ?? KeyEventResult.ignored;
    }
    _longPressTimer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted || _pressedKey != key || _longPressFired) return;
      _longPressFired = true;
      widget.onLongPress?.call(key);
    });
    return KeyEventResult.handled;
  }

  KeyEventResult _keyUpEvent(BuildContext context, LogicalKeyboardKey key) {
    if (_handledKeys.remove(key)) return KeyEventResult.handled;
    if (_pressedKey != key) return KeyEventResult.ignored;
    final fired = _longPressFired;
    _resetPress();
    return fired ? KeyEventResult.handled :
        widget.onPressed?.call(key) ?? KeyEventResult.ignored;
  }
}
