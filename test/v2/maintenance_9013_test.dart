import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flauncher/widgets/serial_transfer_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/serial_transfer_batch.dart';
import 'package:flauncher/playback/serial_video_save.dart';
import 'package:flauncher/widgets/serial_manual_rescue.dart';
import 'search_chain_test.dart' as search;
import 'final_resolver_test.dart' as f;
import 'archive_attempts_test.dart' show AttemptsApi;
import 'archive_batch_recovery_test.dart' show show, BatchService;

class VideoSaveApi extends AttemptsApi {
  @override
  Future<List<ShareFile>> listOwned(ShareFile c, Cancellation t) async => [
        for (final row in await super.listOwned(c, t))
          if (row.name == '简称.zip')
            ShareFile(
                share: row.share,
                id: row.id,
                parentId: row.parentId,
                name: 'S01E01.mkv',
                size: row.size,
                accountOwned: true)
          else
            row
      ];
}

class ParentApi extends f.ArchiveApi {
  int reads = 0;
  @override
  Future<List<ShareFile>> listOwned(ShareFile c, Cancellation t) async {
    reads++;
    return [
      ShareFile(
          share: f.share,
          id: 'v-${c.parentId}',
          parentId: c.parentId,
          name: '${c.parentId}.mkv',
          size: 10,
          accountOwned: true)
    ];
  }
}

class HeldVideoApi extends VideoSaveApi {
  final hold = Completer<void>();
  int submissions = 0;
  @override
  Future<Map<String, dynamic>> archiveSubmission(
      String path, Cancellation t, Map<String, dynamic> body) async {
    submissions++;
    if (submissions == 2) await hold.future;
    return super.archiveSubmission(path, t, body);
  }
}

