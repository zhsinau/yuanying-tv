import 'package:flutter/material.dart';
import 'ui_style.dart';
import '../models/content_item.dart';
import 'detail_atmosphere.dart';

abstract final class DetailVisibility {
  static final count = ValueNotifier<int>(0);
}

/// Opaque route surface; underlying navigation cannot leak through its edges.
class DetailPanel extends StatelessWidget {
  final Widget poster, secondary, information, actions;
  final bool serial;
  final ContentItem? backgroundMedia;
  const DetailPanel(
      {super.key,
      this.backgroundMedia,
      required this.poster,
      required this.secondary,
      required this.information,
      required this.actions,
      required this.serial});
  @override
  Widget build(BuildContext context) => Dialog.fullscreen(
      backgroundColor: UiStyle.background,
      child: Stack(fit: StackFit.expand, children: [
        DetailAtmosphere(media: backgroundMedia),
        DecoratedBox(
          decoration: const BoxDecoration(
              gradient: RadialGradient(
                  center: Alignment(-.65, -.2),
                  radius: 1.2,
                  colors: [Color(0x301C212B), Color(0x2012151C)])),
          child: SafeArea(child: LayoutBuilder(builder: (context, box) {
            final padding = box.maxWidth * .075,
                posterWidth = (box.maxWidth * .235).clamp(150.0, 310.0);
            return Padding(
                padding: EdgeInsets.fromLTRB(
                    padding, box.maxHeight * .12, padding, box.maxHeight * .10 + (serial ? 0 : 8)),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                          width: posterWidth,
                          child: Column(children: [
                            Expanded(
                                child: Align(
                                    alignment: Alignment.topCenter,
                                    child: AspectRatio(
                                        aspectRatio: 2 / 3, child: poster))),
                            const SizedBox(height: 16),
                            secondary
                          ])),
                      const SizedBox(width: 30),
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                            if (serial) ...[
                              Expanded(flex: 5, child: information),
                              const SizedBox(height: 14),
                              Expanded(flex: 4, child: actions)
                            ] else ...[
                              Expanded(child: information),
                              const SizedBox(height: 32),
                              actions,
                              const SizedBox(height: 8)
                            ]
                          ]))
                    ]));
          }))),
      ]));
}
