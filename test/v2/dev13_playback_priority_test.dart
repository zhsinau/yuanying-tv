import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/playback_priority.dart';
import 'package:flauncher/playback/pansou.dart';

void main(){
 test('active directory budget excludes admission waits and resumes exactly',(){fakeAsync((time){
  final gate=PlaybackPriority(stopwatch:time.getClock(DateTime(2026)).stopwatch),done=gate.begin();
  for(var i=0;i<3;i++)gate.observe(ready:true,bufferedMs:20000,disrupted:false);
  final clock=DiscoveryClock(priority:gate);time.elapse(const Duration(seconds:1));
  void Function()? first,second;
  gate.inBackground(()=>gate.admit(null)).then((r){first=r;});time.flushMicrotasks();
  gate.inBackground(()=>gate.admit(null)).then((r){second=r;});time.flushMicrotasks();
  time.elapse(const Duration(seconds:45));expect(clock.elapsed,const Duration(seconds:1));
  first!();time.flushMicrotasks();second!();time.elapse(const Duration(seconds:1));
  expect(clock.elapsed,const Duration(seconds:2));done();
 });});
 test('partially consumed source deadline retains its precise remaining budget after playback',(){fakeAsync((time){
  final gate=PlaybackPriority(stopwatch:time.getClock(DateTime(2026)).stopwatch);var expired=false;
  final budget=gate.inBackground(()=>gate.deadline(const Duration(seconds:10),(){expired=true;}));
  time.elapse(const Duration(seconds:3));final done=gate.begin();time.elapse(const Duration(seconds:45));
  expect(expired,false);done();time.elapse(const Duration(seconds:6));expect(expired,false);
  time.elapse(const Duration(seconds:1));expect(expired,true);budget.cancel();
 });});
 test('eight sources retain their budgets while queued behind safe single-background admission',(){fakeAsync((time){
  final gate=PlaybackPriority(stopwatch:time.getClock(DateTime(2026)).stopwatch),release=gate.begin();var finished=0,expired=0;
  for(var i=0;i<3;i++)gate.observe(ready:true,bufferedMs:20000,disrupted:false);
  for(var i=0;i<8;i++)gate.inBackground((){
    final budget=gate.deadline(const Duration(milliseconds:20),(){expired++;});
    gate.withDeadline(budget,()async{
      final done=await gate.admit(Cancellation());
      await Future<void>.delayed(const Duration(milliseconds:10));
      done();budget.cancel();finished++;
    });
  });
  time.flushMicrotasks();time.elapse(const Duration(milliseconds:100));
  expect(finished,8);expect(expired,0);expect(gate.activeBackground,0);release();
 });});
 test('paused and final-error states release nonessential work without inventing buffer',(){fakeAsync((time){
  final gate=PlaybackPriority(stopwatch:time.getClock(DateTime(2026)).stopwatch),done=gate.begin();
  gate.observe(ready:false,bufferedMs:0,disrupted:false,paused:true);expect(gate.protected,false);
  gate.observe(ready:false,bufferedMs:0,disrupted:true);expect(gate.protected,true);
  gate.observe(ready:false,bufferedMs:0,disrupted:true,terminal:true);expect(gate.protected,false);done();
 });});
 test('critical playback blocks new background IO, never essential IO; cancel removes a waiter',(){fakeAsync((time){
  final gate=PlaybackPriority(stopwatch:time.getClock(DateTime(2026)).stopwatch),token=Cancellation();final done=gate.begin();
  var started=false,cancelled=false;
  gate.inBackground(()=>gate.admit(token)).then((release){started=true;release();},onError:(Object e){cancelled=true;});
  time.flushMicrotasks();expect(started,false);
  gate.essential(()=>gate.admit(Cancellation())).then((release){release();});
  time.flushMicrotasks();expect(gate.activeBackground,0);
  token.cancel();time.flushMicrotasks();expect(cancelled,true);expect(started,false);done();
 });});
 test('three real safe-buffer samples resume one background IO; seek immediately protects again',(){fakeAsync((time){
  final gate=PlaybackPriority(stopwatch:time.getClock(DateTime(2026)).stopwatch),done=gate.begin();void Function()? first;var second=false;
  gate.inBackground(()=>gate.admit(Cancellation())).then((r){first=r;});
  for(var i=0;i<2;i++)gate.observe(ready:true,bufferedMs:20000,disrupted:false);
  time.flushMicrotasks();expect(first,isNull);
  gate.observe(ready:true,bufferedMs:20000,disrupted:false);time.flushMicrotasks();expect(first,isNotNull);
  gate.inBackground(()=>gate.admit(Cancellation())).then((r){second=true;r();});
  time.flushMicrotasks();expect(second,false);
  gate.observe(ready:true,bufferedMs:20000,disrupted:true);first!();time.flushMicrotasks();expect(second,false);
  done();time.flushMicrotasks();expect(second,true);expect(gate.activeBackground,0);
 });});
 test('an in-flight request retains ownership across protection; repeated release is harmless',(){fakeAsync((time){
  final gate=PlaybackPriority(stopwatch:time.getClock(DateTime(2026)).stopwatch);void Function()? active;
  gate.inBackground(()=>gate.admit(null)).then((r){active=r;});time.flushMicrotasks();expect(gate.activeBackground,1);
  final done=gate.begin();expect(gate.activeBackground,1);active!();active!();expect(gate.activeBackground,0);done();
 });});
 test('playback waiting does not consume the source discovery timeout',(){fakeAsync((time){
  final gate=PlaybackPriority(stopwatch:time.getClock(DateTime(2026)).stopwatch),done=gate.begin();var expired=false;
  final deadline=gate.inBackground(()=>gate.deadline(const Duration(seconds:10),(){expired=true;}));
  time.elapse(const Duration(seconds:45));expect(expired,false);done();
  time.elapse(const Duration(seconds:9));expect(expired,false);time.elapse(const Duration(seconds:1));expect(expired,true);deadline.cancel();
 });});
 test('lost callbacks have a bounded escape; errors release user playback protection',(){fakeAsync((time){
  final gate=PlaybackPriority(stopwatch:time.getClock(DateTime(2026)).stopwatch);gate.begin();time.elapse(const Duration(seconds:90));expect(gate.protected,false);
  gate.user<void>(()async{throw StateError('fixture');}).catchError((Object _){});
  time.flushMicrotasks();expect(gate.protected,false);
 });});
}
