import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'episode_binding.dart';
import 'resource.dart';
import '../models/content_item.dart';

/// User-selected stable file reference, never a CDN URL or automatic search winner.
class ManualResourcePreference {
  final SharedPreferences preferences;
  const ManualResourcePreference(this.preferences);
  String _key(String account,String profile,String work)=>'manual-resource-v1:${jsonEncode([account,profile,work])}';
  ShareFile? read(String account,String profile,String work) {
    try {
      final raw=jsonDecode(preferences.getString(_key(account,profile,work)) ?? 'null');
      if(raw is! Map || raw['schema']!=1 || raw['file'] is! Map)return null;
      final f=deserializeSerialFile(raw['file'],ShareCandidate.fromJson(Map<String,dynamic>.from(raw['file']['share'])));
      return f.isVideo ? f : null;
    } catch(_){return null;}
  }
  /// Strong provider aliases only. Legacy exact keys remain readable; no title join.
  ShareFile? readForMovie(String account,String profile,ContentItem movie,{ContentItem? historical}) {
    if(movie.contentType!='movie')return null;
    Map<String,String> ids(ContentItem item)=>{for(final p in ['tmdb','douban'])
      if((item.providerIds[p] ?? '').trim().isNotEmpty)p:item.providerIds[p]!.trim()};
    final known=ids(movie);
    if(historical!=null && historical.contentType=='movie') {
      final old=ids(historical);
      if(old.keys.any((p)=>known[p]==old[p]) && !old.keys.any((p)=>known.containsKey(p) && known[p]!=old[p])) known.addAll(old);
    }
    final found=<({ShareFile file,int selected})>[];
    for(final key in preferences.getKeys().where((k)=>k.startsWith('manual-resource-v1:'))) {
      try {
        final scope=jsonDecode(key.substring('manual-resource-v1:'.length));
        if(scope is! List || scope.length!=3 || scope[0]!=account || scope[1]!=profile || scope[2] is! String)continue;
        final work=scope[2] as String,raw=jsonDecode(preferences.getString(key)!);
        if(raw is! Map || raw['schema']!=1)continue;
        final candidate=<String,String>{};
        if(raw['providerIds'] is Map) for(final p in ['tmdb','douban']) {
          final v=raw['providerIds'][p];if(v is String && v.trim().isNotEmpty)candidate[p]=v.trim();
        }
        final tmdb=RegExp(r'^tmdb:(?:movie:)?(\d+)$').firstMatch(work);
        final douban=RegExp(r'^douban:(\d+)$').firstMatch(work);
        if(tmdb!=null && candidate.containsKey('tmdb') && candidate['tmdb']!=tmdb[1])continue;
        if(douban!=null && candidate.containsKey('douban') && candidate['douban']!=douban[1])continue;
        if(tmdb!=null)candidate.putIfAbsent('tmdb',()=>tmdb[1]!);
        if(douban!=null)candidate.putIfAbsent('douban',()=>douban[1]!);
        if(candidate.keys.any((p)=>known.containsKey(p) && known[p]!=candidate[p]))continue;
        final shared=candidate.keys.any((p)=>known[p]==candidate[p]);
        final historicalKey=historical!=null && historical.key==work && ids(historical).keys.any((p)=>known[p]==ids(historical)[p]);
        if(work!=movie.key && !shared && !historicalKey)continue;
        final file=read(account,profile,work);if(file==null)continue;
        found.add((file:file,selected:raw['selectedAt'] is int?raw['selectedAt']:0));
      } catch(_){/* Corrupt optional preference cannot claim a work identity. */}
    }
    if(found.isEmpty)return null;
    found.sort((a,b)=>b.selected.compareTo(a.selected));
    final top=found.where((r)=>r.selected==found.first.selected).toList();
    if(top.any((r)=>!sameFile(top.first.file,r.file)))return null;
    return top.first.file;
  }
  Future<void> save(String account,String profile,String work,ShareFile file,{ContentItem? movie}) async {
    if(!file.isVideo || account.isEmpty) return;
    var stamp=DateTime.now().microsecondsSinceEpoch;
    for(final key in preferences.getKeys().where((k)=>k.startsWith('manual-resource-v1:'))) {
      try {final scope=jsonDecode(key.substring('manual-resource-v1:'.length)),raw=jsonDecode(preferences.getString(key)!);
        if(scope is List && scope.length==3 && scope[0]==account && scope[1]==profile && raw is Map && raw['selectedAt'] is int && raw['selectedAt']>=stamp)stamp=raw['selectedAt']+1;
      } catch(_) {}
    }
    if(!await preferences.setString(_key(account,profile,work),jsonEncode({'schema':1,'file':serializeSerialFile(file),
      'selectedAt':stamp,if(movie?.contentType=='movie')'providerIds':{for(final p in ['tmdb','douban']) if(movie!.providerIds[p]!=null)p:movie.providerIds[p]}}))) throw StateError('Resource preference save failed');
  }
  static bool sameFile(ShareFile old,ShareFile fresh)=>old.identity.id==fresh.identity.id &&
    old.share.checkKey==fresh.share.checkKey && old.parentId==fresh.parentId && old.name==fresh.name &&
    old.size>0 && old.size==fresh.size && old.accountOwned==fresh.accountOwned && fresh.isVideo &&
    (old.modified==null || fresh.modified==null || old.modified==fresh.modified);
}
