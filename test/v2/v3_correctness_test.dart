import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/pooled_transport.dart';
import 'package:flauncher/providers/variety_youtube.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/models/content_item.dart';
SmartCandidate c(String id,String label,int bytes,{bool zip=false,int seconds=2700,String codec='hevc'})=>SmartCandidate(source:id,file:id,slot:'1:10',label:label,width:3840,bytes:bytes,seconds:seconds,codec:codec,zip:zip,state:EvidenceState.verified);
class Store extends FeedStorage {Map<String,dynamic>? data;@override Future<Map<String,dynamic>?> read(String p,String k)async=>data;@override Future<void> write(String p,String k,Map<String,dynamic> d)async{data=d;}}
class Empty extends PooledJsonTransport {@override Future<String> text(Uri uri,{Map<String,dynamic>? body,Map<String,String> headers=const{},Cancellation? cancellation,void Function(List<String>)? cookies})async=>'var ytInitialData = {};';}
void main(){
 test('30% anchored cohorts obey examples and ZIP ties',(){
  String winner(List<SmartCandidate> rows)=>SmartSelector.select(rows)['1:10']!.selected.file;
  expect(winner([c('dv','4K DV',6000000000),c('hdr','4K HDR',7000000000)]),'dv');
  expect(winner([c('dv','4K DV',6000000000),c('hdr','4K HDR',10000000000)]),'hdr');
  expect(winner([c('dv','4K DV',2000000000),c('sdr','4K SDR',8000000000)]),'sdr');
  expect(winner([c('zip','4K DV',6000000000,zip:true),c('video','4K DV',6000000000)]),'video');
  expect(winner([c('dv','4K DV',6000000000,seconds:0),c('hdr','4K HDR',10000000000)]),'dv');
 });
 test('all pairs/triples and permutations use a single immutable context',(){
  final rows=[c('a','4K HDR',3000000000),c('b','4K SDR',15000000000),c('c','4K SDR 高码',15000000000,codec:'avc'),c('d','4K DV',12000000000)];
  final bands=SmartSelector.volumeBands(rows);
  for(final a in rows)for(final b in rows){expect(SmartSelector.compareIn(bands,a,b).sign,-SmartSelector.compareIn(bands,b,a).sign);for(final z in rows)if(SmartSelector.compareIn(bands,a,b)>0&&SmartSelector.compareIn(bands,b,z)>0)expect(SmartSelector.compareIn(bands,a,z),greaterThan(0));}
  final baseline=SmartSelector.select(rows)['1:10']!;final expected=[baseline.selected.file,...baseline.backups.map((v)=>v.file)];
  for(var i=0;i<100;i++){final shuffled=[...rows]..shuffle(Random(i));final v=SmartSelector.select(shuffled)['1:10']!;expect([v.selected.file,...v.backups.map((v)=>v.file)],expected);}
 });
 test('golden historical candidates retain all sources and logical coverage',skip:File('docs/v3/golden-dev10.json').existsSync()?false:'recorded samples are not published',(){
  final cases=jsonDecode(File('docs/v3/golden-dev10.json').readAsStringSync()) as List;
  final comparisons=<Map>[];
  for(final sample in cases){final rows=(sample['candidates'] as List).map((v)=>SmartCandidate.fromJson(v)).toList(),out=SmartSelector.select((sample['candidates'] as List).map((v)=>SmartCandidate.fromJson(v)));expect(out.keys.toSet(),(sample['old'] as Map).keys.toSet());
   for(final e in out.entries)expect([e.value.selected,...e.value.backups].length,rows.where((v)=>v.slot==e.key).length);
   if(sample['case']=='jiajinchai-real-snapshot')for(final e in out.entries)expect(e.value.selected.file,sample['old'][e.key]['main']);
   comparisons.add({'case':sample['case'],'new':{for(final e in out.entries)e.key:{'main':e.value.selected.file,'backups':e.value.backups.map((c)=>c.file).toList()}},'old':sample['old']});
  }
  print('V3_GOLDEN_DIFF '+jsonEncode(comparisons));
 });
 test('YouTube empty success keeps persistent saved directory across reopen',()async{
  final store=Store()..data={'checked':'2020-01-01','items':[const VarietyVideo('fixture','节目 第1期','UC883KJNurPvauCdi_2DppXw',3600).toJson()]};
  const work=ContentItem(id:'show',title:'节目',date:'2026',overview:'',kind:'variety',isTv:true);
  final reader=VarietyYouTube(storage:store,transport:Empty());expect((await reader.discover(work,force:true)).length,1);reader.dispose();
  final reopened=VarietyYouTube(storage:store,transport:Empty());expect((await reopened.cached(work)).length,1);reopened.dispose();
 });
}
