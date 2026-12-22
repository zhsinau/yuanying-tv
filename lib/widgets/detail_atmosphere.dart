import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../models/content_item.dart';
import '../providers/poster_cache.dart';
import 'ui_style.dart';

/// Image-only blur: never samples the navigation behind the opaque route.
class DetailAtmosphere extends StatefulWidget {
  final ContentItem? media;
  final Future<Uint8List> Function(Uri)? load;
  final bool home;
  const DetailAtmosphere({super.key, this.media, this.load, this.home = false});
  @override
  State<DetailAtmosphere> createState() => _DetailAtmosphereState();
}

class _DetailAtmosphereState extends State<DetailAtmosphere> {
  Uint8List? _bytes;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(DetailAtmosphere old) {
    super.didUpdateWidget(old);
    if (old.media?.backdrop != widget.media?.backdrop ||
        old.media?.poster != widget.media?.poster) _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    _bytes = null;
    final media = widget.media;
    final loader = widget.load ?? PosterCache.instance.load;
    for (final uri
        in <Uri?>[media?.backdrop, media?.poster].whereType<Uri>().toSet()) {
      try {
        final bytes = await loader(uri);
        // Decode validation also permits poster fallback for corrupt backdrops.
        final codec = await ui.instantiateImageCodec(bytes,
            targetWidth: 1280, allowUpscaling: false);
        final frame = await codec.getNextFrame();
        frame.image.dispose();
        codec.dispose();
        if (!mounted || generation != _generation) return;
        setState(() => _bytes = bytes);
        return;
      } catch (_) {/* A missing image never changes the detail actions. */}
    }
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
      child: ColoredBox(
          color: UiStyle.background,
          child: Stack(fit: StackFit.expand, children: [
            AnimatedSwitcher(
                duration: const Duration(milliseconds: 280),
                child: _bytes == null
                    ? const SizedBox()
                    : RepaintBoundary(
                        key: ValueKey(_bytes),
                        child: ClipRect(
                            child: Transform.scale(
                                scale: 1.08,
                                child: ImageFiltered(
                                    imageFilter: ui.ImageFilter.blur(
                                        sigmaX: widget.home ? 14 : 9,
                                        sigmaY: widget.home ? 14 : 9),
                                    child: Image.memory(_bytes!,
                                        width: double.infinity,
                                        height: double.infinity,
                                        cacheWidth: 1280,
                                        fit: BoxFit.cover,
                                        filterQuality: FilterQuality.low,
                                        excludeFromSemantics: true)))))),
            ColoredBox(color: Color(widget.home ? 0xB012151C : 0x9012151C)),
            DecoratedBox(
                decoration: BoxDecoration(
                    gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                  Color(widget.home ? 0x5012151C : 0x3012151C),
                  Color(widget.home ? 0xA012151C : 0x8012151C),
                  Color(widget.home ? 0xE812151C : 0xD012151C)
                ]))),
          ])));
}
