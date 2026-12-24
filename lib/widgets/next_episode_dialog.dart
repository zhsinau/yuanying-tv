import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'tv_tile.dart';

/// Counts down to the next episode after one played to its end. True when it
/// should start; Back, "取消" or leaving the app keep the page as it is.
Future<bool> showNextEpisodeCountdown(BuildContext context, String label) async =>
    await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _Countdown(label)) ==
    true;

class _Countdown extends StatefulWidget {
  final String label;
  const _Countdown(this.label);
  @override
  State<_Countdown> createState() => _CountdownState();
}

class _CountdownState extends State<_Countdown> {
  final _play = FocusNode(), _cancel = FocusNode();
  late final Timer _timer;
  int _seconds = 5;
  bool _closed = false;

  void _finish(bool play) {
    if (_closed || !mounted) return;
    _closed = true;
    _timer.cancel();
    Navigator.of(context).pop(play);
  }

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_seconds > 1) {
        setState(() => _seconds--);
        return;
      }
      // Home was pressed or the TV went to sleep meanwhile: play nothing.
      final state = WidgetsBinding.instance.lifecycleState;
      _finish(state == null || state == AppLifecycleState.resumed);
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    _play.dispose();
    _cancel.dispose();
    super.dispose();
  }

  Widget _action(String text, FocusNode node, bool play) => Expanded(
      child: SizedBox(
          height: 48,
          child: TvTile(
              focusNode: node,
              autofocus: play,
              ensureVisible: false,
              onPressed: () => _finish(play),
              onDirection: (key) {
                if (key == LogicalKeyboardKey.arrowLeft) _play.requestFocus();
                if (key == LogicalKeyboardKey.arrowRight) _cancel.requestFocus();
                return KeyEventResult.handled;
              },
              child: Center(child: Text(text, style: const TextStyle(fontSize: 18))))));

  @override
  Widget build(BuildContext context) => Dialog(
      child: SizedBox(
          width: 440,
          child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text('$_seconds 秒后播放下一集',
                    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600)),
                const SizedBox(height: 10),
                Text(widget.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 18)),
                const SizedBox(height: 20),
                Row(children: [
                  _action('立即播放', _play, true),
                  const SizedBox(width: 12),
                  _action('取消', _cancel, false),
                ]),
              ]))));
}
