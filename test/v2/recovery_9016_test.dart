import 'dart:async';
import 'dart:io';
import 'package:flauncher/playback/media_readiness.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/serial_transfer_batch.dart';
import 'package:flauncher/playback/short_request_recovery.dart';
import 'package:flauncher/playback/serial_archive_attempts.dart';
import 'archive_attempts_test.dart' as a;
import 'final_resolver_test.dart' as f;
import 'archive_batch_recovery_test.dart' show show, BatchService;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/widgets/serial_manual_rescue.dart';

ShareFile zip(String id) => ShareFile(share:f.share,id:id,parentId:'parent',name:'$id.zip',size:9000000000);
class FailedZipHeader extends a.AttemptsApi {
  @override Future<ResolvedMedia> resolveManualFile(ShareFile file,Cancellation token) async => throw const SocketException('connection reset before submit');
}
class QueryFailsOnce extends a.AttemptsApi {
  bool failQuery=true;
  @override Future<Map<String,dynamic>> archiveApi(String path,Cancellation token,
      {Map<String,dynamic>? body,Map<String,String> params=const {}}) async {
    if(path == 'task' && failQuery) {failQuery=false;throw const PlaybackFailure('TIMEOUT');}
    return super.archiveApi(path,token,body:body,params:params);
  }
}
class ProbeApi extends a.AttemptsApi {
  int resolves=0;
  ResolvedMedia? result;
  bool failAddress=false;
  @override Future<ResolvedMedia> resolveShare(ShareFile f, Cancellation token) async {
    token.check(); resolves++;
    if(failAddress && resolves==1) throw const PlaybackFailure('NETWORK_FAILED');
    return result ??= ResolvedMedia(file:f,upstream:Uri.parse('https://example.invalid/video'),headers:{},
      refresh:(t) async {resolves++;return result!;});
  }
}
class ProbeReadiness extends MediaReadiness {
  int probes=0;
  String failure='NETWORK_FAILED';
  bool failAlways=false;
  @override Future<void> verify(ResolvedMedia media, Cancellation token) async {
    token.check(); probes++;
    if(probes==1 || failAlways) throw PlaybackFailure(failure);
  }
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('interleaves retry after next item and caps total attempts at three',() async {
    final job=SerialTransferBatch(), order=<String>[];
    await job.start([zip('04'),zip('05'),zip('06'),zip('07'),zip('08')],(file,_) async {
      order.add(file.id);
      if(file.id=='05' && job.attempts[file.identity.id]!<3) throw const SocketException('temporary');
    });
    expect(order,['04','05','06','05','07','05','08']);
    expect(job.outcomes[zip('05').identity.id],'RECOVERED');expect(job.finished,5);
  });
  test('multiple failures FIFO, exhausted tail retries and independent success',() async {
    final job=SerialTransferBatch(),order=<String>[];
    await job.start([zip('a'),zip('b'),zip('c')],(file,_) async {
      order.add(file.id);if(file.id!='c') throw const PlaybackFailure('NETWORK_FAILED');
    });
    expect(order,['a','b','a','c','b','a','b']);
    expect(job.attempts[zip('a').identity.id],3);expect(job.attempts[zip('b').identity.id],3);
    expect(job.outcomes[zip('c').identity.id],'COMPLETED');expect(job.finished,3);
  });
  test('durable attempt recorded before process and restored without resetting',() async {
    final persisted=<String,int>{};late SerialTransferBatch job;
    job=SerialTransferBatch(onOutcome:(f,s) async {persisted.addAll(job.attempts);});
    await job.start([zip('tail')],(file,_) async {
      expect(persisted[file.identity.id],job.attempts[file.identity.id]);throw const PlaybackFailure('NETWORK_FAILED');
    });
    var calls=0;final restarted=SerialTransferBatch()..attempts.addAll(persisted);
    await restarted.start([zip('tail')],(_,__) async {calls++;});expect(calls,0);
  });
  test('unknown item does not retry writes or stop independent queue; cancel stops queue',() async {
    final job=SerialTransferBatch(),order=<String>[];
    await job.start([zip('unknown'),zip('next')],(file,_) async {order.add(file.id);if(file.id=='unknown')throw const PlaybackFailure('ARCHIVE_SUBMISSION_UNCERTAIN');});
    expect(order,['unknown','next','unknown','unknown']);
    expect(job.attempts[zip('unknown').identity.id],3);
    final cancelled=SerialTransferBatch();var calls=0;
    await cancelled.start([zip('one'),zip('two')],(_,__) async {calls++;cancelled.token.cancel();});expect(calls,1);
  });
  test('UNKNOWN is reconcile-only while distinct job completes, journals unchanged',() async {
    final api=a.AttemptsApi()..loseResponse=true,memory=f.Memory();
    Future<List<ShareFile>> run(ShareFile file)=>SerialArchiveAttempts(api,memory).rescue(show,file,Cancellation(),recoveryOnly:false,safeBatch:true);
    await expectLater(run(f.archive),throwsA(isA<PlaybackFailure>()));expect(api.saves,1);
    final ledger=memory.data[a.ledgerKey]!;
    final journalKey=(ledger['attempts'] as List).last['journal'] as String;
    final original=Map<String,dynamic>.from(memory.data[journalKey]!);
    await expectLater(run(f.archive),throwsA(isA<PlaybackFailure>()));expect(api.saves,1);
    api.loseResponse=false;
    expect(await run(zip('independent')),isNotEmpty);expect(api.saves,2);
    expect(memory.data[journalKey],original);
    expect(memory.data.keys.any((k)=>k.contains(':held:')),true);
    await expectLater(run(f.archive),throwsA(isA<PlaybackFailure>()));expect(api.saves,2);
  });
  test('network recovery budget is shared across stages; identity never retried',() async {
    final recovery=ShortRequestRecovery(Cancellation());var address=0,probe=0;
    try {
      expect(await recovery.stage(() async {if(++address==1)throw const SocketException('reset');return 'ok';}),'ok');
      await expectLater(recovery.stage(() async {probe++;throw const PlaybackFailure('NETWORK_FAILED');}),throwsA(isA<PlaybackFailure>()));
      expect(address,2);expect(probe,1);expect(recovery.retries,1);
    } finally {recovery.close();}
    final strict=ShortRequestRecovery(Cancellation());var calls=0;
    try {await expectLater(strict.stage(() async {calls++;throw const PlaybackFailure('RANGE_FAILED');}),throwsA(isA<PlaybackFailure>()));expect(calls,1);} finally {strict.close();}
  });
  test('deadline distinct from user cancellation, no delayed retry after cancel',() async {
    final deadline=ShortRequestRecovery(Cancellation(),limit:const Duration(milliseconds:20));
    try {await expectLater(deadline.stage(()=>Completer<void>().future),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','PREFLIGHT_TIMEOUT')));}finally{deadline.close();}
    final parent=Cancellation(),cancelled=ShortRequestRecovery(Cancellation());cancelled.close();
    final recovery=ShortRequestRecovery(parent);var calls=0;
    try {await expectLater(recovery.stage(() async {calls++;parent.cancel();throw const SocketException('reset');}),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','CANCELLED')));expect(calls,1);}finally{recovery.close();}
  });
  test('preflight retries interrupted header only, refreshes expired address once',() async {
    final api=ProbeApi(), probe=ProbeReadiness();
    await probe.prepare(api,zip('v'),Cancellation());expect(api.resolves,1);expect(probe.probes,2);
    final expired=ProbeReadiness()..failure='ADDRESS_EXPIRED';final second=ProbeApi();
    await expired.prepare(second,zip('v'),Cancellation());expect(second.resolves,2);expect(expired.probes,2);
  });
  test('address recovery consumes shared retry; verifier cannot stack another retry',() async {
    final api=ProbeApi()..failAddress=true,probe=ProbeReadiness();
    await expectLater(probe.prepare(api,zip('v'),Cancellation()),throwsA(isA<PlaybackFailure>()));
    expect(api.resolves,2);expect(probe.probes,1);
    final strict=ProbeReadiness()..failure='RANGE_FAILED',fresh=ProbeApi();
    await expectLater(strict.prepare(fresh,zip('v'),Cancellation()),throwsA(isA<PlaybackFailure>()));expect(strict.probes,1);expect(fresh.resolves,1);
  });
  test('ZIP pre-submit socket error is retryable and never UNKNOWN or cloud write',() async {
    SharedPreferences.setMockInitialValues({});
    final api=FailedZipHeader(),memory=f.Memory();
    final service=BatchService(await SharedPreferences.getInstance(),api,memory);
    final result=await extractSerialArchives(service,show,[f.archive],Cancellation(),safeBatch:true);
    expect(result.single.state,'RETRYABLE');expect(result.single.failureKind,'ARCHIVE_PRECHECK_NETWORK');
    expect(api.saves,0);expect(api.extracts,0);expect(api.scopes,isEmpty);
  });
  test('known successful submission resumes query, never creates another save',() async {
    final api=QueryFailsOnce(),memory=f.Memory();
    Future<List<ShareFile>> run()=>SerialArchiveAttempts(api,memory).rescue(show,f.archive,Cancellation(),recoveryOnly:false,safeBatch:true);
    await expectLater(run(),throwsA(isA<PlaybackFailure>()));expect(api.saves,1);
    expect(await run(),isNotEmpty);expect(api.saves,1);expect(api.extracts,1);
    expect(await run(),isNotEmpty);expect(api.saves,1);expect(api.extracts,1);
  });
  test('queue retries UNKNOWN through same journal only, never sends save twice',() async {
    final api=a.AttemptsApi()..loseResponse=true,memory=f.Memory(),job=SerialTransferBatch();
    await job.start([f.archive,zip('next')],(file,_) async {
      if(file.id == 'next') api.loseResponse=false;
      await SerialArchiveAttempts(api,memory).rescue(show,file,job.token,recoveryOnly:false,safeBatch:true);
    });
    expect(api.saves,2);expect(api.extracts,1);
    expect(job.attempts[f.archive.identity.id],3);
    expect(job.outcomes[zip('next').identity.id],'COMPLETED');
    expect((memory.data[a.ledgerKey]!['attempts'] as List).length,1);
  });
}
