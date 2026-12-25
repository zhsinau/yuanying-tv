import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Per-device picture preference. `auto` keeps the established order
/// (Dolby Vision > HDR > 4K, larger first). The 1080p modes are for screens
/// that show 1080p at most, such as a portable monitor:
/// - fhdHigh prefers high-bitrate 1080p (8 Mbps and up, about 2.7 GB per
///   45 minutes) and falls back to 4K only when no good 1080p exists.
/// - fhdSaver prefers 1080p around 2.5 to 5 Mbps (about 0.8 to 1.7 GB per
///   45 minutes) to spare mobile data, still far above heavily compressed
///   500 MB episodes.
/// Dolby Vision is a fallback in both 1080p modes: some DV files show wrong
/// colours on a screen or box without DV.
enum QualityMode { auto, fhdHigh, fhdSaver }

class QualityPreference {
  static const storageKey = 'quality-preference-v1';
  static QualityMode mode = QualityMode.auto;
  static bool get fhd => mode != QualityMode.auto;

  static const dolbyVisionKey = 'device-dolby-vision-v1';
  /// Whether this device can decode pure Dolby Vision (profile 5). Without it
  /// such a file shows nothing at all, so every other copy goes before it.
  static bool dolbyVision = true;
  /// Asks the device once per start; the last answer serves until then.
  static Future<void> readDevice(SharedPreferences prefs) async {
    try {
      final answer = await const MethodChannel('ltv/playback').invokeMethod('dolbyVision');
      if (answer is! bool) return;
      dolbyVision = answer;
      if (prefs.getBool(dolbyVisionKey) != answer) await prefs.setBool(dolbyVisionKey, answer);
    } catch (_) {/* Unknown: the established order stays. */}
  }

  static QualityMode parse(String? value) =>
      QualityMode.values.where((m) => m.name == value).firstOrNull ??
      QualityMode.auto;
  static Future<void> load(SharedPreferences prefs) async {
    mode = parse(prefs.getString(storageKey));
    dolbyVision = prefs.getBool(dolbyVisionKey) ?? true;
  }
  static Future<void> save(SharedPreferences prefs, QualityMode value) async {
    mode = value;
    await prefs.setString(storageKey, value.name);
  }

  static const label = {
    QualityMode.auto: '自动（最高画质：杜比视界 > HDR > 4K）',
    QualityMode.fhdHigh: '1080p 高画质（约 2.5 GB 以上 / 45 分钟）',
    QualityMode.fhdSaver: '1080p 省流（约 1 到 1.5 GB / 45 分钟）',
  };

  /// The best fit scores 6; equal for every file in auto mode, so the
  /// established order decides, except for a file this device cannot show
  /// ([dvOnly]: Dolby Vision with nothing else to fall back on). [height] is 2160, 1080, 720 or 0 (unknown);
  /// [mbps] is the measured average, 0 when unknown.
  static int fit({required int height, required double mbps, required bool dv, bool dvOnly = false}) {
    if (dvOnly && !dolbyVision) return -1;
    if (!fhd) return 0;
    if (height == 0) return 3;
    if (height < 1080) return 0;
    final high = mode == QualityMode.fhdHigh;
    // 4K or DV: a fallback. With high quality a heavily compressed 1080p
    // ranks below it; to spare data it ranks above it.
    if (height > 1080 || dv) return high ? 2 : 1;
    if (mbps <= 0) return 4;
    if (high) return mbps >= 8 ? 6 : mbps >= 4 ? 5 : 1;
    return mbps >= 2.5 && mbps <= 5
        ? 6
        : mbps > 5 && mbps <= 8
            ? 5
            : mbps > 8
                ? 4
                : 2;
  }

  static bool best({required int height, required double mbps, required bool dv}) =>
      fit(height: height, mbps: mbps, dv: dv) == 6;
}
