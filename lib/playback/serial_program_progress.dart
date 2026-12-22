import 'dart:convert';
import '../models/content_item.dart';
import 'serial_progress.dart';

String serialProgramKey(String profile, String content) => jsonEncode([profile, content]);

/// Program navigation metadata, not a second authority for episode watched state.
class SerialProgramState {
  final String profile, contentKey, lastEpisodeKey;
  final ContentItem item;
  final String? bindingIdentity, completionKey, lastResourceId;
  final DateTime? playedAt;
  final int revision;
  final bool hidden, active;
  const SerialProgramState({required this.profile,required this.contentKey,required this.item,
    required this.lastEpisodeKey,this.bindingIdentity,this.completionKey,this.playedAt,this.lastResourceId,
    this.revision=0,this.hidden=false,this.active=false});
  String get key=>serialProgramKey(profile,contentKey);
  Map<String,dynamic> toJson()=>{'key':key,'profile':profile,'contentKey':contentKey,'item':item.toJson(),
    'lastEpisodeKey':lastEpisodeKey,'bindingIdentity':bindingIdentity,'completionKey':completionKey,'lastResourceId':lastResourceId,
    'playedAt':playedAt?.toIso8601String(),'revision':revision,'hidden':hidden,'active':active};
  factory SerialProgramState.fromJson(Map value) {
    final item=ContentItem.fromJson(Map<String,dynamic>.from(value['item']));
    if(value['profile'] is! String || value['contentKey']!=item.key || value['key']!=serialProgramKey(value['profile'],item.key)
      || value['revision'] is! int || value['revision']<0 || value['hidden'] is! bool || value['active'] is! bool
      || value['lastEpisodeKey'] is! String) throw const FormatException('Invalid program state');
    final episode=jsonDecode(value['lastEpisodeKey']);
    if(episode is! List || episode.length!=4 || episode[0]!=value['profile'] || episode[1]!=item.key || episode[2]!='tv') throw const FormatException('Program episode identity mismatch');
    return SerialProgramState(profile:value['profile'],contentKey:item.key,item:item,lastEpisodeKey:value['lastEpisodeKey'],
      bindingIdentity:value['bindingIdentity'],completionKey:value['completionKey'],lastResourceId:value['lastResourceId'],playedAt:DateTime.tryParse(value['playedAt'] ?? ''),
      revision:value['revision'],hidden:value['hidden'],active:value['active']);
  }
}

class SerialProgramContinuation {
  final SerialProgramState state;
  final String? targetKey;
  final String label;
  final bool finished;
  const SerialProgramContinuation(this.state,this.targetKey,this.label,{this.finished=false});
}

/// Only a verified native Douban detail count for an unambiguous single subject.
int? trustedSerialTotal(ContentItem item) {
  final p=item.popularity,id=item.providerIds['douban'];
  if(item.contentType!='tv' || item.originProvider!='douban' || id==null || item.key!='douban:$id'
    || p['episodeCountSubject']!=id || p['episodeCountSource']!='douban-detail:episodes_count'
    || RegExp(r'第[一二三四五六七八九十\d]+季|[上下]部|特别篇|特別篇|特别版|特別版|season\s*\d|part\s*\d|special',caseSensitive:false).hasMatch(item.title)) return null;
  final n=int.tryParse(p['totalEpisodes'] ?? '');
  return n!=null && n>0 && n<=5000 ? n:null;
}

List<Object?>? plainSerialSlot(String key) {
  try {
    final data=jsonDecode(key),slot=data[3];
    if(slot is List && slot.length==5 && slot[0]=='episode' && (slot[1]==null || (slot[1] is int && slot[1]>0))
      && slot[2] is int && slot[2]>0 && slot[3]==null && slot[4]==null) return List<Object?>.from(slot);
  } catch(_) {}
  return null;
}

SerialProgramContinuation resolveSerialContinuation(SerialProgramState state,
    {required bool Function(String) watched,required Iterable<SerialProgressContext> available,
    required int? positionMs}) {
  final last=plainSerialSlot(state.lastEpisodeKey),completed=watched(state.lastEpisodeKey);
  if(!completed) return SerialProgramContinuation(state,state.lastEpisodeKey,
    '${last==null?'继续观看':'第${last[2]}集'}${positionMs==null?'':' · ${Duration(milliseconds:positionMs).toString().split('.').first}'}');
  final candidates=available.where((c)=>c.profile==state.profile && c.contentKey==state.contentKey && c.logical)
    .map((c)=>(c,plainSerialSlot(c.key))).where((row)=>row.$2!=null && last!=null && row.$2![1]==last[1]).toList();
  final total=trustedSerialTotal(state.item);
  if(last!=null && last[1]==1 && total==last[2] && state.completionKey==state.lastEpisodeKey
    && !candidates.any((c)=>(c.$2![2] as int)>total!)) {
    return SerialProgramContinuation(state,null,'已完成',finished:true);
  }
  if(last!=null) {
    var next=(last[2] as int)+1;
    for(var i=0;i<candidates.length;i++,next++) {
      final candidate=candidates.where((c)=>c.$2![2]==next).firstOrNull;
      if(candidate==null) break;
      if(!watched(candidate.$1.key)) return SerialProgramContinuation(state,candidate.$1.key,'第$next集 · 待播放');
    }
  }
  return SerialProgramContinuation(state,null,last==null?'已观看 · 查看选集':'已看到第${last[2]}集 · 查看选集');
}
