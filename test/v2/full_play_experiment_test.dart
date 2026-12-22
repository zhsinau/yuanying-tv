import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/providers/watchlist.dart';
import 'package:flauncher/playback/full_play_experiment.dart';
import 'package:flauncher/playback/full_play_range_benchmark.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/resource.dart';

Map<String,dynamic> payload({int duration=8529,String format='mp4',bool accessible=true,int size=4000000000})=>{
  'code':0,'status':200,'data':{'cookie':'MEDIA_SECRET','video_list':[{
    'resolution':'super','accessable':accessible,'trans_status':'finished',
    'video_info':{'url':'https://media.example/video?auth=SIGNED_SECRET','duration':duration,'size':size,'format':format}
  }]}};
class FullTransport extends JsonTransport {
  final paths=<String>[];final bodies=<Map<String,dynamic>>[];
  Map<String,String>? apiHeaders;
  final Map<String,dynamic> value;
  FullTransport(this.value);
  @override
  Future<Map<String,dynamic>> request(Uri uri,{Map<String,dynamic>? body,Map<String,String> headers=const {},
    Cancellation? cancellation,void Function(List<String>)? cookies})async{
    paths.add(uri.path);
    if(uri.path.endsWith('/file/sort'))return {'code':0,'status':200,'data':{'list':[{
      'fid':'personal-file','file_name':'film.mkv','pdir_fid':'0','size':90416675890,'duration':8529
    }]}};
    if(uri.path.endsWith('/file/v2/play')){
      bodies.add(body!);apiHeaders=headers;
      expect(uri.host,'drive-pc.quark.cn');expect(uri.queryParameters,{'pr':'ucpro','fr':'pc'});return value;
    }
    throw StateError('Unexpected endpoint');
  }
}
void main(){
 TestWidgetsFlutterBinding.ensureInitialized();
 setUp(()=>TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
   QuarkShareResolver.platform,(call)async=>call.method=='readQuarkCookies'
     ? ['__pus=ACCOUNT_SECRET; Domain=.quark.cn; Path=/']:true));
 tearDown(()=>TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(QuarkShareResolver.platform,null));
 test('actual resolver request uses authenticated personal list fid, normal POST fields',()async{
   final t=FullTransport(payload());final q=QuarkShareResolver(transport:t);
   final files=await q.experimentalFullPlayDirectory('0',Cancellation());
   expect(files.single.accountOwned,true);
   final r=await q.experimentalFullPlay(files.single,Cancellation());
   expect(r['code'],0);expect(t.bodies.single,{
     'fid':'personal-file','resolutions':'raw,super,high,normal,low','supports':'fmp4'});
   expect(t.apiHeaders!['Cookie'],contains('ACCOUNT_SECRET'));
   expect(t.apiHeaders!['User-Agent'],QuarkShareResolver.ua);
   expect(t.paths.any((p)=>p.contains('save') || p.contains('unarchive') || p.contains('preview')),false);
 });
 test('share fid or fabricated owned fid is rejected before play API',()async{
   final t=FullTransport(payload());final q=QuarkShareResolver(transport:t);
   for(final owned in [false,true]){
     final file=ShareFile(share:const ShareCandidate(shareId:'owned',name:'x'),id:'unknown',parentId:'0',name:'x.mkv',size:90416675890,accountOwned:owned);
     await expectLater(q.experimentalFullPlay(file,Cancellation()),throwsA(isA<PlaybackFailure>()));
   }
   expect(t.paths,isEmpty);
 });
 test('normal API returning 120 seconds stops before download or benchmark, no secret export',()async{
   final t=FullTransport(payload(duration:120,size:33101016));final q=QuarkShareResolver(transport:t);
   final files=await q.experimentalFullPlayDirectory('0',Cancellation());final rows=<Map<String,Object?>>[];
   await FullPlayExperiment(q,Cancellation(),rows.add).run(files.single);
   expect(rows.last['reason'],'NORMAL_PLAY_RETURNED_TRIAL');
   expect(rows.firstWhere((r)=>r['event']=='apiResult')['httpStatus'],200);
   expect(t.paths.any((p)=>p.endsWith('/download')),false);
   final serialized=jsonEncode(rows);
   for(final secret in ['ACCOUNT_SECRET','MEDIA_SECRET','SIGNED_SECRET','https://','personal-file','film.mkv']){
     expect(serialized.contains(secret),false);
   }
 });
 test('explicit parameter error gets one official default correction, not arbitrary combinations',()async{
   final t=FullTransport({'code':400,'status':400,'message':'invalid resolutions parameter'});final q=QuarkShareResolver(transport:t);
   final file=(await q.experimentalFullPlayDirectory('0',Cancellation())).single;
   final rows=<Map<String,Object?>>[];await FullPlayExperiment(q,Cancellation(),rows.add).run(file);
   expect(t.bodies.length,2);expect(t.bodies.last['resolutions'],'low');
   expect(rows.last['reason'],'NORMAL_PLAY_API_REJECTED');
 });
 test('permission denial does not change parameters or bypass access',()async{
   final t=FullTransport({'code':403,'status':403,'message':'access denied'});final q=QuarkShareResolver(transport:t);
   final file=(await q.experimentalFullPlayDirectory('0',Cancellation())).single;
   final rows=<Map<String,Object?>>[];await FullPlayExperiment(q,Cancellation(),rows.add).run(file);
   expect(t.bodies.length,1);expect(rows.last['reason'],'NORMAL_PLAY_API_REJECTED');
 });
 test('full duration transcoding need not have original size; trial is never full',(){
   final full=FullPlayVariant.parse(payload()).single;
   expect(full.full,true);expect(full.direct,true);expect(full.size,isNot(90416675890));
   expect(FullPlayVariant.parse(payload(duration:120)).single.full,false);
   expect(FullPlayVariant.parse(payload(duration:600)).single.full,false);
 });
 test('HLS, DASH, denied and unsafe URL are not direct candidates',(){
   for(final p in [payload(format:'hls'),payload(format:'m3u8'),payload(format:'dash'),payload(accessible:false)]){
     expect(FullPlayVariant.parse(p).single.direct,false);
   }
   final p=payload();p['data']['video_list'][0]['video_info']['url']='http://media.example/a';
   expect(FullPlayVariant.parse(p).single.direct,false);
 });
 test('full root duration cannot legitimize a 120-second video_info',(){
   final p=payload(duration:120);p['data']['duration']=8529;
   expect(FullPlayVariant.parse(p).single.full,false);
 });
 test('cancelled experiment performs no play request',()async{
   final t=FullTransport(payload());final q=QuarkShareResolver(transport:t);
   final file=(await q.experimentalFullPlayDirectory('0',Cancellation())).single;
   final cancel=Cancellation()..cancel();final rows=<Map<String,Object?>>[];
   await FullPlayExperiment(q,cancel,rows.add).run(file);
   expect(t.bodies,isEmpty);expect(rows.last['reason'],'USER_CANCELLED');
 });
 test('same production proxy verifies exact Range bytes and uses 512KiB chunks',()async{
   HttpOverrides.global=null;
   final upstream=await HttpServer.bind(InternetAddress.loopbackIPv4,0);
   final ranges=<String>[];final bytes=Uint8List(512*1024);const total=8*1024*1024;
   final serving=upstream.listen((request)async{
     final h=request.headers.value('range')!;ranges.add(h);final r=ByteRange.parse(h,total);
     request.response.statusCode=206;request.response.headers.set('Content-Range','bytes ${r.start}-${r.end}/$total');
     request.response.contentLength=r.length;request.response.add(bytes.sublist(0,r.length));await request.response.close();
   });
   final media=ResolvedMedia(file:const ShareFile(share:ShareCandidate(shareId:'owned',name:'fixture'),id:'f',parentId:'0',name:'film.mkv',size:total,accountOwned:true),
     upstream:Uri.parse('http://127.0.0.1:${upstream.port}/video'),headers:{},refresh:(_)async=>throw StateError('Not expected'));
   try{
     final result=await FullPlayRangeBenchmark.run('A',media,Cancellation(),(_){},duration:const Duration(seconds:5));
     expect(result['outcome'],'COMPLETE');expect(result['verifiedBytes'],total);expect(result['sinkReadBytes'],total);
     expect(result['completedBlocks'],16);expect(ranges.length,16);expect(PlaybackSession.chunkSize,512*1024);
   }finally{await serving.cancel();await upstream.close(force:true);}
 });
 testWidgets('experiment build performs no idle watch/GC work or preference writes',(tester)async{
   SharedPreferences.setMockInitialValues({'untouched':'value'});
   final preferences=await SharedPreferences.getInstance();
   var accountReads=0;
   TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
     QuarkShareResolver.platform,(call)async{
       if(call.method=='readQuarkCookies'){accountReads++;return ['__pus=ACCOUNT_SECRET'];}
       return true;
     });
   final watch=MovieWatchStateStore(preferences);final list=WatchlistStore(preferences,watch);
   tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
   final controller=PlaybackController(preferences,watch,watchlist:list);
   await tester.pump(const Duration(minutes:5));
   expect(accountReads,0);expect(preferences.getKeys(),{'untouched'});
   controller.dispose();list.dispose();watch.dispose();await tester.pump();
 });
}
