import 'package:flauncher/playback/media_readiness.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/serial_transfer_batch.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/widgets/tv_focus_geometry.dart';
import 'package:flauncher/widgets/smart_start_dialog.dart';
import 'smart_prepare_integration_test.dart' as f;
import 'smart_revision9017_test.dart' as r;
import 'final_resolver_test.dart' as m;

ShareFile owned(String id, String name) => ShareFile(
    share: const ShareCandidate(shareId: 'owned', name: 'prepared'),
    id: id,
    parentId: 'owned-parent',
    name: name,
    size: 6000000000,
    accountOwned: true,
    duration: 2998);
EpisodeSourceBinding binding(
        List<ShareFile> files, Map<String, String> slots) =>
    EpisodeSourceBinding(
        contentKey: f.work.key,
        kind: 'tv',
        share: const ShareCandidate(shareId: 'owned', name: 'prepared'),
        directoryFid: 'smart:${f.work.key}',
        directoryPath: '智能准备',
        extracted: true,
        accountScope: 'fixture-account',
        confirmed: true,
        active: true,
        preparedSlots: slots,
        snapshot: files.map(EpisodeSnapshotFile.new).toList());

class FailingMemory extends m.Memory {
  bool fail = false;
  @override
  Future<void> write(String k, Map<String, dynamic> v) async {
    if (fail) {
      fail = false;
      throw StateError('fixture disk');
    }
    await super.write(k, v);
  }
}

