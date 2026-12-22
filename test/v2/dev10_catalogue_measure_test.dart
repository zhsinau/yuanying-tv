import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/variety_catalogue.dart';

void main() {
  test(
      'measure finite programme grouping with and without per-build parse reuse; identities unchanged',
      () {
    final results = <Map<String, Object>>[];
    for (final n in [84, 300, 1000]) {
      final rows = [
        for (var i = 0; i < n; i++)
          '节目 第${i ~/ 3 + 1}期${i % 3 == 0 ? '' : '上'} ${20260901 + i ~/ 3}.mkv#$i'
      ];
      List<String>? baseline;
      for (final cached in [false, true]) {
        final times = <int>[];
        var calls = 0;
        for (var run = 0; run < 6; run++) {
          final clock = Stopwatch()..start(), memo = <String, VarietyEpisode>{};
          VarietyEpisode episode(String k) {
            calls++;
            return cached
                ? memo.putIfAbsent(k, () => VarietyEpisode.parse(k))
                : VarietyEpisode.parse(k);
          }

          final groups = VarietyEpisode.groups(rows, episode);
          VarietyEpisode grouped(String g) => episode(
              groups[g]!.where((k) => episode(k).key == g).firstOrNull ??
                  groups[g]!.first);
          final visible =
              VarietyEpisode.visible(groups.keys, grouped, more: true);
          clock.stop();
          if (run > 0) times.add(clock.elapsedMicroseconds);
          baseline ??= visible;
          expect(visible, baseline);
        }
        times.sort();
        results.add({
          'raw': n,
          'cached': cached,
          'medianUs': times[times.length ~/ 2],
          'parseRequests': calls,
          'rssBytes': ProcessInfo.currentRss
        });
      }
    }
    print('DEV10_CATALOGUE_MEASURE ' + jsonEncode(results));
  });
}
