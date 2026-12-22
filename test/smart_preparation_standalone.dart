import '../lib/playback/smart_preparation.dart';
int checks=0;
void check(bool b){checks++;if(!b)throw StateError('assertion failed');}
SmartCandidate c(String file,{String slot='23',String label='4K DV 高码',int size=6000000000,bool zip=false})=>SmartCandidate(source:'a',file:file,slot:slot,label:label,bytes:size,seconds:3000,codec:'hevc',state:EvidenceState.verified,zip:zip);
void main(){
 final low=c('low',label:'4K 低码',size:1300000000),hi=c('high');
 check(SmartSelector.select([low,hi])['23']!.selected.file=='high');
 check(SmartSelector.select([c('z',zip:true),c('v')])['23']!.selected.file=='v');
 check(SmartSelector.select([c('dv',size:2000000000),c('hdr',label:'4K HDR 高码',size:8000000000)])['23']!.selected.file=='hdr');
 final p=SmartPreparationPlan(id:'p',account:'a',content:'show',target:'19');
 check(!p.watch.record(session:'s',total:299999,valid:true));check(p.watch.record(session:'s',total:300000,valid:true));check(!p.watch.record(session:'s',total:300000,valid:true));
 check(!p.watch.record(session:'s',total:3600000,valid:false));check(p.watch.activeMs==300000);
 p.tasks['20']='UNKNOWN';p.media['19']='fid';check(p.pending(['19','20','21','22']).join(',')=='21,22');
 final restored=SmartPreparationPlan.fromJson(p.toJson());check(restored.watch.confirmed);check(restored.tasks['20']=='UNKNOWN');
 restored.switchSource();check(!restored.accepts('a',1));check(!restored.accepts('other',2));
 check(SmartRefresh.due(now:DateTime(2026),missing:true));check(!SmartRefresh.due(now:DateTime(2026),complete:true,satisfied:true));
 print('smart preparation core: $checks assertions passed');
}
