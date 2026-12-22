import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../playback/frozen_movie_sources.dart';
import '../playback/playback_controller.dart';
import '../playback/resource.dart';
import '../playback/source_health.dart';

/// Settings section: how each search source has done recently. Replaces the
/// editor for the old PanSou chain, which smart preparation no longer uses.
class SourceHealthPanel extends StatelessWidget {
  const SourceHealthPanel({super.key});

  static String label(String id) => id.startsWith('pansou:')
      ? 'PanSou ${id.substring(7)}'
      : FrozenMovieSources.extraLabel(id) ?? id;

  @override
  Widget build(BuildContext context) {
    final store = context.read<PlaybackController>().sourceHealth;
    return ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final known = {for (final h in store.sources) h.id: h};
          final ids = <String>{
            for (final s in FrozenMovieSources.specs) s.id,
          };
          final theme = Theme.of(context);
          final muted = theme.textTheme.bodySmall?.color;
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('搜索源健康', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text('最近 ${SourceHealthStore.window} 次搜索的结果，只在本机统计。',
                style: TextStyle(color: muted)),
            const SizedBox(height: 8),
            if (ids.isEmpty) Text(const PlaybackFailure('NO_SOURCE').message),
            for (final id in ids) _row(context, id, known[id]),
          ]);
        });
  }

  Widget _row(BuildContext context, String id, SourceHealth? h) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.color;
    String pct(double? v) => v == null ? '—' : '${(v * 100).round()}%';
    final status = h == null || h.attempts == 0
        ? ('暂无记录', muted)
        : h.down
            ? ('连续失败', theme.colorScheme.error)
            : (h.successRate ?? 0) >= 0.8
                ? ('正常', theme.colorScheme.primary)
                : ('不稳定', theme.colorScheme.tertiary);
    final median = h?.medianMs;
    return Focus(
        child: Builder(
            builder: (context) => Container(
                margin: const EdgeInsets.symmetric(vertical: 4),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: Colors.white.withOpacity(0.06),
                    border: Border.all(
                        color: Focus.of(context).hasFocus
                            ? theme.colorScheme.primary
                            : Colors.transparent,
                        width: 2)),
                child: Row(children: [
                  Expanded(flex: 3, child: Text(label(id))),
                  Expanded(
                      flex: 2,
                      child: Text(status.$1, style: TextStyle(color: status.$2))),
                  Expanded(
                      flex: 3,
                      child: Text(
                          '成功 ${pct(h?.successRate)} · ${median == null ? '—' : '${(median / 1000).toStringAsFixed(1)} 秒'}',
                          style: TextStyle(color: muted))),
                  Expanded(
                      flex: 3,
                      child: Text('有效链接 ${pct(h?.liveRate)}',
                          style: TextStyle(color: muted))),
                ]))));
  }
}
