import 'package:flauncher/playback/serial_transfer_batch.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/smart_zip_cleanup.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/episodic_parser.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/playback/pansou.dart';

SmartCandidate c(int ep,
        {String source = 'main',
        int bytes = 6000000000,
        String label = '4K DV 高码',
        bool zip = false,
        String codec = 'hevc',
        int seconds = 3000}) =>
    SmartCandidate(
        source: source,
        file: '$source:$ep',
        slot: '1:$ep',
        label: label,
        bytes: bytes,
        codec: codec,
        seconds: seconds,
        zip: zip,
        state: EvidenceState.verified);

class ManySource implements SearchProvider {
  @override
  String get id => 'fixture';
  @override
  Future<List<SearchResource>> search(SearchQuery q,
          {Cancellation? cancellation}) async =>
      [
        for (var i = 0; i < 65; i++)
          SearchResource(
              title: '嫁金钗 4K',
              shareUrl: Uri.parse('https://pan.quark.cn/s/test$i'),
              providerId: id)
      ];
}

void main() {
  test('empty catalogue retries after the short discovery cooldown', () {
    final now = DateTime(2026);
    expect(SmartRefresh.due(now: now, checked: now.subtract(const Duration(minutes: 3)),
        missing: true), isTrue);
    expect(SmartRefresh.due(now: now, checked: now, missing: true), isFalse);
    expect(SmartRefresh.due(now: now, missing: true, running: true), isFalse);
  });

  test(
      'complete high-quality work requires actual count coverage, not title alone',
      () {
    final rows = SmartSelector.select(
        [for (var i = 1; i <= 3; i++) c(i, label: '全3集 4K DV 高码')]);
    expect(SmartSelector.completeSatisfied('tv', rows), true);
    expect(SmartSelector.completeSatisfied('tv', Map.of(rows)..remove('1:3')),
        false);
    expect(SmartSelector.completeSatisfied('variety', rows), false);
    expect(
        SmartSelector.completeSatisfied(
            'tv', SmartSelector.select([c(1, label: '全集 4K DV')])),
        false);
  });
  test('existing batch executor serializes different works at item boundaries',
      () async {
    var active = 0, peak = 0;
    final order = <String>[];
    ShareFile file(String id) => ShareFile(
        share: const ShareCandidate(shareId: 'fixture', name: 'fixture'),
        id: id,
        parentId: '0',
        name: '$id.zip',
        size: 10);
    Future<void> operation(ShareFile f, int _) async {
      active++;
      if (active > peak) peak = active;
      order.add(f.id);
      await Future<void>.delayed(const Duration(milliseconds: 1));
      active--;
    }

    final a = SerialTransferBatch(), b = SerialTransferBatch();
    await Future.wait([
      a.start([file('a1'), file('a2')], operation),
      b.start([file('b1')], operation)
    ]);
    expect(peak, 1);
    expect(order, ['a1', 'b1', 'a2']);
    expect(a.finished, 2);
    expect(b.finished, 1);
  });
  test(
      'real directory evidence: preserve high quality 1-22, provisional23, then upgrade only23',
      () {
    final raw = jsonDecode(
            File('test/v2/fixtures/smart_jiajinchai.json').readAsStringSync())
        as List;
    final candidates = <SmartCandidate>[];
    for (final row in raw) {
      final f = ShareFile(
          share: const ShareCandidate(shareId: 'fixture', name: '嫁金钗'),
          id: row['id'],
          parentId: row['parent'],
          name: row['name'],
          size: row['bytes']);
      final loc = EpisodicParser.parse(f,
          kind: 'tv',
          verifiedVideo: true,
          showConfirmed: true,
          confirmedSeason: 1,
          siblings: [
            for (final r in raw)
              ShareFile(
                  share: f.share,
                  id: r['id'],
                  parentId: r['parent'],
                  name: r['name'],
                  size: r['bytes'])
          ]);
      if (!loc.structured || loc.episodes.length != 1) continue;
      candidates.add(SmartCandidate(
          source: row['parent'],
          file: row['id'],
          slot: '1:${loc.episodes.single}',
          label: row['label'],
          width: row['width'],
          bytes: row['bytes'],
          seconds: row['seconds'],
          state: EvidenceState.verified));
    }
    final selected = SmartSelector.select(candidates);
    expect(selected.keys.toSet(), {for (var i = 1; i <= 23; i++) '1:$i'});
    for (var i = 1; i <= 22; i++) {
      expect(selected['1:$i']!.selected.bytes, greaterThan(5000000000));
      expect(selected['1:$i']!.selected.dv, true);
    }
    expect(selected['1:23']!.awaitingUpgrade, true);
    final upgraded = SmartSelector.select([...candidates, c(23, source: 'new')],
        existing: {for (final e in selected.entries) e.key: e.value.selected});
    expect(upgraded['1:23']!.selected.source, 'new');
    for (var i = 1; i <= 22; i++)
      expect(upgraded['1:$i']!.selected.file, selected['1:$i']!.selected.file);
  });
  test('65 current discoveries survive, mirrors share engine family', () async {
    final rows = await SearchProviderChain([ManySource()])
        .discover(const SearchQuery('嫁金钗'), Cancellation());
    expect(rows.length, 65);
    expect(SearchProviderChain.upstreamFamily('pansou1'),
        SearchProviderChain.upstreamFamily('pansou2'));
  });
  test(
      'ZIP equality, same quality direct wins, large same-codec HDR outranks DV',
      () {
    expect(
        SmartSelector.select([
          c(1, source: 'zip', zip: true),
          c(1, source: 'direct')
        ])['1:1']!
            .selected
            .source,
        'direct');
    expect(
        SmartSelector.compare(c(1, label: '4K HDR', bytes: 20000000000),
            c(1, label: '4K DV', bytes: 2000000000)),
        greaterThan(0));
  });
  test(
      'new episodes and gaps merge without dropping retained satisfactory content',
      () {
    final old = {for (var i = 1; i <= 18; i++) '1:$i': c(i)};
    final result = SmartSelector.select([c(19), c(20)], existing: old);
    expect(result.length, 20);
    expect(result['1:1']!.selected.file, old['1:1']!.file);
  });
  test(
      'effective time boundary, duplicates, resets, pause/buffer and persistence',
      () {
    final w = SmartWatch();
    expect(w.record(session: 'one', total: 299999, valid: true), false);
    expect(w.record(session: 'one', total: 400000, valid: false), false);
    expect(w.activeMs, 299999);
    expect(w.record(session: 'one', total: 299999, valid: true), false);
    final restored = SmartWatch.restore(w.toJson());
    expect(restored.record(session: 'one', total: 300000, valid: true), true);
    expect(restored.record(session: 'one', total: 300000, valid: true), false);
    expect(restored.record(session: 'one', total: 0, valid: true), false);
    expect(restored.activeMs, 300000);
  });
  test('revision account and cancelled plan gate survive restart', () {
    final p = SmartPreparationPlan(
        id: 'x', account: 'account', content: 'show', target: '1:19');
    p.tasks['1:19'] = 'RECONCILE_WAIT';
    p.attempts['source'] = 3;
    final restored = SmartPreparationPlan.fromJson(jsonDecode(p.encode()));
    expect(restored.target, '1:19');
    expect(restored.attempts['source'], 3);
    expect(restored.tasks['1:19'], 'RECONCILE_WAIT');
    restored.switchSource();
    expect(restored.accepts('account', 1), false);
    expect(restored.accepts('other', 2), false);
    restored.cancelFuture();
    expect(restored.accepts('account', 3), false);
  });
  test(
      'complete satisfactory work skips scan, incomplete and provisional eligible with cooldown',
      () {
    final now = DateTime(2026);
    expect(SmartRefresh.due(now: now, complete: true, satisfied: true), false);
    expect(
        SmartRefresh.due(
            now: now, complete: true, satisfied: true, upgrade: true),
        true);
    expect(SmartRefresh.due(now: now, checked: now, upgrade: true), false);
  });
  test(
      'cleanup requires exact successful source/task/output proof, never UNKNOWN',
      () {
    const proof = ResourceProvenance(
        movieKey: 'show',
        movieYear: '2026',
        shareId: 'share',
        sourceTitle: 'show',
        movieParent: 'parent',
        originalArchiveFid: 'original',
        savedArchiveFid: 'saved',
        saveTaskId: 'save',
        unarchiveTaskId: 'extract',
        scopeFid: 'scope',
        generatedFid: 'output');
    final j = {
      'account': 'account',
      'movieKey': 'show',
      'archiveFid': 'original',
      'shareId': 'share',
      'recoveryState': 'OUTPUT_VERIFIED',
      'savedFid': 'saved',
      'generatedFid': 'output',
      'saveTask': 'save',
      'unarchiveTask': 'extract',
      'scopeFid': 'scope'
    };
    final job = {'createdByLauncher': true, 'movieKey': 'show', 'fid': 'scope'};
    expect(SmartZipCleanup.eligible(j, job, proof, 'account', 'show'), true);
    expect(
        SmartZipCleanup.eligible(
            {...j, 'recoveryState': 'UNKNOWN'}, job, proof, 'account', 'show'),
        false);
    expect(
        SmartZipCleanup.eligible(
            {...j, 'savedFid': 'user-file'}, job, proof, 'account', 'show'),
        false);
    expect(SmartZipCleanup.eligible(j, job, proof, 'other', 'show'), false);
  });
}
