import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/content_item.dart';
import 'metadata_search.dart';

/// A user-created snapshot only. Loading never creates a file or scans caches.
class LocalMetadataIndex extends ChangeNotifier {
  final Future<Directory> Function() directory;
  final Future<void> Function(File,String)? writeOverride;
  List<Map<String,dynamic>> _entries=[];
  bool exists=false,busy=false,loaded=false;
  String? error;
  bool _disposed=false;
  Future<void>? _initializing;
  LocalMetadataIndex({Future<Directory> Function()? directory,this.writeOverride}):directory=directory??getApplicationSupportDirectory;
  int get count=>_entries.length;
  void _notify(){if(!_disposed)notifyListeners();}
  Future<File> _file() async=>File('${(await directory()).path}/metadata-local-index-v1.json');
  Future<void> initialize()=>_initializing??=() async {
    try{final file=await _file();if(await file.exists()){
      final data=jsonDecode(await file.readAsString());
      if(data is Map&&data['schema']==1&&data['entries'] is List){
        _entries=[];
        for(final raw in (data['entries'] as List).whereType<Map>()) {
          try{
            final row=Map<String,dynamic>.from(raw);
            final item=ContentItem.fromJson(Map<String,dynamic>.from(row['item']));
            if(item.title.trim().isEmpty)continue;
            for(final field in ['names','pinyin','initials'])row[field]=(row[field] as List).cast<String>();
            _entries.add(row);
          }catch(_){}
        }
        exists=true;
      }else{error='索引格式不支持，请重建';}
    }}catch(_){error='索引读取失败，请重建';}finally{loaded=true;_notify();}
  }();
  static String normalize(String text)=>text.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]',unicode:true),'');
  static Future<(Map,Map)> dictionary() async=>(jsonDecode(await rootBundle.loadString('assets/resolver_pinyin.json')) as Map,jsonDecode(await rootBundle.loadString('assets/resolver_pinyin_phrases.json')) as Map);
  static List<String> syllables(String text,Map chars,Map phrases){
    final result=<String>[];
    for(var i=0;i<text.length;){
      bool matched=false;
      for(var n=(text.length-i).clamp(0,16);n>=2;n--){
        final phrase=phrases[text.substring(i,i+n)];
        if(phrase is List){result.addAll(phrase.cast<String>());i+=n;matched=true;break;}
      }
      if(!matched){final c=text[i];if(RegExp(r'[\p{L}\p{N}]',unicode:true).hasMatch(c))result.add('${chars[c]??c}'.toLowerCase());i++;}
    }
    return result;
  }
  Future<void> rebuild(Iterable<ContentItem> candidates) async {
    if(busy)return;busy=true;error=null;_notify();
    try{
      await initialize();final dict=await dictionary();final unique=<String,ContentItem>{};
      for(final item in candidates){
        if(!['movie','tv','variety'].contains(item.contentType)||item.title.trim().isEmpty)continue;
        unique.update(item.key,(old)=>old.fillMissing(item),ifAbsent:()=>item);
        if(unique.length>=2000)break;
      }
      if(unique.isEmpty)throw const MetadataFailure('emptyIndex');
      final entries=<Map<String,dynamic>>[];
      for(final item in unique.values){
        final names={item.title,item.originalTitle,...item.trustedAliases}.where((s)=>s.trim().isNotEmpty).toList();
        final tokens=names.map((n)=>syllables(n,dict.$1,dict.$2)).toList();
        entries.add({'item':item.toJson(),'names':names.map(normalize).toList(),
          'pinyin':tokens.map((e)=>normalize(e.join())).toList(),
          'initials':tokens.map((e)=>normalize(e.map((s)=>s[0]).join())).toList()});
      }
      final file=await _file();final body=jsonEncode({'schema':1,'built':DateTime.now().toUtc().toIso8601String(),'entries':entries});
      if(writeOverride!=null){await writeOverride!(file,body);}else{
        await file.parent.create(recursive:true);final staging=File('${file.path}.tmp');await staging.writeAsString(body,flush:true);
        // rename replaces only this derived snapshot, after serialization succeeds.
        await staging.rename(file.path);
      }
      _entries=entries;exists=true;
    }catch(_){error='建立索引失败，原索引已保留';}finally{busy=false;_notify();}
  }
  Future<void> delete() async {
    if(busy)return;busy=true;error=null;_notify();
    try{final f=await _file();if(await f.exists())await f.delete();_entries=[];exists=false;}
    catch(_){error='删除索引失败，请重试';}finally{busy=false;_notify();}
  }
  List<SearchSuggestion> suggest(String input,String type){
    final query=normalize(input);if(query.isEmpty)return [];
    final matches=<({ContentItem item,int score})>[];
    for(final row in _entries){
      final item=ContentItem.fromJson(Map<String,dynamic>.from(row['item']));
      if(type=='movie'&&item.isTv||type=='tv'&&!item.isTv)continue;
      final names=(row['names'] as List).cast<String>(),pinyin=(row['pinyin'] as List).cast<String>(),initials=(row['initials'] as List).cast<String>();
      int score=0;
      if(names.contains(query)){score=100;}else if(names.any((s)=>s.startsWith(query))){score=90;}
      else if(pinyin.any((s)=>s.startsWith(query))){score=80;}
      else if(initials.any((s)=>s.startsWith(query))){score=75;}
      else if(names.any((s)=>s.contains(query))){score=60;}
      if(type=='variety'&&item.contentType=='variety')score+=score>0?5:0;
      if(score>0)matches.add((item:item,score:score));
    }
    matches.sort((a,b)=>b.score.compareTo(a.score));return matches.take(6).map((r)=>SearchSuggestion(r.item.title,item:r.item)).toList();
  }
  /// Read only the known metadata cache namespaces, on explicit Build/Rebuild.
  Future<List<ContentItem>> availableSnapshot(SharedPreferences preferences,Iterable<ContentItem> loadedItems) async {
    final result=<ContentItem>[...loadedItems];
    void parse(Map data){
      final raw=[if(data['item'] is Map)data['item'],...(data['items'] as List? ?? [])];
      for(final row in raw.whereType<Map>()){
        try{final i=ContentItem.fromJson(Map<String,dynamic>.from(row));if(['movie','tv','variety'].contains(i.contentType))result.add(i);}catch(_){}
      }
    }
    final root=await directory();
    final discovery=Directory('${root.path}/discovery');
    if(await discovery.exists())for(final name in ['trending','topRated','nowPlaying','popularTv']){
      final f=File('${discovery.path}/$name.json');if(await f.exists())try{parse(jsonDecode(await f.readAsString()));}catch(_){}
    }
    final feeds=Directory('${root.path}/provider-feeds-v1/douban');
    if(await feeds.exists()){
      final files=await feeds.list(followLinks:false).where((e)=>e is File&&e.path.endsWith('.json')).take(80).toList();
      for(final f in files)try{if((await f.stat()).size<=2000000)parse(jsonDecode(await (f as File).readAsString()));}catch(_){}
    }
    for(final key in preferences.getStringList('metadata.search.keys.v1')??<String>[]){
      if(!key.startsWith('metadata.search.v1:'))continue;
      try{parse(jsonDecode(preferences.getString(key)??'{}'));}catch(_){}
    }
    try{final w=jsonDecode(preferences.getString('watchlist.v243')??'{}');for(final row in (w['movies'] as Map? ?? {}).values.whereType<Map>())parse(row);}catch(_){}
    return result;
  }
  @override void dispose(){_disposed=true;super.dispose();}
}
