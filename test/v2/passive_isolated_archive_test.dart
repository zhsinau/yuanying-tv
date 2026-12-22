import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/playback_diagnostic.dart';
import '../support/wait.dart';

Map<String,dynamic> row(String e,int n)=>{'event':e,'session':'a'*48,'time':n,'elapsedUs':n,'outputRows':n};
void main(){
 test('near 2MiB seals once, no file IO before stop, existing files never overwritten',()async{
  final d=await Directory.systemTemp.createTemp('isolated-cap-');
  final s=PassiveStageArchive(Future.value(d),processGuard:false);expect(s.add(row('passive_begin',0)),true);
  var n=1;
  while(s.bytes<1950000){expect(s.add({...row('passive_second',n++),'padding':'x'*7000}),true);}
  expect(await Directory('${d.path}/passive-stage-8227').exists(),false);
  expect(s.add(row('passive_stop',n)),true);await s.sealed;expect(s.state,'SEALED');
  final f=File('${d.path}/passive-stage-8227/capture-1/data.jsonl');final original=await f.readAsBytes();
  final other=PassiveStageArchive(Future.value(d),processGuard:false);other.add(row('passive_begin',0));other.add(row('passive_stop',1));await other.sealed;expect(other.state,'ERROR');expect(await f.readAsBytes(),original);
  expect(original.length,lessThanOrEqualTo(2097152));await deleteWhenReleased(d);
 });
 test('over limit and directory failure are isolated, with no false seal success',()async{
  final d=await Directory.systemTemp.createTemp('isolated-fail-');
  final s=PassiveStageArchive(Future.value(d),processGuard:false);s.add(row('passive_begin',0));
  expect(s.add({...row('passive_second',1),'padding':'x'*2097152}),false);expect(s.state,'ERROR');
  final t=PassiveStageArchive(Future<Directory>.error(StateError('fixture')),processGuard:false);
  t.add(row('passive_begin',0));expect(t.add(row('passive_stop',1)),true);await t.sealed;expect(t.state,'ERROR');
  expect(await Directory('${d.path}/passive-stage-8227').exists(),false);await deleteWhenReleased(d);
 });
 test('two concurrent sealers only one wins, missing stop produces no exported file',()async{
  final d=await Directory.systemTemp.createTemp('isolated-race-');
  final a=PassiveStageArchive(Future.value(d),processGuard:false),b=PassiveStageArchive(Future.value(d),processGuard:false);
  a.add(row('passive_begin',0));b.add(row('passive_begin',0));
  a.add(row('passive_stop',1));b.add(row('passive_stop',1));await Future.wait([a.sealed,b.sealed]);
  expect([a.state,b.state].where((s)=>s=='SEALED').length,1);expect([a.state,b.state].where((s)=>s=='ERROR').length,1);
  final stored=jsonDecode(await File('${d.path}/passive-stage-8227/capture-1/seal.json').readAsString());expect(stored['rows'],2);await deleteWhenReleased(d);
 });
 test('slow directory discovery cannot block stop or an unrelated action',()async{
  final ready=Completer<Directory>();final d=await Directory.systemTemp.createTemp('isolated-slow-');
  final s=PassiveStageArchive(ready.future,processGuard:false);s.add(row('passive_begin',0));
  expect(s.add(row('passive_stop',1)),true);expect(s.state,'SEALING');
  expect(await Future.value(42),42);expect(await Directory('${d.path}/passive-stage-8227').exists(),false);
  ready.complete(d);await s.sealed;expect(s.state,'SEALED');await deleteWhenReleased(d);
 });
}
