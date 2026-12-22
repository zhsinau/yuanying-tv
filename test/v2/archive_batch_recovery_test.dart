import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/archive_rescue.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/widgets/serial_manual_rescue.dart';
import 'final_resolver_test.dart' as f;

const show = ContentItem(id:'show',title:'测试电影',originalTitle:'',isTv:true,overview:'',date:'2026');
class VisibilityApi extends f.ArchiveApi {
  int hideReads = 0, reads = 0;
  bool readError = false;
  @override Future<List<ShareFile>> listOwned(ShareFile c,Cancellation t) async {
    final rows = await super.listOwned(c,t);
    if(c.parentId == 'scope' && calls.contains('archive/unarchive')) {
      reads++;
      if(readError) throw const PlaybackFailure('TIMEOUT');
      if(hideReads-- > 0) return rows.where((r)=>r.id!='generated').toList();
    }
    return rows;
  }
}
class BatchService extends PlaybackController {
  final f.ArchiveApi api;
  final f.Memory memory;
  BatchService(SharedPreferences p,this.api,this.memory):super(p,MovieWatchStateStore(p));
  @override QuarkShareResolver get quark => api;
  @override ResourceDiscoveryStorage get discoveryStorage => memory;
}
Future<List<ShareFile>> run(f.ArchiveApi api,f.Memory memory,{bool readOnly=false,Cancellation? token}) =>
  ArchiveRescue(api,memory).rescue(show,f.archive,token??Cancellation(),manualSelection:true,serialSelection:true,recoveryOnly:readOnly);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async { await ContextQualifier.load(); SharedPreferences.setMockInitialValues({}); });
  test('completed result recovers independently of another uncertain task without writes', () async {
    final api=VisibilityApi(),memory=f.Memory();
    await run(api,memory);
    await memory.write('archive-rescue:active',{'key':'another','stage':'save','taskId':null});
    final writes=api.calls.where((c)=>c=='share/sharepage/save'||c=='archive/unarchive').length;
    expect(await run(api,memory,readOnly:true),isNotEmpty);
    expect(await run(api,memory),isNotEmpty);
    expect(api.calls.where((c)=>c=='share/sharepage/save'||c=='archive/unarchive').length,writes);
    expect(memory.data['archive-rescue:active']?['key'],'another');
  });
  test('two temporarily invisible lists recover on bounded third read', () async {
    final api=VisibilityApi()..hideReads=2,memory=f.Memory();
    expect(await run(api,memory),isNotEmpty);
    expect(api.reads,3);
    expect(memory.data['archive-rescue:v1:share:original']?['recoveryState'],'OUTPUT_VERIFIED');
    expect(api.calls.where((c)=>c=='archive/unarchive').length,1);
  });
  test('persistent empty listing remains pending, later recovery reuses task', () async {
    final api=VisibilityApi()..hideReads=100,memory=f.Memory();
    await expectLater(run(api,memory),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_OUTPUT_PENDING')));
    expect(api.reads,3);
    expect(memory.data['archive-rescue:v1:share:original']?['recoveryState'],'OUTPUT_PENDING_VISIBILITY');
    api.hideReads=0;
    expect(await run(api,memory,readOnly:true),isNotEmpty);
    expect(api.calls.where((c)=>c=='archive/unarchive').length,1);
  });
  test('query timeout remains query timeout, never certain absent or resubmission', () async {
    final api=VisibilityApi(),memory=f.Memory(); await run(api,memory); api.readError=true;
    await expectLater(run(api,memory,readOnly:true),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','TIMEOUT')));
    expect(api.calls.where((c)=>c=='archive/unarchive').length,1);
  });
  test('unknown submission never retried; readonly untouched archive creates no job', () async {
    final api=f.ArchiveApi()..unknownSubmit=true,memory=f.Memory();
    await expectLater(run(api,memory),throwsA(isA<PlaybackFailure>()));
    await expectLater(run(api,memory,readOnly:true),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_SUBMISSION_UNCERTAIN')));
    expect(api.calls.where((c)=>c=='share/sharepage/save').length,1);
    final fresh=f.ArchiveApi();
    await expectLater(run(fresh,f.Memory(),readOnly:true),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_NOT_PROCESSED')));
    expect(fresh.calls,isEmpty);
  });
  test('ownership/journal conflict cannot restore output', () async {
    final api=f.ArchiveApi(),memory=f.Memory(); await run(api,memory);
    final registry=memory.data['quark-workspace:v243:fixture-account']!;
    (registry['jobs']['scope'] as Map)['journalKey']='different';
    await expectLater(run(api,memory,readOnly:true),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_SCOPE_CONFLICT')));
  });
  test('per-ZIP outcome and candidate persist before cancellation skips remaining files', () async {
    final api=f.ArchiveApi(),memory=f.Memory(); await run(api,memory);
    final prefs=await SharedPreferences.getInstance(),token=Cancellation();
    final service=BatchService(prefs,api,memory),store=EpisodeBindingStore(prefs);
    final controller=SerialContentController(show,store,search:(_,__)async=>[],read:(_,__,___,____)async=>const SerialDirectoryListing([]));
    final second=ShareFile(share:f.share,id:'second',parentId:'parent',name:'02.zip',size:9000000000,path:'/测试电影/02.zip');
    final archives=[f.archive,second];
    try {
      final results=await extractSerialArchives(service,show,archives,token,recoveryOnly:true,onOutcome:(outcomes)async {
        final binding=extractionBinding(show,outcomes,'fixture-account',batchArchives:archives)!;
        await controller.addExtracted(binding);
        expect(store.load(show.key).single.snapshot,isNotEmpty);
        token.cancel();
      });
      expect(results.length,1);
      expect(results.single.state,'COMPLETED');
      expect(memory.data.values.any((d)=>d['total']==2 && d['outcomes'] is List),true);
      expect(api.calls.where((c)=>c=='archive/unarchive').length,1);
    } finally {controller.dispose();service.dispose();}
  });
  testWidgets('partial success stays usable while live UI distinguishes uncertainty from failure',(tester)async {
    final service=BatchService(await SharedPreferences.getInstance(),f.ArchiveApi(),f.Memory());
    final outcomes=ValueNotifier<List<SerialExtractionResult>>([]),running=ValueNotifier<bool>(true);
    await tester.pumpWidget(MaterialApp(home:SerialExtractionPage(target:show,service:service,outcomes:const[],liveOutcomes:outcomes,running:running,total:3,onConfirm:()async{})));
    await tester.pumpAndSettle();
    final originalFocus=FocusManager.instance.primaryFocus;
    outcomes.value=[SerialExtractionResult(f.archive,[f.media()]),SerialExtractionResult(f.archive,[],'待核实','UNCERTAIN')];
    await tester.pump();
    expect(FocusManager.instance.primaryFocus,originalFocus);
    expect(find.textContaining('已完成1 · 处理中1 · 待核实1 · 失败0'),findsOneWidget);
    expect(find.textContaining('片源.mkv'),findsOneWidget);
    running.value=false;await tester.pump();
    await tester.pumpWidget(const SizedBox());outcomes.dispose();running.dispose();service.dispose();
  });
  test('same batch remains same candidate through progressive and single-file recovery order', () async {
    final prefs=await SharedPreferences.getInstance(),store=EpisodeBindingStore(prefs);
    final c=SerialContentController(show,store,search:(_,__)async=>[],read:(_,__,___,____)async=>const SerialDirectoryListing([]));
    final first=f.media(name:'S01E01.mkv',p:f.provenance()),other=f.media(name:'same.mkv',p:f.provenance());
    final a=extractionBinding(show,[SerialExtractionResult(f.archive,[first])],'fixture-account',batchArchives:[f.archive])!;
    c.current=await c.addExtracted(a);await c.confirmCurrent();
    final b=extractionBinding(show,[SerialExtractionResult(f.archive,[other])],'fixture-account',batchArchives:[f.archive])!;
    await c.addExtracted(b,checkedArchiveIds:{f.archive.id});
    expect(c.bindings.length,1);expect(c.current!.identity,b.identity);expect(c.current!.userConfirmed,true);expect(c.current!.active,true);
    expect(store.load(show.key).single.snapshot.single.file.id,other.id);c.dispose();
  });
  test('serial wrong origin cannot be masked by recovery mode', () async {
    final api=f.ArchiveApi()..wrongOrigin=true;
    await expectLater(run(api,f.Memory()),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','ARCHIVE_ORIGIN_CONFLICT')));
  });
  test('normal batch restores completed entry and leaves untouched entries without even signing when blocked', () async {
    final api=f.ArchiveApi(),memory=f.Memory();await run(api,memory);
    await memory.write('archive-rescue:active',{'key':'unknown','stage':'save','taskId':null});
    final service=BatchService(await SharedPreferences.getInstance(),api,memory);
    final other=ShareFile(share:f.share,id:'new',parentId:'p',name:'02.zip',size:9000000000,path:'/测试电影/02.zip');
    try {
      for(var repeat=0;repeat<2;repeat++) {
        final rows=await extractSerialArchives(service,show,[f.archive,other],Cancellation());
        expect(rows.map((r)=>r.state).toList(),['COMPLETED','UNPROCESSED']);
      }
      expect(api.calls.where((c)=>c=='share/sharepage/save').length,1);
      expect(api.calls.where((c)=>c=='archive/unarchive').length,1);
      expect(memory.data['archive-rescue:active']?['key'],'unknown');
    } finally {service.dispose();}
  });
  test('unconfirmed extraction survives exit and restart, reuses entry and only confirmation activates', () async {
    final store=EpisodeBindingStore(await SharedPreferences.getInstance());
    SerialContentController controller() => SerialContentController(show,store,
      search:(_,__)async=>[],read:(_,__,___,____)async=>const SerialDirectoryListing([]),
      readExtracted:(b,_)async=>SerialDirectoryListing(b.snapshot.map((r)=>r.file).toList()));
    final binding=extractionBinding(show,[SerialExtractionResult(f.archive,[f.media(name:'S01E01.mkv',p:f.provenance())])],
      'fixture-account',batchArchives:[f.archive])!;
    var c=controller();await c.addExtracted(binding);
    expect(c.candidates.first.extractionStatus,'已解压，待确认');
    expect(c.current,isNull);expect(binding.active,false);expect(binding.confirmed,false);
    c.dispose();c=controller();
    expect(c.current,isNull);expect(c.candidates.single.identity,binding.identity);
    await c.view(c.candidates.single);c.showSources();
    expect(c.candidates.single.confirmed,false);
    await c.addExtracted(extractionBinding(show,[SerialExtractionResult(f.archive,[f.media(name:'S01E01.mkv',p:f.provenance())])],
      'fixture-account',batchArchives:[f.archive])!);
    expect(c.candidates.length,1);
    await c.view(c.candidates.single);await c.confirmCurrent();c.dispose();c=controller();
    expect(c.current?.userConfirmed,true);expect(c.current?.active,true);
    expect(EpisodeProjection.fromBinding(c.current!).units,isNotEmpty);c.dispose();
  });
  test('missing extracted output retains identity, confirmation and recovery origin; network failure is not deletion', () async {
    final store=EpisodeBindingStore(await SharedPreferences.getInstance());
    var absent=false,networkError=false;
    final c=SerialContentController(show,store,search:(_,__)async=>[],
      read:(_,__,___,____)async=>const SerialDirectoryListing([]),readExtracted:(b,_)async {
        if(networkError) throw const PlaybackFailure('TIMEOUT');
        return SerialDirectoryListing(absent?[]:b.snapshot.map((r)=>r.file).toList());
      });
    EpisodeSourceBinding result()=>extractionBinding(show,[SerialExtractionResult(f.archive,[f.media(name:'S01E01.mkv',p:f.provenance())])],
      'fixture-account',batchArchives:[f.archive])!;
    await c.addExtracted(result());await c.view(c.candidates.single);await c.confirmCurrent();
    networkError=true;await c.refresh();expect(c.current!.snapshot.single.available,true);
    expect(c.error,isNotNull);networkError=false;absent=true;await c.refresh();
    expect(c.current!.extractionStatus,'解压结果暂不可用 · 可恢复');
    expect(c.current!.sourceArchives.single.id,f.archive.id);
    expect(c.current!.userConfirmed,true);expect(store.load(show.key).single.snapshot.single.available,false);
    await c.addExtracted(result());expect(c.bindings.length,1);
    expect(c.current!.snapshot.single.available,true);expect(c.current!.active,true);c.dispose();
  });
}
