import 'dart:io';

import 'package:flauncher/playback/local_range_proxy.dart';

/// Waits until [ready], instead of guessing how long background work takes.
Future<void> until(bool Function() ready, {String? reason}) async {
  final limit = Stopwatch()..start();
  while (!ready()) {
    if (limit.elapsed > const Duration(seconds: 15)) {
      throw StateError('Timed out waiting: ${reason ?? 'condition'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// Windows refuses to delete a file until its last handle is released.
Future<void> deleteWhenReleased(Directory dir) async {
  for (var attempt = 0;; attempt++) {
    try {
      await dir.delete(recursive: true);
      return;
    } on FileSystemException {
      if (attempt == 100) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}

/// Closes the proxy. Its cache folder goes with it; on Windows that fails while
/// a cache read still holds a file open, which Android allows. Only that one
/// Windows error is ignored, and the caller removes the folder afterwards.
Future<void> disposeProxy(LocalRangeProxy proxy) async {
  try {
    await proxy.dispose();
  } on FileSystemException catch (e) {
    if (!Platform.isWindows || e.osError?.errorCode != 32) rethrow;
  }
}
