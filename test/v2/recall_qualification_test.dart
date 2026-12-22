import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/candidate_qualification.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/search_identity.dart';
import 'package:flauncher/providers/tmdb_mapper.dart';
List<dynamic> fixture(String name)=>jsonDecode(File('test/v2/fixtures/$name.json').readAsStringSync());
ContentItem movie(Map t)=>ContentItem(id:'test:${t['title']}',isTv:false,title:t['title'],originalTitle:t['original']??'',overview:'',date:'${t['year']}');
List<ShareFile> files(Map row)=>[for(final f in row['files'])ShareFile(share:ShareCandidate(shareId:row['shareHash']??'test',name:row['source']??'',source:row['provider']??''),id:'${row['files'].indexOf(f)}',parentId:'0',name:f['file_name']??'',size:(f['size'] as num? ??0).toInt(),duration:(f['duration'] as num? ??0).toDouble(),path:f['path'],directory:f['dir']==true)];
void main(){
 TestWidgetsFlutterBinding.ensureInitialized();
 test('real Phase A recall and Phase8 negative qualification corpus',()async{
  await ContextQualifier.load();final rows=fixture('phaseA_recall'),results=<Map<String,dynamic>>[];
  for(final row in rows){final m=movie(row['target']);final fs=files(row);
   for(var i=0;i<fs.length;i++){final q=ContextQualifier.qualify(m,fs[i],fs,corroboratingDurations:(row['anchors'] as List).map((d)=>(d as num).toDouble()));
    final state=CandidateQualification.classify(m,fs[i],fs,q,confirmedDurations:(row['anchors'] as List).map((d)=>(d as num).toDouble()));
    results.add({'target':m.title,'provider':row['provider'],'filename':fs[i].name,'path':fs[i].path,'share':row['shareHash'],'identity':q.identity,'main':q.main,'confidence':q.confidence,'quality':q.tier,'disposition':state.name,'reasons':q.reasons,'before':row['expected'][i]['confidence']});
   }
  }
  final fn=<Map<String,dynamic>>[];
  for(final f in fixture('phaseA_FN')){final match=results.firstWhere((r)=>r['target']==f['target']&&r['provider']==f['provider']&&r['filename']==f['raw_filename']);fn.add(match);expect(match['disposition'],isNot('rejected'),reason:match.toString());}
  final negatives=<Map<String,dynamic>>[],saved=fixture('phase8_qualification');
  for(final c in fixture('phase8_controls')){final r=saved[int.parse(c['record_index'])];final m=movie(r['target']);final fs=files({...r,'files':[for(final f in r['files']){...f,'file_name':f['file_name']??''}]});final f=fs[int.parse(c['file_index'])];final q=ContextQualifier.qualify(m,f,fs);final state=CandidateQualification.classify(m,f,fs,q);negatives.add({'case':c['case'],'label':c['label'],'target':m.title,'filename':f.name,'confidence':q.confidence,'disposition':state.name});expect(q.hq,false,reason:c.toString());if(c['label']!='LOW_QUALITY'){expect(q.confirmed,false,reason:c.toString());expect(state,CandidateDisposition.rejected,reason:c.toString());}}
  final path=Directory('../research/v242_rebalance');path.createSync(recursive:true);
  File('${path.path}/qualification_results.json').writeAsStringSync(jsonEncode({'files':results,'false_negatives':fn,'controls':negatives}));
 });
 test('synthetic semantic characters, conflicting year/episode/foreign feature cannot auto-confirm',()async{
  await ContextQualifier.load();final results=<Map<String,dynamic>>[];
  for(final row in fixture('phaseA_synthetic')){final m=movie({'title':row['title'],'year':2026});final path=row['path'] as String;final f=ShareFile(share:ShareCandidate(shareId:'synthetic',name:m.title),id:'f',parentId:'0',name:path.split('/').last,path:path,size:23000000000,duration:7116);final q=ContextQualifier.qualify(m,f,[f],corroboratingDurations:[7117]);final state=CandidateQualification.classify(m,f,[f],q,confirmedDurations:[7117]);results.add({'target':m.title,'path':path,'confidence':q.confidence,'disposition':state.name,'identity':q.identity});expect(q.confirmed,false,reason:path);}
  File('../research/v242_rebalance/synthetic_results.json').writeAsStringSync(jsonEncode(results));
 });
 test('trusted metadata aliases are query stages and identity evidence, never provider-derived truth',()async{
  await ContextQualifier.load();final m=TmdbMapper.fromJson({'id':123,'title':'我的挚爱杀手','original_title':'My Dearest Assassin','release_date':'2026-05-07','alternative_titles':{'titles':[{'title':'血爱杀手','iso_3166_1':'CN'}]}});
  expect(SearchIdentity.queries(m),['我的挚爱杀手','血爱杀手','My Dearest Assassin']);expect(ContentItem.fromJson(m.toJson()).trustedAliases,contains('血爱杀手'));
  for(final name in ['血爱杀手.2026.2160p.WEB-DL.mkv','My.Dearest.Assassin.2026.2160p.WEB-DL.mkv']){final f=ShareFile(share:const ShareCandidate(shareId:'alias',name:'血爱杀手 2026'),id:'f',parentId:'0',name:name,size:20000000000,duration:7200);expect(ContextQualifier.qualify(m,f,[f]).confirmed,true);}
  for(final name in ['血爱杀手.2025.2160p.mkv','血海杀手.2026.2160p.mkv','My.Other.Assassin.2026.2160p.mkv','血爱杀手.S01E01.2160p.mkv']){final f=ShareFile(share:const ShareCandidate(shareId:'alias',name:'血爱杀手 2026'),id:'f',parentId:'0',name:name,size:20000000000,duration:7200);expect(ContextQualifier.qualify(m,f,[f]).confirmed,false,reason:name);}
 });
}
