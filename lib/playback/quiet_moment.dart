import 'dart:async';
import 'package:flutter/services.dart';

/// Lets background work that holds up the screen wait until the remote has not
/// been used for a moment.
class QuietMoment {
  static const pause = Duration(seconds: 3);
  final _since = Stopwatch();
  bool _seen(KeyEvent event) {
    _since..reset()..start();
    return false;
  }

  void start() => HardwareKeyboard.instance.addHandler(_seen);
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_seen);
    _since..stop()..reset();
  }

  Future<void> wait() async {
    // Presses made during the previous piece of work are handled first.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    while (_since.isRunning && _since.elapsed < pause) {
      await Future<void>.delayed(pause - _since.elapsed);
    }
  }
}
