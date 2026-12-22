import 'package:flauncher/playback/serial_content_identity.dart';
import 'dart:io';
import 'package:flauncher/providers/personalization.dart';
import 'package:flutter/material.dart';
import 'package:flauncher/widgets/readonly_resource_directory.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/serial_transfer_batch.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/episode_anomalies.dart';
import 'package:flauncher/playback/variety_catalogue.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'smart_prepare_integration_test.dart' as f;
import 'final_resolver_test.dart' as m;

SmartCandidate c(int n, String source, {String title = '某剧 更新26集'}) =>
    SmartCandidate(
        source: source,
        file: '$source-$n',
        slot: '1:$n',
        label: '$title/S01E$n.mp4',
        bytes: 100,
        state: EvidenceState.verified);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'disconnected single-upstream tail needs multiple evidence; declaration is not a cap',
      () {
    final rows = [
      for (var n = 1; n <= 26; n++) ...[c(n, 'a'), c(n, 'b')],
      for (var n = 35; n <= 40; n++) c(n, 'c')
    ];
    expect(episodeAnomalies(rows).keys.toSet(),
        {for (var n = 35; n <= 40; n++) '1:$n'});
    expect(
        episodeAnomalies([for (var n = 1; n <= 40; n++) c(n, 'a'), c(1, 'b')]),
        isEmpty);
    final advanced = episodeAnomalies([...rows, c(27, 'd')]);
    expect(advanced.containsKey('1:27'), false);
    expect(advanced.containsKey('1:35'), true);
    final held=episodeAnomalies(rows);
    expect(episodeAnomalies(rows.where((c)=>int.parse(c.slot.split(':').last)<=26),previous:held).keys.toSet(),held.keys.toSet());
    expect(episodeAnomalies([...rows, c(35, 'd')]).containsKey('1:35'), false);
    expect(
        episodeAnomalies([for (var n = 35; n <= 40; n++) c(n, 'a')]), isEmpty);
  });
  test('five programme formats retain original identity and classify extras',
      () {
    final samples = {
      '心动的信号第九季': [
        'X 鑫东的新号9 第1期陪看上：本季嘉宾_maxplus.zip',
        '第1期上：又争又抢.mkv',
        '第1期中：行李.mkv',
        '第1期下：书房.mkv',
        '第1期加更下：小屋.zip'
      ],
      '奔跑吧第十三季': [
        'FULL《奔跑吧》第十三季 EP01.mp4',
        '奔跑吧第1期上.mkv',
        '奔跑吧第1期下.mkv',
        '奔跑吧第1期花絮.mp4'
      ],
      '花儿与少年同心季': [
        'FULL《花儿与少年·同心季》EP1.mp4',
        '花儿与少年 第1期加更版.mkv',
        '花儿与少年 先导片.mp4'
      ],
      '喜人奇妙夜第二季': ['喜人奇妙夜2 第1期上.mkv', '喜人奇妙夜2 第1期下.mkv', '喜人奇妙夜2 第1期纯享.mkv'],
      '歌手2025': [
        'FULL《歌手2025》EP3.mp4',
        '歌手2025 第3期纯享 陈楚生.mp4',
        '歌手2025 第3期加更.mp4'
      ]
    };
    for (final entry in samples.entries) {
      final rows = entry.value.map(VarietyEpisode.parse).toList();
      final shown = VarietyEpisode.visible(rows, (e) => e, more: false);
      expect(shown, isNotEmpty, reason: entry.key);
      expect(shown.every((e) => e.category == '正片'), true);
      expect(rows.map((e) => e.original), entry.value);
    }
    final extra = VarietyEpisode.parse(samples.values.first.first);
    expect(extra.category, '陪看');
    expect(extra.label, '第1期上 · 陪看');
  });
  test('whole episode suppresses parts only from display, never identity', () {
    final rows = [
      '第2期下.mkv',
      '第2期完整版.mkv',
      '第2期中.mkv',
      '第1期上.mkv',
      '第2期上.mkv',
      '第2期陪看上.mkv'
    ].map(VarietyEpisode.parse).toList();
    final shown = VarietyEpisode.visible(rows, (e) => e, more: false);
    // 上 and 下 both listed: the parts show as broadcast, the whole copy moves to 更多内容.
    expect(shown.map((e) => e.label), ['第1期上', '第2期上', '第2期中', '第2期下']);
    expect(VarietyEpisode.visible(rows, (e) => e, more: true).length, 6);
    expect(rows.map((e) => e.key).toSet().length, 6);
  });
  test('dates and nested parts do not collapse; unknown title is retained', () {
    expect(VarietyEpisode.parse('20260803期上.mp4').label, '2026-08-03上');
    expect(VarietyEpisode.parse('第3期中（上）.zip').key,
        isNot(VarietyEpisode.parse('第3期中（下）.zip').key));
    final unknown = VarietyEpisode.parse('奇怪文件名.mkv');
    expect(unknown.known, false);
    expect(unknown.label, '奇怪文件名.mkv');
    expect(VarietyEpisode.parse('20260230.mp4').known, false);
  });
  test('running batch is a normal queue state and not a retry error', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(), api = f.Api();
    final memory = m.Memory();
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account',
        {'rootFid': 'root', 'jobs': {}});
    final owner = f.Controller(prefs, MovieWatchStateStore(prefs), api, memory);
    final smart =
        SmartPreparationService(owner, f.work, EpisodeBindingStore(prefs));
    await smart.prepare(slot: '1:19');
    // Existing integration fixtures exercise real serial ownership; empty demand
    // must never overwrite success with a misleading busy error.
    final held = Completer<void>(), job = SerialTransferBatch();
    owner.serialTransfers['${smart.store.profile}:${f.work.key}'] = job;
    final running = job.start(
        [f.Api.row('dummy', 'parent', 'file.mp4')], (_, __) => held.future);
    await Future<void>.delayed(Duration.zero);
    await smart.onWatch('epoch', smart.plan!.revision, 300000);
    await Future<void>.delayed(const Duration(milliseconds: 15));
    expect(smart.error, isEmpty);
    expect(smart.phase, contains('排队中'));
    held.complete();
    await running;
    owner.dispose();
  });
  test('variety discovery is read-only; 300 seconds never schedules the season',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(), api = f.Api();
    final memory = m.Memory();
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account',
        {'rootFid': 'root', 'jobs': {}});
    final owner = f.Controller(prefs, MovieWatchStateStore(prefs), api, memory);
    final work = ContentItem(
        id: 'variety',
        title: '嫁金钗',
        date: '2026',
        overview: '',
        isTv: true,
        kind: 'variety');
    final smart =
        SmartPreparationService(owner, work, EpisodeBindingStore(prefs));
    await smart.discover();
    expect(api.saves, 0);
    expect(smart.choices, isNotEmpty);
    await smart.prepare(slot: smart.choices.keys.first);
    expect(api.saves, 1);
    await smart.onWatch('epoch', smart.plan!.revision, 999999);
    await smart.afterPlayback(smart.plan!.revision);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(api.saves, 1);
    expect(smart.selectedMedia.length, 1);
    owner.dispose();
  });
  test('opening an owned smart manifest never re-lists remote directories',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(),
        store = EpisodeBindingStore(prefs);
    final b = EpisodeSourceBinding(
        contentKey: f.work.key,
        kind: 'tv',
        share: f.share,
        directoryFid: 'smart:${f.work.key}',
        directoryPath: '智能准备',
        extracted: true,
        confirmed: true,
        active: true);
    await store.save(f.work.key, [b]);
    var reads = 0;
    final controller = SerialContentController(f.work, store,
        read: (_, __, ___, ____) async {
          reads++;
          throw StateError('must not list');
        },
        readExtracted: (_, __) async {
          reads++;
          throw StateError('must not list');
        },
        search: (_, __) async => []);
    await controller.start();
    expect(reads, 0);
    expect(controller.error, isNull);
    controller.dispose();
  });

  test(
      'actual sanitized TV candidate evidence quarantines only disconnected tail',
      () {
    final data = jsonDecode(
        File('test/fixtures/9017/tv-tail-evidence.json').readAsStringSync());
    final rows =
        (data['candidates'] as List).map((c) => SmartCandidate.fromJson(c));
    expect(episodeAnomalies(rows).keys.toSet(),
        {for (var i = 35; i <= 40; i++) '1:$i'});
  });
  test('recommendation rotation runs once per Brisbane day and profile',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(),
        people = Personalization(prefs);
    final now = DateTime.utc(2026, 11, 2, 13, 59);
    final before = people.currentRound;
    expect(await people.ensureDailyRound(now: now), true);
    expect(people.currentRound, before + 1);
    expect(
        await people.ensureDailyRound(
            now: now.add(const Duration(minutes: 10))),
        true);
    expect(
        await people.ensureDailyRound(
            now: now.add(const Duration(minutes: 11))),
        false);
    expect(people.currentRound, before + 2);
    people.dispose();
  });
  testWidgets(
      'original directory browser enters and returns without mutation callbacks',
      (tester) async {
    final selected = ShareFile(
        share: f.share,
        id: 'selected',
        parentId: 'root',
        name: '01.mkv',
        path: '原始目录/01.mkv',
        size: 100);
    final folder = ShareFile(
        share: f.share,
        id: 'child',
        parentId: 'root',
        name: '子目录',
        size: 0,
        directory: true);
    final visited = <String>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ReadonlyResourceDirectory(
                selected: selected,
                read: (_, fid, __, ___) async {
                  visited.add(fid);
                  return SerialDirectoryListing(fid == 'root'
                      ? [folder, selected]
                      : [
                          ShareFile(
                              share: f.share,
                              id: 'two',
                              parentId: 'child',
                              name: '02.mkv',
                              size: 200)
                        ]);
                }))));
    await tester.pumpAndSettle();
    expect(find.textContaining('01.mkv'), findsOneWidget);
    await tester.tap(find.textContaining('子目录'));
    await tester.pumpAndSettle();
    expect(find.textContaining('02.mkv'), findsOneWidget);
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(visited, ['root', 'child', 'root']);
    expect(find.textContaining('01.mkv'), findsOneWidget);
  });
 test('generic metadata and continue entry preserve exact confirmed variety kind',()async{
 SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs);
 const generic=ContentItem(id:'douban:fixture',title:'节目',overview:'',date:'2026',isTv:true);
 const programme=ContentItem(id:'douban:fixture',title:'节目',overview:'',date:'2026',isTv:true,kind:'variety');
 expect(generic.fillMissing(programme).contentType,'variety');
 final binding=EpisodeSourceBinding(contentKey:generic.key,kind:'variety',share:f.share,directoryFid:'owned',directoryPath:'节目',extracted:true,confirmed:true,active:true);
 await store.save(generic.key,[binding]);
 expect(resolveBoundSerialContent(generic,store,MovieWatchStateStore(prefs)).contentType,'variety');
 const other=ContentItem(id:'douban:other',title:'节目',overview:'',date:'2026',isTv:true);
 expect(resolveBoundSerialContent(other,store,MovieWatchStateStore(prefs)).contentType,'tv');
 });

}
