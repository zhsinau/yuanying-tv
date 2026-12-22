import 'dart:math' as math;

/// UI estimate only. No backend event or completion is synthesized.
class PreparationProgress {
  static int discoveryEstimate(Duration elapsed) =>
      (elapsed.inMilliseconds * 95 ~/ 180000).clamp(0, 95);

  static int estimate(DateTime? start,DateTime now,{required bool ready}) {
    if(ready)return 100;
    if(start==null)return 0;
    final elapsed=now.difference(start).inMilliseconds.clamp(0,86400000);
    return (95*(1-math.exp(-3*elapsed/180000))).floor().clamp(0,95);
  }
}
