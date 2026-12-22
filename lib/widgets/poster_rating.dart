import 'package:flutter/material.dart';
import '../models/content_item.dart';

/// Overlay stays inside the artwork's transforms and does not take focus/space.
class RatedPoster extends StatelessWidget {
  final ContentItem item;
  final Widget child;
  const RatedPoster({super.key, required this.item, required this.child});
  @override
  Widget build(BuildContext context) {
    final rating = item.nativeRating;
    if (rating == null) return child;
    return Stack(fit: StackFit.expand, children: [
      child,
      Positioned(
          top: 5,
          right: 5,
          child: IgnorePointer(
              child: DecoratedBox(
            decoration: BoxDecoration(
                color: const Color(0xB30C1118),
                borderRadius: BorderRadius.circular(5)),
            child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Text.rich(
                    TextSpan(children: [
                      // Gold star = the rating token used on detail pages.
                      const TextSpan(
                          text: '★ ',
                          style: TextStyle(color: Color(0xFFD9BC74))),
                      TextSpan(text: rating.value.toStringAsFixed(1)),
                    ]),
                    maxLines: 1,
                    style: const TextStyle(
                        fontSize: 9,
                        height: 1,
                        color: Colors.white70,
                        fontWeight: FontWeight.w500))),
          ))),
    ]);
  }
}
