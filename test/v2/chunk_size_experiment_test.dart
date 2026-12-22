import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/playback_diagnostic.dart';
import 'rolling_prefetch_test.dart' as fx;

void main(){
 test('both builds preserve rolling; compile gate selects only approved chunk sizes',(){
  const large=bool.fromEnvironment('PLAYBACK_2MIB_CHUNKS');
  expect(PlaybackSession.chunkSize,large?2097152:524288);
  expect(PlaybackSession.rollingPrefetchEnabled,true);
  expect(PassiveStageProbe.compiledEnabled,false);
 });
 test('unaligned local range crosses the configured chunk boundary in order',()async{
  final c=PlaybackSession.chunkSize,f=fx.RollingFixture(blocks:4);await f.init();
  try{
   final b=await f.read('bytes=${c-101}-${c+997}');expect(b.length,1099);
   expect(b.take(101).every((v)=>v==0),true);expect(b.skip(101).every((v)=>v==1),true);
  }finally{await f.close();}
 });
 test('partial final block validates, caches and returns exactly the file extent',()async{
  final c=PlaybackSession.chunkSize,f=fx.RollingFixture(blocks:3,tailTrim:PlaybackSession.chunkSize-137);await f.init();
  try{
   final b=await f.read('bytes=${2*c-23}-${f.size-1}');expect(b.length,160);
   expect(b.take(23).every((v)=>v==1),true);expect(b.skip(23).every((v)=>v==2),true);
   final again=await f.read('bytes=${2*c-23}-${f.size-1}');expect(again,b);
   expect(f.calls.values.every((n)=>n==1),true);
  }finally{await f.close();}
 });
 test('1.8MB container tail has the documented size-derived seek classification',()async{
  final f=fx.RollingFixture(blocks:128);await f.init();
  try{
   f.s.seek(0);final before=f.s.acceptanceSnapshot()['generation'];
   final b=await f.read('bytes=${f.size-1803136}-${f.size-1}');expect(b.length,1803136);
   final isTail=1803136<=2*PlaybackSession.chunkSize;
   expect(f.s.acceptanceSnapshot()['generation'],before+(isTail?0:1));
   expect(b.last,127%251);
  }finally{await f.close();}
 });
 test('cache remains bounded across a full window and a distant seek',()async{
  final c=PlaybackSession.chunkSize,cap=256*1024*1024,n=256*1024*1024~/PlaybackSession.chunkSize;
  final f=fx.RollingFixture(blocks:n+8);await f.init();
  try{
   f.s.prefetchFrom(0);await fx.until(()=>f.ended,seconds:50);expect(f.calls.length,n);
   f.s.seek(n*c);f.s.prefetchFrom(n*c);
   await fx.until(()=>f.calls.length==n+8&&f.probe.supplySnapshot!()['pfAnyRunning']==0,seconds:15);
   expect(f.s.acceptanceSnapshot()['cacheBytes'],lessThanOrEqualTo(cap));
   final b=await f.read('bytes=${n*c}-${(n+1)*c-1}');expect(b.length,c);expect(b.first,n%251);expect(b.last,n%251);
   expect(f.calls[n],1);
  }finally{await f.close();}
 });
}