class CancelSaveMemory extends f.Memory {
  Cancellation? cancel;
  @override Future<void> write(String key,Map<String,dynamic> value)async {
    await super.write(key,value);
    if(cancel!=null && key.startsWith('serial-video-save:') && value['saveSubmitted']==true && value['saveTask']==null) {cancel!.cancel();cancel=null;}
  }
}
class LostSaveJournal extends f.Memory {
  bool fail=true;
  @override Future<void> write(String key,Map<String,dynamic> value)async {
    if(fail && key.startsWith('serial-video-save:') && !key.contains(':receipt:') && value['saveTask']!=null) {fail=false;throw StateError('simulated journal write failure');}
    await super.write(key,value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
      'live search cannot consume historical candidate slots or backfill empty response',
      () async {
    final memory = f.Memory();
    memory.data['search:fake:测试'] = {
      'resources': [search.resource('old').candidate.toJson()]
    };
    final provider = search.FakeProvider('fake', []);
    final found = <String>[], checked = <String>[];
    final result = await SearchProviderChain([provider], storage: memory)
        .collect(const SearchQuery('测试'),
            liveOnly: true,
            exhaustive: true,
            onDiscovered: (r) => found.add(r.candidate.shareId),
            accept: (r, t) async {
              checked.add(r.candidate.shareId);
              return true;
            });
    expect(result, isEmpty);
    expect(found, isEmpty);
    expect(checked, isEmpty);
    expect(provider.calls, 1);
    expect(memory.data['search:fake:测试'], isNotNull);
  });
  test('discovery retains candidates beyond 48 while checks remain bounded',
      () async {
    final found = <String>{};
    var checks = 0;
    final chain = SearchProviderChain([
      search.FakeProvider(
          'fake', List.generate(60, (i) => search.resource('r$i')))
    ]);
    await chain.collect(const SearchQuery('测试'),
        liveOnly: true,
        exhaustive: true,
        onDiscovered: (r) => found.add(r.candidate.shareId),
        accept: (r, t) async {
          checks++;
          return true;
        });
    expect(found.length, 60);
    expect(checks, 48);
  });
  test(
      'old bindings remain historical while this run exposes only discovered sources',
      () async {
    final prefs = await SharedPreferences.getInstance(),
        store = EpisodeBindingStore(prefs);
    final old = EpisodeSourceBinding(
        contentKey: show.key,
        kind: 'tv',
        share: f.share,
        directoryFid: 'old',
        directoryPath: 'old',
        confirmed: true,
        active: true);
    await store.save(show.key, [old]);
    final fresh = EpisodeSourceBinding(
        contentKey: show.key,
        kind: 'tv',
        share: f.share,
        directoryFid: 'new',
        directoryPath: 'new');
    final model = SerialContentController(show, store,
        read: (_, __, ___, ____) async => const SerialDirectoryListing([]),
        search: (_, __) async => [fresh]);
    await model.discover();
    expect(model.resourceCandidates.map((b) => b.directoryFid), ['new']);
    model.selectResourceTab('history');
    expect(model.resourceCandidates.any((b) => b.directoryFid == 'old'), true);
    expect(
        store.load(show.key).firstWhere((b) => b.directoryFid == 'old').active,
        true);
    model.dispose();
  });
  test('history timeout is temporary and later directories still validate',
      () async {
    final prefs = await SharedPreferences.getInstance(),
        store = EpisodeBindingStore(prefs);
    await store.save(show.key, [
      for (final id in ['one', 'two'])
        EpisodeSourceBinding(
            contentKey: show.key,
            kind: 'tv',
            share: f.share,
            directoryFid: id,
            directoryPath: id)
    ]);
    final model = SerialContentController(show, store,
        search: (_, __) async => [],
        read: (_, fid, __, ___) async {
          if (fid == 'one') throw const PlaybackFailure('TIMEOUT');
          return const SerialDirectoryListing([]);
        });
    model.selectResourceTab('history');
    await model.verifyHistory();
    expect(model.verification['${f.share.shareId}:one'], 'TEMPORARY');
    expect(model.verification['${f.share.shareId}:two'], 'VALID');
    expect(store.load(show.key).length, 2);
    model.dispose();
  });
  for (final count in [25, 48, 49]) {
    test(
        '$count files execute serially with bounded segments and survive an unrelated await',
        () async {
      final job = SerialTransferBatch();
      var active = 0, max = 0;
      final segments = <int>[];
      final files = List.generate(
          count,
          (i) => ShareFile(
              share: f.share,
              id: '$i',
              parentId: 'p',
              name: '$i.zip',
              size: 10));
      final work = job.start(files, (file, segment) async {
        active++;
        if (active > max) max = active;
        await Future<void>.delayed(Duration.zero);
        segments.add(segment);
        active--;
      });
      await Future<void>.delayed(Duration.zero);
      await work;
      expect(job.finished, count);
      expect(max, 1);
      expect(segments.last, (count - 1) ~/ 24);
      expect(job.running, false);
    });
  }
  test('save-only preserves known success and never calls unarchive', () async {
    final api = VideoSaveApi(), memory = f.Memory();
    final video = ShareFile(
        share: f.share,
        id: 'video',
        parentId: 'parent',
        name: 'S01E01.mkv',
        size: 9000000000);
    final saver = SerialVideoSave(api, memory);
    final first = await saver.save(show, video, Cancellation());
    final again = await saver.save(show, video, Cancellation());
    expect(first.accountOwned, true);
    expect(first.id, again.id);
    expect(api.saves, 1);
    expect(api.extracts, 0);
  });
  test('unknown save is never silently resubmitted', () async {
    final api = VideoSaveApi()..loseResponse = true, memory = f.Memory();
    final video = ShareFile(
        share: f.share,
        id: 'video',
        parentId: 'parent',
        name: 'S01E01.mkv',
        size: 9000000000);
    final saver = SerialVideoSave(api, memory);
    await expectLater(saver.save(show, video, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
    await expectLater(
        saver.save(show, video, Cancellation()),
        throwsA(isA<PlaybackFailure>()
            .having((e) => e.kind, 'kind', 'ARCHIVE_SUBMISSION_UNCERTAIN')));
    expect(api.saves, 1);
  });
  test(
      '25 parent refresh keeps unscanned files and completes in two bounded groups',
      () async {
    final prefs = await SharedPreferences.getInstance(), api = ParentApi();
    final service = BatchService(prefs, api, f.Memory());
    final binding = EpisodeSourceBinding(
        contentKey: show.key,
        kind: 'tv',
        share: f.share,
        directoryFid: 'many',
        directoryPath: 'owned',
        extracted: true,
        accountScope: 'fixture-account',
        snapshot: [
          for (var i = 0; i < 25; i++)
            EpisodeSnapshotFile(ShareFile(
                share: f.share,
                id: 'v-p$i',
                parentId: 'p$i',
                name: '$i.mkv',
                size: 10,
                accountOwned: true))
        ]);
    try {
      final first = await refreshExtraction(service, binding, Cancellation());
      expect(first.complete, false);
      expect(api.reads, 24);
      binding.refresh(first);
      expect(binding.snapshot.where((r) => r.available).length, 25);
      final next = await refreshExtraction(service, binding, Cancellation());
      expect(api.reads, 25);
      expect(next.complete, true);
      expect(next.files.length, 25);
    } finally {
      service.dispose();
    }
  });
  testWidgets(
      'selection range and batch continue while another route covers resources',
      (tester) async {
    final prefs = await SharedPreferences.getInstance(),
        api = HeldVideoApi(),
        memory = f.Memory();
    final service = BatchService(prefs, api, memory),
        store = EpisodeBindingStore(prefs);
    final files = [
      for (var i = 1; i <= 2; i++)
        ShareFile(
            share: f.share,
            id: 'video$i',
            parentId: 'parent',
            name: 'S01E0$i.mkv',
            size: 9000000000)
    ];
    await tester.pumpWidget(MaterialApp(
        home: SerialTransferPage(
            service: service, target: show, store: store, files: files)));
    await tester.tap(find.textContaining('S01E01.mkv').first);
    await tester.pump();
    await tester.tap(find.text('选到此处').last);
    await tester.pump();
    expect(find.textContaining('已选2'), findsOneWidget);
    await tester.tap(find.text('取消全选'));
    await tester.pump();
    expect(find.textContaining('已选0'), findsOneWidget);
    await tester.tap(find.text('全选'));
    await tester.pump();
    await tester.tap(find.text('转存选中视频'));
    for (var i = 0; i < 30 && api.submissions < 2; i++) await tester.pump();
    expect(api.submissions, 2);
    expect(service.serialTransfers.values.single.media.length, 1);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigator.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('播放页占据前台')))));
    await tester.pumpAndSettle();
    api.hold.complete();
    for (var i = 0;
        i < 40 && service.serialTransfers.values.single.running;
        i++) await tester.pump();
    expect(find.text('播放页占据前台'), findsOneWidget);
    expect(memory.data['serial-transfer-batch:v1:fixture-account:default:${show.key}']?['finished'],2);
    expect(api.saves, 2);
    expect(service.serialTransfers.values.single.media.length, 2);
    expect(store.load(show.key).single.snapshot.length, 2);
    expect(api.extracts, 0);
    await tester.pumpWidget(const SizedBox());
    service.dispose();
  });
  test('cancel after save intent but before send does not poison retry',()async {
    final api=VideoSaveApi(),memory=CancelSaveMemory(),token=Cancellation();memory.cancel=token;
    final video=ShareFile(share:f.share,id:'video',parentId:'parent',name:'S01E01.mkv',size:9000000000);
    final saver=SerialVideoSave(api,memory);
    await expectLater(saver.save(show,video,token),throwsA(isA<PlaybackFailure>()));expect(api.saves,0);
    await saver.save(show,video,Cancellation());expect(api.saves,1);
  });
  test('durable save receipt repairs journal without repeated cloud write',()async {
    final api=VideoSaveApi(),memory=LostSaveJournal();
    final video=ShareFile(share:f.share,id:'video',parentId:'parent',name:'S01E01.mkv',size:9000000000);
    final saver=SerialVideoSave(api,memory);
    await expectLater(saver.save(show,video,Cancellation()),throwsStateError);
    expect(api.saves,1);final result=await saver.save(show,video,Cancellation());
    expect(result.accountOwned,true);expect(api.saves,1);
  });

  test('stale foreground save cannot erase a background owned result',()async {
    final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs);
    EpisodeSourceBinding owned(String id)=>EpisodeSourceBinding(contentKey:show.key,kind:'tv',share:f.share,directoryFid:id,directoryPath:id,extracted:true,accountScope:'fixture-account',snapshot:[EpisodeSnapshotFile(ShareFile(share:f.share,id:id,parentId:'p',name:'$id.mkv',size:10,accountOwned:true))]);
    final first=owned('one');await store.save(show.key,[first]);final stale=store.load(show.key);
    await store.save(show.key,[...stale,owned('two')]);
    await store.save(show.key,stale);expect(store.load(show.key).length,2);
  });

  test('failed item counts as processed and does not discard previous item outcome',()async {
    final job=SerialTransferBatch();job.outcomes['previous']='COMPLETED';
    final file=ShareFile(share:f.share,id:'new',parentId:'p',name:'S01E01.zip',size:10);
    await job.start([file],(_,__)async=>throw const PlaybackFailure('ARCHIVE_BATCH_PAUSED'));
    expect(job.finished,1);expect(job.outcomes['previous'],'COMPLETED');expect(job.outcomes[file.identity.id],'ARCHIVE_BATCH_PAUSED');
  });

  test('save-only status never claims cloud extraction or successful playback',() {
    final saved=EpisodeSourceBinding(contentKey:show.key,kind:'tv',share:const ShareCandidate(shareId:'owned',name:'saved',source:'save-only'),directoryFid:'saved',directoryPath:'owned',extracted:true,accountScope:'fixture-account');
    expect(saved.extractionStatus,contains('已转存'));expect(saved.extractionStatus,contains('仍需媒体验证'));expect(saved.extractionStatus, isNot(contains('已解压')));
  });

}
