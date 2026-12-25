import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// OK of the remote, once per press. A menu opened by holding OK has its first
/// item selected while the button is still down; the repeats must not pick it.
final Map<ShortcutActivator, Intent> okShortcuts = {
  for (final e in WidgetsApp.defaultShortcuts.entries)
    if (e.value is! ActivateIntent) e.key: e.value,
  for (final key in [
    LogicalKeyboardKey.select, LogicalKeyboardKey.enter, LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.space, LogicalKeyboardKey.gameButtonA, LogicalKeyboardKey.gameButtonSelect,
  ])
    SingleActivator(key, includeRepeats: false): const ActivateIntent(),
};

/// A dialog that opens with nothing selected ignores the first OK of the
/// remote and looks stuck. Selects its first item, unless the dialog chose one.
class DialogFocus extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is! RawDialogRoute) return;
    // Autofocus and a dialog's own choice are applied in the first frames.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _select(route));
      WidgetsBinding.instance.scheduleFrame();
    });
  }

  void _select(RawDialogRoute<dynamic> route) {
    final context = route.subtreeContext;
    if (!route.isCurrent || context == null || !context.mounted) return;
    final focused = FocusManager.instance.primaryFocus, scope = FocusScope.of(context);
    if (focused != null && focused is! FocusScopeNode && focused.ancestors.contains(scope)) return;
    final first = FocusTraversalGroup.of(context).findFirstFocus(scope, ignoreCurrentFocus: true);
    // A text field would bring up the keyboard unasked.
    if (first?.context?.findAncestorWidgetOfExactType<EditableText>() != null) return;
    first?.requestFocus();
  }
}
