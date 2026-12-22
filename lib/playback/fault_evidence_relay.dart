import 'dart:async';
import 'package:flutter/services.dart';

/// Low-volume summaries and key events, never raw URLs/messages. Native side
/// owns durable files and the cross-app fault notification capability.
class FaultEvidenceRelay {
  static const compiledEnabled=bool.fromEnvironment('AUTO_FAULT_EVIDENCE');
  final bool enabled;
  final List<Map<String,dynamic>> _key=[];
  final Map<String,Map<String,int>> _groups={};
  final Map<String,int> _sampleCounts={};
  final List<Map<String,dynamic>> _samples=[];
  Timer? _timer;
  bool _sending=false,_closed=false;
  int dropped=0,sendFailures=0;
  static const channel=MethodChannel('ltv/playback');
  static const blocks={'block_queued','worker_start','upstream_attempt','upstream_headers','block_verified','cache_commit','block_complete','block_wait','cache_hit','block_not_completed'};
  FaultEvidenceRelay({this.enabled=compiledEnabled});
  void record(Map<String,dynamic> row){
    if(!enabled||_closed)return;
    final event=row['event'] as String;
    final session=row['session'];
    if(session is! String)return;
    if(blocks.contains(event)||(event=='upstream_failure'&&row['kind']=='CANCELLED')){
      if(!_groups.containsKey(session)&&_groups.length>=4){dropped++;return;}
      final counts=_groups.putIfAbsent(session,()=>{});
      counts[event]=(counts[event]??0)+1;
      if(event=='cache_commit')counts['committedBytes']=(counts['committedBytes']??0)+(row['bytes'] as int? ??0);
      if(row['elapsedMs'] is int && event=='block_complete'){
        final ms=row['elapsedMs'] as int;
        final key=ms<500?'latencyLt500':ms<1000?'latencyLt1000':ms<2500?'latencyLt2500':ms<5000?'latencyLt5000':ms<10000?'latencyLt10000':'latencyGe10000';
        counts[key]=(counts[key]??0)+1;
      }
      final key='$session:$event';
      if((_sampleCounts[key]??0)<2&&_samples.length<24){_sampleCounts[key]=(_sampleCounts[key]??0)+1;_samples.add({...row,'coverage':'BOUNDED_BLOCK_SAMPLE'});}
    }else{
      if(_key.length>=64){_key.removeAt(0);dropped++;}
      _key.add(row);
    }
    _timer??=Timer(const Duration(seconds:5),(){_timer=null;unawaited(flush());});
  }
  Future<void> flush() async {
    if(!enabled||_sending)return;
    _sending=true;
    final rows=[..._key,..._samples];_key.clear();_samples.clear();_sampleCounts.clear();
    for(final group in _groups.entries){rows.add({'event':'block_summary','session':group.key,'time':DateTime.now().millisecondsSinceEpoch,'coverage':'AGGREGATED','relayDropped':dropped,'relaySendFailures':sendFailures,'flushIntervalMs':5000,...group.value});}
    _groups.clear();
    try{if(rows.isNotEmpty){final ok=await channel.invokeMethod<bool>('evidenceBatch',rows).timeout(const Duration(seconds:3));if(ok!=true)throw StateError('evidence-not-accepted');}}
    catch(_){sendFailures++;dropped+=rows.length;}
    finally{_sending=false;if(!_closed&&(_key.isNotEmpty||_groups.isNotEmpty))_timer??=Timer(const Duration(seconds:1),(){_timer=null;unawaited(flush());});}
  }
  Future<void> close()async{_closed=true;_timer?.cancel();await flush();}
}
