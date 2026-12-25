import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'final_resolver_test.dart' as f;
import 'smart_prepare_integration_test.dart' as base;
import 'variety_dead_source_fallback_test.dart' as v;

/// Four episodes per share. Shares named in [twins] hold the same files.
class Api extends v.SeriesApi {
  final twins = <String>{};
  int _size(String share, int i) =>
      6000000000 + (twins.contains(share) ? 98 : share.codeUnitAt(0)) * 10000000 + i * 3000000;
  @override
  int sizeOf(String source) => _size(source[source.length - 1], int.parse(RegExp(r'episode(\d)').firstMatch(source)![1]!));
  @override
  Future<SerialDirectoryListing> listSerialDirectory(ShareCandidate share, String parent, String path, Cancellation t,
          {int maxPages = 4}) async =>
      SerialDirectoryListing([
        for (var i = 1; i <= 4; i++)
          ShareFile(share: share, id: 'episode$i${share.shareId}', parentId: parent,
              name: 'S01E0$i.mkv', size: _size(share.shareId, i), duration: 3000, path: '$path/S01E0$i.mkv'),
      ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const problem = 'ContentCompAlgo 0 not supported';
  Future<(SmartPreparationService, Api, f.Memory)> start(List<String> shares, {Set<String> twins = const {}}) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(), memory = f.Memory(), api = Api()..twins.addAll(twins);
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {'rootFid': 'root', 'jobs': {}});
    final controller = base.Controller(prefs, MovieWatchStateStore(prefs), api, memory, source: v.SeriesShares(shares));
    final smart = SmartPreparationService(controller, v.series, EpisodeBindingStore(prefs))..attachView(Object());
    await smart.discover();
    return (smart, api, memory);
  }
  String shareOf(SmartPreparationService s, String slot) => s.choices[slot]!.selected.source.split(':').first;
  String inputShare(SmartPreparationService s, String slot) => s.files[s.plan!.inputs[slot]!]!.share.shareId;

  test('two episodes with the same problem: the others leave that source, its files stay listed', () async {
    final (smart, _, _) = await start(['a', 'b']);
    final bad = shareOf(smart, '1:1');
    await smart.prepare(slot: '1:1');
    expect(await smart.recoverGone('1:1', broken: true, format: problem), isTrue);
    // One alone may be a single bad file.
    expect(shareOf(smart, '1:3'), bad);
    await smart.prepare(slot: '1:2');
    expect(inputShare(smart, '1:2'), bad);
    expect(await smart.recoverGone('1:2', broken: true, format: problem), isTrue);
    expect(inputShare(smart, '1:2'), isNot(bad));
    for (final slot in ['1:3', '1:4']) {
      expect(shareOf(smart, slot), isNot(bad));
      expect(smart.choices[slot]!.backups.map((c) => c.source.split(':').first), [bad]);
    }
    await smart.prepare(slot: '1:3');
    expect(inputShare(smart, '1:3'), isNot(bad));
    // A new search keeps it, and so does the stored plan.
    await smart.discover();
    expect(shareOf(smart, '1:4'), isNot(bad));
    expect(SmartPreparationPlan.fromJson(smart.plan!.toJson()).unplayableSources, smart.plan!.unplayableSources);
  });

  test('damaged files, and problems of different kinds, say nothing about the source', () async {
    final (smart, _, _) = await start(['a', 'b']);
    final bad = shareOf(smart, '1:1');
    await smart.prepare(slot: '1:1');
    await smart.recoverGone('1:1', broken: true);
    await smart.prepare(slot: '1:2');
    await smart.recoverGone('1:2', broken: true, format: problem);
    await smart.prepare(slot: '1:3');
    await smart.recoverGone('1:3', broken: true, format: 'decoder');
    expect(shareOf(smart, '1:4'), bad);
    expect(smart.plan!.unplayableSources, isEmpty);
  });

