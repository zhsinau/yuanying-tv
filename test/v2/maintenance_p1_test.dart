import 'dart:async';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/serial_directory_supplement.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'v244_episodic_test.dart' show show,share,file;
EpisodeSourceBinding folder(String fid,int count,{bool complete=true,List<ShareFile> dirs=const []})=>EpisodeSourceBinding(
 contentKey:show.key,kind:'tv',share:share,directoryFid:fid,directoryPath:'/$fid',complete:complete,
 snapshot:[for(var i=1;i<=count;i++)EpisodeSnapshotFile(file('S01E${i.toString().padLeft(2,'0')}.mkv',id:'$fid-$i')),for(final d in dirs)EpisodeSnapshotFile(d)]);
ShareFile dir(String fid)=>file(fid,id:fid,directory:true);
void main(){
 test('default soft deadline20 stops new directories but retains completed in-flight listing',(){
  fakeAsync((clock){var calls=0;List<EpisodeSourceBinding>? result;
   SerialDirectorySupplement(read:(_,fid,path,t,pages)async {
    calls++;await Future<void>.delayed(const Duration(seconds:21));return SerialDirectoryListing([],complete:true);
   }).collect([folder('0',40,dirs:[dir('a'),dir('b')])],Cancellation(),Stopwatch()..start()).then((r)=>result=r);
   clock.flushMicrotasks();clock.elapse(const Duration(seconds:21));clock.flushMicrotasks();expect(calls,1);expect(result!.length,2);
  });
 });
 test('eight complete directories share one global count budget',()async{
  var calls=0;await SerialDirectorySupplement(read:(_,__,___,____,_____)async{calls++;return SerialDirectoryListing([],complete:true);})
   .collect([folder('0',0,dirs:[for(var i=0;i<12;i++)dir('dir$i')])],Cancellation(),Stopwatch()..start());expect(calls,8);
 });

 test('root complete40 plus incomplete200 retains all and original green recommendation',()async{
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance();
  final root=folder('0',40,dirs:[dir('large')]),large=folder('large',200,complete:false);
  late SerialContentController model;
  model=SerialContentController(show,EpisodeBindingStore(prefs,profile:'dad'),read:(_,__,___,____)async=>throw StateError('unused'),search:(_,__)async=>[],
   progressiveSearch:(_,t,append)async{
    append(root);model.baselineSearchCandidates=[root];
    return SerialDirectorySupplement(read:(_,fid,path,token,pages)async=>SerialDirectoryListing(large.snapshot.map((r)=>r.file).toList(),complete:false)).collect([root],t,Stopwatch()..start());
   });
  await model.discover();
  expect(model.candidates.map((b)=>b.identity),containsAll([root.identity,large.identity]));
  expect(model.recommendedIdentity,root.identity);expect(model.bindings.first.snapshot.length,41);
  expect(model.candidates.first.directoryFid,'large');model.dispose();
 });
 test('shared8 directory16 page budget, depth2, no cross-directory merge',()async{
  var calls=0,reserved=0;
  final root=folder('0',15,dirs:[for(var i=0;i<10;i++)dir('d$i')]);
  final out=await SerialDirectorySupplement(read:(_,fid,path,t,pages)async{
   calls++;reserved+=pages;
   return SerialDirectoryListing(folder(fid,200,complete:false).snapshot.map((r)=>r.file).toList(),complete:false);
  }).collect([root],Cancellation(),Stopwatch()..start());
  expect(calls,4);expect(reserved,16);expect(out.length,5);expect(out.first.snapshot.length,25);
 });
 test('complete directories refund unused reserved pages; wrapper reaches depth2 only',()async{
  final seen=<String>[];
  final out=await SerialDirectorySupplement(read:(_,fid,path,t,pages)async{
   seen.add(fid);return SerialDirectoryListing([dir('$fid-child'),...folder(fid,30).snapshot.map((r)=>r.file)],complete:true);
  }).collect([folder('0',0,dirs:[dir('d')])],Cancellation(),Stopwatch()..start());
  expect(seen,['d','d-child']);expect(out.length,3);expect(out.last.complete,true);
 });
 test('failure preserves original and later directories; roots with videos still explored',()async{
  final root=folder('0',40,dirs:[dir('bad'),dir('good')]);
  final out=await SerialDirectorySupplement(read:(_,fid,path,t,pages)async{
   if(fid=='bad')throw StateError('offline');return SerialDirectoryListing(folder(fid,47).snapshot.map((r)=>r.file).toList(),complete:true);
  }).collect([root],Cancellation(),Stopwatch()..start());
  expect(out.map((b)=>b.directoryFid),['0','good']);expect(out.first, same(root));
 });
 test('hard deadline returns roots even if IO ignores cancellation; late result stays private',(){
  fakeAsync((clock){final late=Completer<SerialDirectoryListing>();List<EpisodeSourceBinding>? out;
   final root=folder('0',2,dirs:[dir('slow')]);
   SerialDirectorySupplement(read:(_,__,___,____,_____)=>late.future,absoluteLimit:const Duration(seconds:1)).collect([root],Cancellation(),Stopwatch()..start()).then((r)=>out=r);
   clock.flushMicrotasks();clock.elapse(const Duration(seconds:1));clock.flushMicrotasks();expect(out!.length,1);
   late.complete(SerialDirectoryListing(folder('slow',30).snapshot.map((r)=>r.file).toList(),complete:true));clock.flushMicrotasks();expect(out!.length,1);
  });
 });
 test('exit or generation cancellation cannot publish late supplement',()async{
  final token=Cancellation(),late=Completer<SerialDirectoryListing>();final root=folder('0',2,dirs:[dir('d')]);
  final task=SerialDirectorySupplement(read:(_,__,___,____,_____)=>late.future).collect([root],token,Stopwatch()..start());
  token.cancel();expect((await task).length,1);late.complete(SerialDirectoryListing([],complete:true));
 });
}
