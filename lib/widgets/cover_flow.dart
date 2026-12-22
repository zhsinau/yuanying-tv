import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'content_layout.dart';

abstract final class CoverFlowStyle {
  static const sideScale = .73, rotation = .64, stride = .98, depthStride = .62;
  static const brightness = .74, perspective = .0011;
}

/// A centre-locked perspective projection with a straight horizontal path. Content widgets remain keyed and
/// cached; only their paint transforms change during the animation.
class CoverFlow extends StatelessWidget {
  final Animation<double> position;
  final List<Widget> cards;
  final double aspectRatio;
  final bool balanceMoviePoster;
  final double overscan;
  const CoverFlow(
      {super.key,
      required this.position,
      required this.cards,
      this.balanceMoviePoster = false,
      this.overscan = ContentGeometry.homeOverscan,
      required this.aspectRatio});

  static double distance(int index, double position, int length) =>
      (index - position + length / 2) % length - length / 2;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        if (cards.isEmpty || box.maxWidth < 100 || box.maxHeight < 80) {
          return const SizedBox.shrink();
        }
        final viewport = MediaQuery.sizeOf(context);
        final available = Size(box.maxWidth, box.maxHeight);
        final art = balanceMoviePoster && aspectRatio < 1
            ? ContentGeometry.moviePoster(viewport, available, overscan: overscan)
            : null;
        final height = art?.height ?? ContentGeometry.posterHeight(viewport, available);
        final width = height * aspectRatio;
        final stride = width * (aspectRatio > 1 ? .86 : CoverFlowStyle.stride);
        return ClipRect(
            child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) => const LinearGradient(
            colors: [
              Colors.transparent,
              Colors.white,
              Colors.white,
              Colors.transparent
            ],
            stops: [0, .20, .80, 1],
          ).createShader(rect),
          child: AnimatedBuilder(
              animation: position,
              builder: (context, _) {
                // Short feeds need visual repeats as well as circular input.
                // Otherwise two cards still leave one side of the centre empty.
                final repeats =
                    (box.maxWidth / (2 * stride * cards.length)).ceil();
                final ordered = [
                  for (var lap = -repeats; lap <= repeats; lap++)
                    for (var i = 0; i < cards.length; i++)
                      (
                        i,
                        lap,
                        distance(i, position.value, cards.length) +
                            lap * cards.length
                      )
                ]..sort((a, b) => b.$3.abs().compareTo(a.$3.abs()));
                return Stack(
                    alignment: Alignment.center,
                    clipBehavior: Clip.none,
                    children: [
                      const Positioned.fill(child:DecoratedBox(decoration:BoxDecoration(gradient:RadialGradient(center:Alignment(0,.35),radius:.75,colors:[Color(0x284D3C79),Color(0x00302040)])))),
                      for (final slot in ordered)
                        if (slot.$3.abs() * stride < box.maxWidth / 2 + width)
                          Positioned(
                            key: ValueKey('cover-slot-${slot.$1}-${slot.$2}'),
                            left: (box.maxWidth - width) / 2,
                            top: art?.top ?? (box.maxHeight - height - 34) / 2 +
                                ContentGeometry.centerOffset,
                            width: width,
                            height: height + 34,
                            child: _project(cards[slot.$1], slot.$3, width,
                                stride, box.maxWidth),
                          ),
                    ]);
              }),
        ));
      });

  Widget _project(
      Widget card, double d, double width, double stride, double viewport) {
    final depth = d.abs();
    final x = d.sign *
        (depth <= 1
            ? depth * stride
            : stride + (depth - 1) * width * CoverFlowStyle.depthStride);
    final visibility =
        (1 - (x.abs() - viewport * .28) / (viewport * .35 + width / 2))
            .clamp(0.0, 1.0);
    final scale =
        math.pow(CoverFlowStyle.sideScale, depth.clamp(0.0, 3.0)).toDouble();
    final matrix = Matrix4.identity()
      ..setEntry(3, 2, CoverFlowStyle.perspective)
      ..translate(x, 0.0, -20.0 * depth.clamp(0.0, 5.0))
      ..rotateY(d.sign * CoverFlowStyle.rotation * depth.clamp(0.0, 1.0))
      ..scale(scale, scale);
    return IgnorePointer(
        ignoring: visibility < .1,
        child: Opacity(
            opacity: visibility *
                math.pow(CoverFlowStyle.brightness, depth).toDouble(),
            child: Transform(
                // Pivot at the poster bottom, excluding its 34px caption strip.
                alignment: Alignment(0, 1 - 68 / (width / aspectRatio + 34)),
                transform: matrix,
                child: RepaintBoundary(child: card))));
  }
}

/// Style B home shelf: a flat row of posters that scrolls with focus.
/// Replaces the perspective [CoverFlow] (cheaper to paint: no ShaderMask,
/// no 3D transforms). [position] is the focused index, animated.
class PosterShelf extends StatelessWidget {
  final Animation<double> position;
  final List<Widget> cards;
  final double aspectRatio;
  final int center;
  final bool focused;
  static const caption = 34.0, gap = 14.0;
  const PosterShelf(
      {super.key,
      required this.position,
      required this.cards,
      required this.aspectRatio,
      required this.center,
      required this.focused});

  /// Posters across the row: six portrait or three wide cards.
  static int columns(double aspectRatio) => aspectRatio < 1 ? 6 : 3;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        if (cards.isEmpty || box.maxWidth < 100 || box.maxHeight < 60) {
          return const SizedBox.shrink();
        }
        // Room for the focus lift and caption.
        final room = box.maxHeight - caption - 14;
        // A tall area (channel pages) gets five larger posters, not six.
        final k = aspectRatio < 1 && room > 300 ? 5 : columns(aspectRatio);
        var width = (box.maxWidth - gap * (k - 1)) / k;
        var height = width / aspectRatio;
        if (height > room) {
          height = room;
          width = height * aspectRatio;
        }
        final stride = width + gap;
        final visible = math.max(1, ((box.maxWidth + gap) / stride).floor());
        final last = math.max(0, cards.length - visible).toDouble();
        final top = math.max(4.0, (box.maxHeight - height - caption) / 2 - 10);
        return ClipRect(
            clipBehavior: Clip.hardEdge,
            child: AnimatedBuilder(
                animation: position,
                builder: (context, _) {
                  // Keep one card of look-ahead on the right while moving.
                  final first =
                      (position.value - (visible - 2)).clamp(0.0, last);
                  // The key handler only animates [position]; read the
                  // focused card from it rather than a value from build time.
                  final current = position.value.round();
                  return Stack(clipBehavior: Clip.none, children: [
                    for (var i = 0; i < cards.length; i++)
                      if ((i - first) * stride > -stride &&
                          (i - first) * stride < box.maxWidth + stride)
                        Positioned(
                            key: ValueKey('shelf-slot-$i'),
                            left: (i - first) * stride,
                            top: top,
                            width: width,
                            height: height + caption,
                            child: AnimatedScale(
                                scale: focused && i == current ? 1.03 : 1,
                                duration: const Duration(milliseconds: 90),
                                alignment: Alignment.topCenter,
                                child: RepaintBoundary(child: cards[i]))),
                  ]);
                }));
      });
}
