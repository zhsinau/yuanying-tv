import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_probe_gate.dart';
import 'package:flauncher/playback/mixed_in_source.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'dev9_upgrade_integration_test.dart' as upgrade;
import 'final_resolver_test.dart' as f;
import 'smart_prepare_integration_test.dart' as base;

SmartCandidate copy(String source, int episode, int seconds, {int bytes = 4000000000, String label = '某剧 4K HDR'}) =>
    SmartCandidate(source: source, file: '$source/$episode', slot: '1:$episode', label: label,
        bytes: bytes, width: 3840, seconds: seconds, state: EvidenceState.verified);
List<SmartCandidate> folder(String source, List<int> lengths) =>
    [for (final (i, s) in lengths.indexed) if (s > 0) copy(source, i + 1, s)];

// Lengths as they were found on 26 Dec 2026: five episodes were out, and one
// share under the same title held fifteen episodes of another show.
const real = [2301, 2046, 2034, 2374, 2374];
const other = [2033, 2322, 2073, 2186, 2103, 2093, 1932, 2183, 2261, 2104, 2174, 2211, 2199, 2168, 2163];

/// The rule written plainly; far too slow for the app.
Map<String, bool> slowly(Iterable<SmartCandidate> input) {
  const same = 5, apart = 60;
  final bySlot = <String, List<SmartCandidate>>{}, bySource = <String, Map<String, SmartCandidate>>{};
  final seen = <String>{};
  for (final c in input) {
    if (c.seconds < 300 || !seen.add('${c.source}:${c.file}:${c.slot}')) continue;
    bySlot.putIfAbsent(c.slot, () => []).add(c);
    bySource.putIfAbsent(c.source, () => {}).putIfAbsent(c.slot, () => c);
  }
  String share(SmartCandidate c) => c.source.split(':').first;
  final out = <String, bool>{};
  for (final entry in bySource.entries) {
    final own = entry.key.split(':').first;
    final differences = <int>[], ratios = <double>[];
    for (final row in entry.value.entries) {
      final length = row.value.seconds, all = bySlot[row.key]!;
      Set<String> agreeing(int seconds) =>
          {for (final c in all) if ((c.seconds - seconds).abs() <= same) share(c)};
      var usual = 0;
      var support = const <String>{};
      for (final c in all) {
        if (share(c) == own) continue;
        final shares = agreeing(c.seconds)..remove(own);
        if (shares.length > support.length) { support = shares; usual = c.seconds; }
      }
      if (support.length < 2) continue;
      final rivals = all.where((c) => (c.seconds - usual).abs() > apart);
      if (rivals.any((c) => support.length < 2 * agreeing(c.seconds).length)) continue;
      differences.add(length - usual);
      ratios.add((length - usual).abs() / usual);
    }
    if (differences.length < 3) continue;
    final shift = ([...differences]..sort())[differences.length ~/ 2];
    bool most(Iterable<int> off) => off.length >= 3 && off.length * 3 >= differences.length * 2;
    final off = differences.where((d) => d.abs() > apart).toList();
    ratios.sort();
    out[entry.key] = most(off) && most(differences.where((d) => (d - shift).abs() > apart)) &&
        (off.any((d) => d > 0) && off.any((d) => d < 0) || ratios[ratios.length ~/ 2] >= .25);
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a folder with another show under this title is recognised by its episode lengths', () {
    final verdict = mixedInSources([
      ...folder('a:1', real), ...folder('b:1', real), ...folder('c:1', [0, 0, 2035, 0, 2491]),
      ...folder('x:1', other),
    ]);
    expect(verdict['x:1'], true);
    expect(verdict.values.where((v) => v).length, 1);
  });

  test('good folders stay', () {
    bool dropped(List<SmartCandidate> rows, String source) => mixedInSources(rows)[source] == true;
    final good = [...folder('a:1', real), ...folder('b:1', real)];
    // Without opening and advertisements, or with a little more.
    expect(dropped([...good, ...folder('x:1', [for (final s in real) s - 95])], 'x:1'), false);
    // The uncut version: longer every time, by a different amount.
    expect(dropped([...good, ...folder('x:1', [2700, 2150, 2410, 2500, 2800])], 'x:1'), false);
    // One odd episode.
    expect(dropped([...good, ...folder('x:1', [2301, 2046, 2034, 2374, 1500])], 'x:1'), false);
    // A fixed difference with one odd episode among them.
    expect(dropped([...good, ...folder('x:1', [2225, 1970, 1958, 2298, 2500])], 'x:1'), false);
    // Two episodes in common prove nothing.
    expect(dropped([...good, ...folder('x:1', [2033, 2322])], 'x:1'), false);
    // Only one share to compare with, or two against two: nobody can tell.
    expect(dropped([...folder('a:1', real), ...folder('x:1', other)], 'x:1'), false);
    final tie = mixedInSources([...good, ...folder('x:1', other), ...folder('y:1', other)]);
    expect(tie.values, isNot(contains(true)));
    // Two folders of one share are one voice.
    expect(dropped([...folder('a:1', real), ...folder('a:2', real), ...folder('x:1', other)], 'x:1'), false);
    // Unknown lengths, as with ZIP files.
    expect(dropped([...good, ...folder('x:1', [0, 0, 0, 0, 0])], 'x:1'), false);
  });

  test('the quick way gives the same verdicts as comparing every file with every other', () {
    final random = Random(7);
    var foreign = 0;
    for (var round = 0; round < 300; round++) {
      final shares = 2 + random.nextInt(9), episodes = 3 + random.nextInt(8);
      final shows = [for (var k = 0; k < 3; k++) [for (var e = 0; e < episodes; e++) 1800 + random.nextInt(900)]];
      final rows = <SmartCandidate>[];
      for (var s = 0; s < shares; s++) {
        for (var d = 0; d <= random.nextInt(2); d++) {
          final show = shows[random.nextInt(10) < 7 ? 0 : 1 + random.nextInt(2)];
          final shift = random.nextInt(4) == 0 ? random.nextInt(200) - 100 : 0;
          rows.addAll(folder('s$s:$d', [for (final l in show) random.nextInt(8) == 0 ? 0 : l + shift + random.nextInt(4)]));
        }
      }
      final expected = slowly(rows);
      expect(mixedInSources(rows), expected);
      foreign += expected.values.where((v) => v).length;
    }
    expect(foreign, greaterThan(50));
  });

  test('hundreds of folders do not hold up the screen', () {
    final rows = [for (var s = 0; s < 400; s++) ...folder('s$s:d', [for (var e = 0; e < 40; e++) 2000 + e * 37 % 300 + s % 90])];
    final watch = Stopwatch()..start();
    mixedInSources(rows);
    // Comparing every file with every other took minutes here.
    expect(watch.elapsedMilliseconds, lessThan(1500));
  });

  test('a folder far ahead of what is out is another show; a little ahead or supported is not', () {
    List<SmartCandidate> range(String source, int from, int to, {int seconds = 0}) =>
        [for (var i = from; i <= to; i++) copy(source, i, seconds)];
    bool? verdict(List<SmartCandidate> rows, String source, {int? aired = 7}) =>
        foreignSeriesSources(rows, aired: aired)[source];
    final out = [for (final s in ['a:1', 'b:1', 'c:1']) ...range(s, 1, 7)];
    // Found on 26 Dec 2026: two later episodes of another show, none in common.
    expect(verdict([...out, ...range('x:1', 27, 28)], 'x:1'), true);
    // Just started.
    expect(verdict([for (final s in ['a:1', 'b:1', 'c:1']) ...range(s, 1, 1), ...range('x:1', 1, 6)], 'x:1', aired: 1), true);
    expect(verdict([...out, ...range('x:1', 1, 9)], 'x:1'), false);
    // Douban is behind: other shares have them too.
    expect(verdict([...out, for (final s in ['x:1', 'y:1', 'z:1']) ...range(s, 1, 20)], 'x:1'), false);
    // Early, and its lengths are this show's.
    expect(verdict([for (final s in ['a:1', 'b:1', 'c:1']) ...folder(s, real), ...folder('x:1', real), ...range('x:1', 6, 12)], 'x:1', aired: 5), false);
    // No count, or too few shares: nothing is said.
    expect(verdict([...out, ...range('x:1', 27, 28)], 'x:1', aired: null), isNull);
    expect(verdict([...range('a:1', 1, 7), ...range('b:1', 1, 7), ...range('x:1', 27, 28)], 'x:1'), isNull);
  });

  test('the count comes from this Douban entry only, while it is airing', () {
    int? aired(String info, {String subject = '1', String id = 'douban:1'}) => doubanAired(ContentItem.fromJson({
        ...base.work.toJson(), 'contentId': id, 'providerIds': {'douban': '1'},
        'popularity': {'episodesInfo': info, 'episodesInfoSubject': subject}}));
    expect(aired('更新至5集'), 5);
    expect(aired('24集全'), isNull);
    expect(aired(''), isNull);
    expect(aired('更新至5集', subject: '2'), isNull);
    expect(aired('更新至5集', id: 'tmdb:tv:9'), isNull);
  });

  for (final pinned in [false, true]) {
    test('episodes already prepared from another show are taken back; pinned=$pinned', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance(), memory = f.Memory(), api = upgrade.UpgradeApi();
      await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {'rootFid': 'root', 'jobs': {}});
      final owner = upgrade.Owner(prefs, MovieWatchStateStore(prefs), api, memory), store = EpisodeBindingStore(prefs);
      final first = SmartPreparationService(owner, base.work, store);
      await first.prepare(slot: '1:26');
      await first.onWatch('watch', 1, 300000);
      await upgrade.settle(first);
      first.suspend();
      expect(store.load(base.work.key).single.preparedSlots.values.toSet(), {for (var i = 26; i <= 30; i++) '1:$i'});
      final entry = memory.data.entries.singleWhere((e) => e.key.startsWith('smart-prepare:v2:'));
      // The prepared folder turns out to run differently from two others that agree.
      final wrong = [2033, 2322, 2073, 2186, 2103], right = [2301, 2046, 2034, 2374];
      final rows = (entry.value['candidates'] as List).cast<Map>().toList();
      for (final row in [...rows, ...(entry.value['preparedCandidates'] as Map).values.cast<Map>()]) {
        row['seconds'] = wrong[int.parse('${row['slot']}'.split(':').last) - 26];
      }
      for (final s in ['good1:p', 'good2:p']) {
        for (final (i, seconds) in right.indexed) {
          rows.add({...rows.first, 'source': s, 'file': '$s/$i', 'slot': '1:${26 + i}', 'seconds': seconds});
        }
      }
      entry.value['candidates'] = rows;
      if (pinned) (entry.value['plan'] as Map)['manualChoices'] = {'1:30': (entry.value['plan']['inputs'] as Map)['1:30']};
      final restored = SmartPreparationService(owner, base.work, store)..suspend();
      try {
        await restored.restore();
        await Future<void>.delayed(Duration.zero);
        // 26-29 wait for a right copy; 30 exists only in the wrong folder.
        expect(restored.selectedMedia.keys, pinned ? ['1:30'] : isEmpty);
        expect({for (var i = 26; i < 30; i++) restored.choices['1:$i']!.selected.source.split(':').first}, everyElement(startsWith('good')));
        expect(restored.choices.containsKey('1:30'), pinned);
        final left = store.load(base.work.key).expand((b) => b.preparedSlots.values).toSet();
        expect(left, pinned ? {'1:30'} : isEmpty);
      } finally {
        restored.suspend();
        owner.dispose();
      }
    });
  }
}
