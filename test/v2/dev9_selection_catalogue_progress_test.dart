import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/variety_catalogue.dart';
import 'package:flauncher/playback/preparation_progress.dart';
SmartCandidate c(int ep,{required String label,required int bytes,String source='normal',int seconds=3000,String codec='hevc'})=>SmartCandidate(source:source,file:'$source:$ep',slot:'1:$ep',label:label,bytes:bytes,codec:codec,seconds:seconds,state:EvidenceState.verified);
void main(){
 test('26 promotes clear DV improvement, 27-30 retain their identities and versions',(){
 final old=c(26,label:'4K SDR 高码',bytes:(1.35*1073741824).round());
 final dv=c(26,label:'4K DV',bytes:(5.51*1073741824).round(),source:'dv');
 final current={for(var i=26;i<=30;i++)'1:$i':i==26?old:c(i,label:'4K DV 高码',bytes:6000000000)};
 final chosen=SmartSelector.select([...current.values,dv],existing:current);
 expect(chosen['1:26']!.selected.file,dv.file);expect(chosen['1:26']!.backups.map((c)=>c.file),contains(old.file));
 for(var i=27;i<=30;i++)expect(chosen['1:$i']!.selected.file,current['1:$i']!.file);
 });
 test('size alone and minor DV preference cannot churn satisfactory HDR',(){final hdr=c(1,label:'4K HDR',bytes:6000000000);final large=c(1,label:'4K SDR',bytes:12000000000,source:'large',codec:'',seconds:0);expect(SmartSelector.materialUpgrade(large,hdr),false);final dv=c(1,label:'4K DV',bytes:6100000000,source:'dv');expect(SmartSelector.materialUpgrade(dv,hdr),false);});
 test('date aliases need explicit issue bridge and preserve every source',(){final names=['节目 第1期 20260901.mkv','节目 20260901.mkv','节目 第1期.mkv'];final g=VarietyEpisode.groups(names,VarietyEpisode.parse);expect(g.length,1);expect(g.values.single.length,3);});
 test('same date alone and ambiguous issue bridge do not merge',(){final rows=['节目 20260901.mkv','节目 第1期.mkv'];expect(VarietyEpisode.groups(rows,VarietyEpisode.parse).length,2);final more=[...rows,'节目 20260901 第1期.mkv','节目 20260901 第2期.mkv'];expect(VarietyEpisode.groups(more,VarietyEpisode.parse).length,3);});
 test('whole, parts and extras keep separate identities after date bridge',(){final rows=['节目 第1期 20260901.mkv','节目 20260901.mkv','节目 第1期上 20260901.mkv','节目 20260901上.mkv','节目 第1期加更 20260901.mkv','节目 20260901加更.mkv'];final g=VarietyEpisode.groups(rows,VarietyEpisode.parse);expect(g.length,3);expect(g.values.every((v)=>v.length==2),true);final visible=VarietyEpisode.visible(g.keys,(key)=>VarietyEpisode.parse(g[key]!.first),more:false);expect(visible.length,1);});
 test('incremental index groups additional named source without losing original',(){final old=['节目 第2期 20260908.mkv','节目 20260908.mkv'];final updated=[...old,'节目 第3期 20260915.mkv'];final g=VarietyEpisode.groups(updated,VarietyEpisode.parse);expect(g.length,2);expect(g.values.expand((x)=>x).toSet(),updated.toSet());});
 test('unresolved resources are not merged merely by the same display title',(){expect(VarietyEpisode.groups(['未知文件.mkv','未知文件.mkv'],VarietyEpisode.parse).length,2);});
 test('estimated UI is monotonic under95 until actual readiness and survives restore timestamp',(){final start=DateTime.utc(2026,11,3);var last=0;for(var sec=0;sec<10000;sec++){final n=PreparationProgress.estimate(start,start.add(Duration(seconds:sec)),ready:false);expect(n,greaterThanOrEqualTo(last));expect(n,lessThanOrEqualTo(95));last=n;}expect(PreparationProgress.estimate(DateTime.parse(start.toIso8601String()),start.add(const Duration(seconds:180)),ready:false),inInclusiveRange(89,94));expect(PreparationProgress.estimate(start,start,ready:true),100);expect(PreparationProgress.estimate(null,start,ready:false),0);});
}
