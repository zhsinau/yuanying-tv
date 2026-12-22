import 'package:flutter/material.dart';
import '../models/content_item.dart';
import 'ui_style.dart';

/// Shared, bounded metadata presentation. Identity and fetching remain outside.
class DetailInformation extends StatelessWidget {
  final ContentItem media;
  final bool serial;
  final FocusNode? focusNode;
  final ScrollController scroll;
  final KeyEventResult Function(KeyEvent)? onKey;
  final Widget? status;
  const DetailInformation(
      {super.key,
      required this.media,
      required this.serial,
      required this.scroll,
      this.focusNode,
      this.onKey,
      this.status});
  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(media.title,
            maxLines: 2, overflow: TextOverflow.ellipsis, style: UiStyle.title),
        if (media.originalTitle.isNotEmpty &&
            media.originalTitle != media.title)
          Text(media.originalTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: UiStyle.metadata),
        if (status != null) status!,
        const SizedBox(height: 10),
        Text(
            [
              media.year,
              ...media.countries,
              media.genres.join(' / '),
              if (media.runtimeMinutes != null)
                '${media.runtimeMinutes} 分钟${serial ? '/集' : ''}'
            ].where((v) => v.isNotEmpty).join(' · '),
            maxLines: 2,
            style: UiStyle.metadata),
        if (media.nativeRating != null)
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                  '${media.nativeRating!.provider} ★ ${media.nativeRating!.value.toStringAsFixed(1)}',
                  style: UiStyle.rating)),
        if (media.directors.isNotEmpty)
          Text('导演：${media.directors.take(3).join('、')}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: UiStyle.metadata),
        if (media.cast.isNotEmpty)
          Text('主演：${media.cast.take(6).join('、')}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: UiStyle.metadata),
        const SizedBox(height: 8),
        Expanded(
            child: Focus(
                focusNode: focusNode,
                onKeyEvent: (_, e) => onKey?.call(e) ?? KeyEventResult.ignored,
                child: AnimatedBuilder(
                    animation: focusNode ?? scroll,
                    builder: (context, child) => Container(
                        foregroundDecoration: BoxDecoration(
                            border: Border.all(
                                color: focusNode?.hasFocus == true
                                    ? UiStyle.accent
                                    : Colors.transparent,
                                width: 2)),
                        child: child),
                    child: Scrollbar(
                        controller: scroll,
                        child: SingleChildScrollView(
                            controller: scroll,
                            child: Text(
                                media.overview.isEmpty
                                    ? '暂无简介'
                                    : media.overview,
                                style: UiStyle.body))))))
      ]);
}
