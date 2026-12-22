import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../providers/poster_cache.dart';

/// Decodes a cached poster once, at the size it is shown, and keeps the
/// decoded image in Flutter's image cache under its address. Scrolling back to
/// a poster then reuses the pixels instead of reading and decoding it again.
@immutable
class PosterProvider extends ImageProvider<PosterProvider> {
  final Uri uri;
  final int width;
  const PosterProvider(this.uri, this.width);

  @override
  Future<PosterProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
          PosterProvider key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load(decode),
          informationCollector: () => [DiagnosticsProperty('Poster', uri)]);

  Future<ImageInfo> _load(ImageDecoderCallback decode) async {
    try {
      final bytes = await PosterCache.instance.load(uri);
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final codec = await decode(buffer,
          getTargetSize: (w, h) => w <= width
              ? ui.TargetImageSize(width: w, height: h)
              : ui.TargetImageSize(width: width));
      final frame = await codec.getNextFrame();
      codec.dispose();
      return ImageInfo(image: frame.image);
    } catch (_) {
      // A cached file that does not decode is dropped so the next try downloads it.
      await PosterCache.instance.invalidate(uri);
      rethrow;
    }
  }

  /// Rounds a layout width up, so nearby card sizes share one decoded copy.
  static int widthFor(double logical, double ratio, int cap) {
    if (!logical.isFinite || logical <= 0) return cap;
    final pixels = (logical * ratio / 60).ceil() * 60;
    return pixels.clamp(60, cap);
  }

  @override
  bool operator ==(Object other) =>
      other is PosterProvider && other.uri == uri && other.width == width;
  @override
  int get hashCode => Object.hash(uri, width);
  @override
  String toString() => 'PosterProvider($uri, $width)';
}