class FailReady extends f.Ready {
 bool fail=false;
 @override Future<void> verify(ResolvedMedia media,Cancellation t)async{if(fail)throw const PlaybackFailure('UNSUPPORTED_MEDIA');await super.verify(media,t);}
}
class BackupOwner extends f.Controller {
 final checker=FailReady();
 BackupOwner(p,w,a,m):super(p,w,a,m);
 @override MediaReadiness get mediaReadiness=>checker;
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('real mixed share title cannot contaminate child SDR, HDR or plain 4K',
      () {
    SmartCandidate c(String id, String branch, int bytes) => SmartCandidate(
        source: id,
        file: id,
        slot: '1:10',
        label: '嫁金钗 4K DV HDR SDR 高码率/J/$branch/10.mkv',
        bytes: bytes,
        width: 3840,
        seconds: 2998,
        state: EvidenceState.verified);
    final plain = c('plain', '4K', 1171652122),
        hdr = c('hdr', '4K HDR 高码率', 5366112482),
        sdr = c('sdr', '4K SDR 高码率', 5581475169),
        dv = c('dv', '4K DV杜比视界 高码率', 5774283248);
    expect(plain.high, false);
    expect(plain.dv, false);
    expect(sdr.hdr, false);
    expect(hdr.dv, false);
    expect(dv.dv, true);
    expect(SmartSelector.select([plain, hdr, sdr, dv])['1:10']!.selected.file,
        'dv');
  });
  test('live flat filenames override broad DV share label', () {
    SmartCandidate c(String file,int bytes) => SmartCandidate(source:file,file:file,slot:'1:10',label:'【嫁金钗】4K 杜比 高码率更至26集/J 糘唫叉(15)/$file',bytes:bytes,width:3840,seconds:2998,state:EvidenceState.verified);
    final plain=c('4K 10.mkv',1171652122),hdr=c('4K HDR 高码率 10.mkv',5366112482),sdr=c('4K SDR 高码率 10.mkv',5581475169),dv=c('4K DV杜比视界 高码率 10.mkv',5774283248);
    expect(plain.dv,false);expect(plain.high,false);
    expect(hdr.hdr,true);expect(hdr.dv,false);expect(sdr.hdr,false);
    expect(dv.dv,true);
    expect(SmartSelector.select([plain,hdr,sdr,dv])['1:10']!.selected.file,dv.file);
    final nested=c('4K/4K DV 高码率/4K 10.mkv',5774283248);
    expect(nested.dv,true);
  });
  test(
      'corrupt smart snapshot projects one episode and preserves physical alternatives',
      () {
    final old = owned('old', '10.mkv'), next = owned('next', '10.mkv');
    final b = binding([old, next], {next.identity.id: '1:10'});
    final p = EpisodeProjection.fromBinding(b);
    expect(p.units.length, 1);
    expect(p.raw, isEmpty);
    expect(p.units.single.resources.length, 2);
    expect(p.units.single.resources.first.file.id, 'next');
  });
  test(
      'publication replaces the active slot idempotently without cloud deletion',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(),
        store = EpisodeBindingStore(prefs);
    final old = owned('old', '10.mkv'), next = owned('next', '10.mkv');
    await store.save(f.work.key, [
      binding([old], {old.identity.id: '1:10'})
    ]);
    final controller = SerialContentController(f.work, store,
        read: (_, __, ___, ____) async => const SerialDirectoryListing([]),
        search: (_, __) async => []);
    await controller.addExtracted(binding([next], {next.identity.id: '1:10'}));
    await controller.addExtracted(binding([next], {next.identity.id: '1:10'}));
    expect(controller.bindings.single.snapshot.length, 1);
    expect(controller.bindings.single.snapshot.single.file.id, 'next');
    controller.dispose();
  });
  test('proven aliases inherit logical progress but retain old receipt',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(),
        watch = MovieWatchStateStore(prefs);
    final old = owned('old', '10.mkv'),
        next = owned('next', '10.mkv'),
        b = binding([old, next], {next.identity.id: '1:10'}),
        u = EpisodeProjection.fromBinding(
            binding([old, next], {next.identity.id: '1:10'})).units.single;
    final local = SerialProgressContext.forFile(
        profile: 'default', content: f.work, file: old, binding: b);
    await watch.recordSerial(local,
        positionMs: 423000, durationMs: 2998000, resourceId: old.identity.id);
    final logical = SerialProgressContext.forFile(
        profile: 'default', content: f.work, file: next, binding: b, unit: u);
    expect(local.logical, false);
    expect(logical.logical, true);
    await watch
        .inheritPreparedProgress(logical, {old.identity.id, next.identity.id});
    expect(watch.getSerial(logical)!.positionMs, 423000);
    expect(watch.getSerial(local)!.positionMs, 423000);
    await watch.inheritPreparedProgress(logical, {old.identity.id});
    expect(watch.getSerial(logical)!.resumeMs, 393000);
    watch.dispose();
  });
  test(
      '300 second state survives persistence failure and next event still schedules remaining',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(),
        memory = FailingMemory(),
        api = f.Api();
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account',
        {'rootFid': 'root', 'jobs': {}});
    final owner = f.Controller(prefs, MovieWatchStateStore(prefs), api, memory),
        smart = SmartPreparationService(
            f.Controller(prefs, MovieWatchStateStore(prefs), api, memory),
            f.work,
            EpisodeBindingStore(prefs));
    await smart.prepare(slot: '1:19');
    memory.fail = true;
    await expectLater(
        smart.onWatch('watch', smart.plan!.revision, 300000), throwsStateError);
    await smart.onWatch('watch', smart.plan!.revision, 305000);
    for (var i = 0; i < 200 && smart.selectedMedia.length < 4; i++)
      await Future<void>.delayed(const Duration(milliseconds: 5));
    await smart.batch?.completion;
    expect(smart.selectedMedia.length, 4);
    owner.dispose();
    smart.service.dispose();
  });
  test(
      'leaving a work pauses next items without interrupting current operation',
      () async {
    final (owner, smart) = await r.setup(f.Api());
    final view = Object();
    smart.attachView(view);
    await smart.prepare(slot: '1:19');
    smart.detachView(view);
    await smart.onWatch('watch', smart.plan!.revision, 300000);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(owner.api.saves, 1);
    smart.attachView(view);
    for (var i = 0; i < 200 && smart.selectedMedia.length < 4; i++)
      await Future<void>.delayed(const Duration(milliseconds: 5));
    await smart.batch?.completion;
    expect(smart.selectedMedia.length, 4);
    owner.dispose();
  });
  test('paused queued item consumes no cloud attempt', () async {
    var allowed = true;
    final entered = Completer<void>(), release = Completer<void>();
    final first = SerialTransferBatch(),
        second = SerialTransferBatch(mayStart: () => allowed);
    final a = owned('a', 'a.mkv'), b = owned('b', 'b.mkv');
    final f1 = first.start([a], (_, __) async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    var calls = 0;
    final f2 = second.start([b], (_, __) async {
      calls++;
    });
    await Future<void>.delayed(Duration.zero);
    allowed = false;
    release.complete();
    await f1;
    await f2;
    expect(calls, 0);
    expect(second.attempts[b.identity.id], 0);
    expect(second.outcomes[b.identity.id], 'PAUSED');
  });
  testWidgets(
      'nearest row target follows mounted X rather than remembered first item',
      (tester) async {
    final a = FocusNode(), b = FocusNode(), source = FocusNode();
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    addTearDown(source.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Column(children: [
      Row(children: [
        SizedBox(
            width: 100,
            child: TextButton(
                focusNode: a, onPressed: () {}, child: const Text('a'))),
        SizedBox(
            width: 100,
            child: TextButton(
                focusNode: b, onPressed: () {}, child: const Text('b')))
      ]),
      Padding(
          padding: const EdgeInsets.only(left: 150),
          child: TextButton(
              focusNode: source, onPressed: () {}, child: const Text('source')))
    ])));
    source.requestFocus();
    await tester.pump();
    expect(focusNearestX([a, b]), true);
    await tester.pump();
    expect(b.hasFocus, true);
  });
  testWidgets('intent dialogue does not invent a reliable episode identity',
      (tester) async {
    SmartStartIntent? result;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (ctx) => TextButton(
                onPressed: () async {
                  result = await showSmartStartIntentDialog(ctx,
                      variety: false, initial: '1:10');
                },
                child: const Text('open')))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('按此起点开始探查'));
    await tester.pumpAndSettle();
    expect(result!.number, 10);
    expect(result!.resolve(['1:9', '1:11']), isEmpty);
    expect(result!.resolve(['1:10']), ['1:10']);
  });
 test('failed backup retains original active source, then reuses saved receipt on retry',()async{
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),memory=m.Memory(),api=f.Api();
  await memory.write('${QuarkWorkspace.registryKey}:fixture-account',{'rootFid':'root','jobs':{}});
  final owner=BackupOwner(prefs,MovieWatchStateStore(prefs),api,memory),smart=SmartPreparationService(BackupOwner(prefs,MovieWatchStateStore(prefs),api,memory),f.work,EpisodeBindingStore(prefs));
  final actual=smart.service as BackupOwner;
  await smart.prepare(slot:'1:19');final original=smart.selectedMedia['1:19']!,c=smart.choices['1:19']!,source=smart.files[c.selected.file]!;
  final file=ShareFile(share:const ShareCandidate(shareId:'backup',name:'嫁金钗 2026 4K DV 高码'),id:source.id,parentId:source.parentId,name:source.name,size:source.size);
  smart.files[file.identity.id]=file;
  final backup=SmartCandidate(source:'backup:0',file:file.identity.id,slot:'1:19',label:'4K DV 高码',bytes:file.size,state:EvidenceState.verified);
  smart.choices['1:19']=SmartChoice(c.selected,[backup],false,'fixture');actual.checker.fail=true;
  final before=smart.plan!.revision;
  await Future.wait([smart.useBackup(),smart.useBackup()]);
  expect(smart.plan!.revision,before+1);expect(smart.sampleReady,true);expect(smart.selectedMedia['1:19']!.identity.id,original.identity.id);expect(smart.choices['1:19']!.selected.file,c.selected.file);expect(api.saves,2);
  actual.checker.fail=false;await smart.useBackup();expect(smart.sampleReady,true);expect(smart.choices['1:19']!.selected.file,backup.file);expect(api.saves,2);
  final projection=EpisodeProjection.fromBinding(smart.store.load(f.work.key).single);expect(projection.units.length,1);expect(projection.units.single.resources.length,1);
  owner.dispose();actual.dispose();
 });
 test('resume mapping clamps different cuts and cannot seek past their end',(){
  expect(mapSerialResume(393000,2998000,2998000,changedMedia:true),393000);
  expect(mapSerialResume(393000,3000000,3060000,changedMedia:true),400860);
  expect(mapSerialResume(393000,3000000,200000,changedMedia:true),170000);
  expect(mapSerialResume(393000,3000000,0,changedMedia:true),393000);
 });
 test('excluding a source avoids automatic selection but retains it as a fallback candidate',(){
  const a=SmartCandidate(source:'old',file:'a',slot:'1:10',label:'4K DV 高码',bytes:6000000000,state:EvidenceState.verified),b=SmartCandidate(source:'new',file:'b',slot:'1:10',label:'4K HDR 高码',bytes:6000000000,state:EvidenceState.verified);
  final result=SmartSelector.select([a,b],excludedSources:{'old'})['1:10']!;expect(result.selected.file,'b');expect(result.backups.map((c)=>c.file),contains('a'));
 });

 test('stale UI snapshot cannot overwrite a newer source revision',()async{
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs);
  final old=owned('old','10.mkv'),next=owned('next','10.mkv');
  final fresh=EpisodeSourceBinding.fromJson({...binding([next],{next.identity.id:'1:10'}).toJson(),'preparedRevision':2});
  final stale=EpisodeSourceBinding.fromJson({...binding([old],{old.identity.id:'1:10'}).toJson(),'preparedRevision':1});
  await store.save(f.work.key,[fresh]);await store.save(f.work.key,[stale]);
  expect(store.load(f.work.key).single.preparedRevision,2);expect(store.load(f.work.key).single.snapshot.single.file.id,'next');
 });

}
