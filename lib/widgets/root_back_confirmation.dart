import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'tv_tile.dart';

/// Intercepts only the root route; nested routes retain their normal Back handling.
class RootBackConfirmation extends StatefulWidget {
  final Widget child;
  final bool Function()? handleLocalBack;
  const RootBackConfirmation({super.key, required this.child, this.handleLocalBack});
  @override
  State<RootBackConfirmation> createState() => _RootBackConfirmationState();
}

class _RootBackConfirmationState extends State<RootBackConfirmation> {
  bool _showing = false;
  Future<bool> _back() async {
    if (widget.handleLocalBack?.call() == true) return false;
    if (_showing) return false;
    _showing = true;
    try {
      final leave = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const _ExitDialog(),
      );
      if (leave == true && mounted) await SystemNavigator.pop();
    } finally {
      _showing = false;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      WillPopScope(onWillPop: _back, child: widget.child);
}

class _ExitDialog extends StatefulWidget {
  const _ExitDialog();
  @override
  State<_ExitDialog> createState() => _ExitDialogState();
}

class _ExitDialogState extends State<_ExitDialog> {
  final _no = FocusNode(), _yes = FocusNode();
  Timer? _timer;
  int _seconds = 5;
  bool _closed = false;
  void _finish(bool leave) {
    if (_closed || !mounted) return;
    _closed = true;
    _timer?.cancel();
    Navigator.of(context).pop(leave);
  }

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _closed) return;
      if (_seconds == 1) {
        _finish(false);
      } else {
        setState(() => _seconds--);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _no.dispose();
    _yes.dispose();
    super.dispose();
  }

  Widget _action(String label, FocusNode node, bool leave) => Expanded(
        child: SizedBox(
            height: 48,
            child: TvTile(
              focusNode: node,
              autofocus: !leave,
              ensureVisible: false,
              onPressed: () => _finish(leave),
              onDirection: (key) {
                if (key == LogicalKeyboardKey.arrowLeft) {
                  _no.requestFocus();
                  return KeyEventResult.handled;
                }
                if (key == LogicalKeyboardKey.arrowRight) {
                  _yes.requestFocus();
                  return KeyEventResult.handled;
                }
                if (key == LogicalKeyboardKey.arrowUp ||
                    key == LogicalKeyboardKey.arrowDown)
                  return KeyEventResult.handled;
                return KeyEventResult.ignored;
              },
              child: Center(
                  child: Text(label, style: const TextStyle(fontSize: 20))),
            )),
      );
  @override
  Widget build(BuildContext context) => WillPopScope(
        onWillPop: () async {
          _finish(false);
          return false;
        },
        child: Dialog(
          backgroundColor: const Color(0xF21A1F28),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: SizedBox(
              width: 420,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Text('是否返回系统桌面？',
                      style:
                          TextStyle(fontSize: 24, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 12),
                  Text('$_seconds秒后自动取消',
                      style:
                          const TextStyle(fontSize: 17, color: Colors.white60)),
                  const SizedBox(height: 24),
                  Row(children: [
                    _action('否', _no, false),
                    const SizedBox(width: 12),
                    _action('是', _yes, true)
                  ]),
                ]),
              )),
        ),
      );
}