  test('an episode of the source that plays clears what was held against it', () async {
    final (smart, _, _) = await start(['a', 'b']);
    final bad = shareOf(smart, '1:1');
    await smart.prepare(slot: '1:1');
    await smart.recoverGone('1:1', broken: true, format: problem);
    await smart.prepare(slot: '1:2');
    final playing = smart.selectedMedia['1:2']!.identity.id;
    await smart.onWatch('s', smart.plan!.revision, 20000, file: playing);
    expect(smart.plan!.formatFailures, isNotEmpty);
    await smart.onWatch('s', smart.plan!.revision, 61000, file: playing);
    expect(smart.plan!.formatFailures, isEmpty);
    await smart.prepare(slot: '1:3');
    await smart.recoverGone('1:3', broken: true, format: problem);
    expect(shareOf(smart, '1:4'), bad);
  });

  test('an episode already prepared from that source moves on; the old copy stays when that fails', () async {
    final (smart, api, _) = await start(['a', 'b']);
    final bad = shareOf(smart, '1:1'), good = bad == 'a' ? 'b' : 'a';
    for (final slot in ['1:4', '1:3', '1:2', '1:1']) await smart.prepare(slot: slot);
    expect(smart.leavesFormat('1:3'), isFalse);
    await smart.recoverGone('1:1', broken: true, format: problem);
    await smart.recoverGone('1:2', broken: true, format: problem);
    expect(smart.leavesFormat('1:2'), isFalse);
    expect(smart.leavesFormat('1:3'), isTrue);
    expect(await smart.leaveFormat('1:3'), isTrue);
    expect(inputShare(smart, '1:3'), good);
    expect(smart.leavesFormat('1:3'), isFalse);
    final old = smart.selectedMedia['1:4']!.identity.id;
    api.dead.add(good);
    expect(await smart.leaveFormat('1:4'), isFalse);
    expect(smart.selectedMedia['1:4']!.identity.id, old);
    expect(inputShare(smart, '1:4'), bad);
    // It is not tried again on every press.
    expect(smart.leavesFormat('1:4'), isFalse);
  });

  test('after five minutes the prepared episodes ahead move in the background, the ones behind stay', () async {
    final (smart, _, _) = await start(['a', 'b']);
    final bad = shareOf(smart, '1:1');
    for (final slot in ['1:1', '1:4', '1:3', '1:2']) await smart.prepare(slot: slot);
    await smart.recoverGone('1:2', broken: true, format: problem);
    await smart.recoverGone('1:3', broken: true, format: problem);
    await smart.onWatch('s', smart.plan!.revision, 310000, file: smart.selectedMedia['1:3']!.identity.id);
    for (var i = 0; i < 100 && inputShare(smart, '1:4') == bad; i++) await Future<void>.delayed(const Duration(milliseconds: 20));
    await smart.batch?.completion;
    expect(inputShare(smart, '1:4'), isNot(bad));
    expect(inputShare(smart, '1:1'), bad);
    expect(inputShare(smart, '1:2'), isNot(bad));
  });

  test('the same file in another share is passed over too; with nothing else left the order stays', () async {
    final (smart, _, _) = await start(['a', 'b', 'c'], twins: {'b', 'c'});
    final bad = shareOf(smart, '1:1');
    expect(bad, isNot('a'));
    for (final slot in ['1:1', '1:2']) {
      await smart.prepare(slot: slot);
      expect(await smart.recoverGone(slot, broken: true, format: problem), isTrue);
      expect(inputShare(smart, slot), 'a');
    }
    expect(shareOf(smart, '1:3'), 'a');

    final (only, _, _) = await start(['b', 'c'], twins: {'b', 'c'});
    final first = shareOf(only, '1:3');
    for (final slot in ['1:1', '1:2']) {
      await only.prepare(slot: slot);
      expect(await only.recoverGone(slot, broken: true, format: problem), isFalse);
    }
    expect(shareOf(only, '1:3'), first);
    expect(only.leavesFormat('1:3'), isFalse);
  });
}
