import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/content_item.dart';
import 'tmdb_mapper.dart';
import '../playback/search_trace.dart';
import '../playback/season_title.dart';

class MetadataCancelled implements Exception {}
class MetadataCancellation {
  bool cancelled=false;
  final _callbacks=<void Function()>[];
  void check(){if(cancelled)throw MetadataCancelled();}
  void Function() attach(void Function() callback){
    if(cancelled){callback();return (){};}
    _callbacks.add(callback);return ()=>_callbacks.remove(callback);
  }
  void cancel(){if(cancelled)return;cancelled=true;for(final c in List.of(_callbacks)){c();}_callbacks.clear();}
}
class MetadataPage {
  final List<ContentItem> items;
  final int page;
  final bool hasMore;
  /// One source failed; shown, but not cached, so the next search asks again.
  final bool partial;
  const MetadataPage(this.items,{this.page=1,this.hasMore=false,this.partial=false});
  Map<String,dynamic> toJson()=>{'items':items.map((e)=>e.toJson()).toList(),'page':page,'hasMore':hasMore};
  factory MetadataPage.fromJson(Map data)=>MetadataPage((data['items'] as List).whereType<Map>().map((e)=>ContentItem.fromJson(Map<String,dynamic>.from(e))).toList(),page:data['page'] as int,hasMore:data['hasMore']==true);
}
MetadataPage mapMetadataSearch(Map<String,dynamic> data,String type,int page) {
  final entries=(data['results'] as List? ?? []).whereType<Map>()
    .where((r)=>r['adult']!=true&&r['id']!=null&&(type!='all'||['movie','tv'].contains(r['media_type'])));
  final items=<ContentItem>[];
  for(final row in entries) {
    var item=TmdbMapper.fromJson(Map<String,dynamic>.from(row),isTv:type=='tv'||type=='variety');
    if(item.title.trim().isEmpty)continue;
    if((type=='variety'||type=='all'&&item.isTv) && ((row['genre_ids'] as List? ?? []).any((g)=>[10764,10767].contains(g)))) {
      item=ContentItem.fromJson({...item.toJson(),'type':'variety','genres':{...item.genres,'综艺'}.toList()});
    }
    items.add(item);
  }
  if(type=='variety')items.sort((a,b)=>(b.contentType=='variety'?1:0).compareTo(a.contentType=='variety'?1:0));
  return MetadataPage(items,page:page,hasMore:page<((data['total_pages'] as num?)?.toInt()??1));
}

/// Douban lists each season of a show; put those first and drop TMDB's
/// whole-series entry for the same show, plus TMDB rows Douban already has.
MetadataPage mergeDoubanFirst(List<ContentItem> douban, MetadataPage? tmdb, int page) {
  if (page > 1 || douban.isEmpty) return tmdb ?? MetadataPage(const [], page: page);
  final bases = {for (final d in douban) if (d.isTv) seasonBaseTitle(d.title) ?? d.title.trim()};
  final keyed = {for (final d in douban) '${d.title.trim()}|${d.year}'};
  final rest = (tmdb?.items ?? const <ContentItem>[]).where((t) =>
      !(t.isTv && bases.contains(t.title.trim())) &&
      !keyed.contains('${t.title.trim()}|${t.year}')).toList();
  return MetadataPage([...douban, ...rest], page: 1, hasMore: tmdb?.hasMore ?? false);
}

/// TMDB and Douban side by side: Douban is asked first and in parallel, a
/// Douban failure never hides TMDB results, and without a TMDB key (a
/// friend's build) Douban alone still answers.
MetadataLookup doubanFirstLookup(MetadataLookup tmdb,
    Future<List<ContentItem>> Function(String query, String type) douban) =>
    (q, type, page, cancel) async {
      var doubanFailed = false;
      Future<List<ContentItem>> safeDouban() async {
        final started = DateTime.now();
        try {
          final found = await douban(q, type).timeout(const Duration(seconds: 4));
          searchTrace('doubanSearch', {'query': q, 'type': type, 'count': found.length,
            'ms': DateTime.now().difference(started).inMilliseconds});
          return found;
        } catch (e) {
          doubanFailed = true;
          searchTrace('doubanSearch', {'query': q, 'type': type, 'error': e.runtimeType.toString(),
            'ms': DateTime.now().difference(started).inMilliseconds});
          return const [];
        }
      }
      final doubanF = page == 1 ? safeDouban() : Future.value(const <ContentItem>[]);
      MetadataPage? t;
      Object? tErr;
      try { t = await tmdb(q, type, page, cancel); }
      on MetadataCancelled { rethrow; }
      catch (e) { tErr = e; }
      final d = await doubanF;
      cancel.check();
      if (t == null && d.isEmpty) {
        // Without a TMDB key Douban is the only source: its refusal is the reason.
        if (doubanFailed && tErr is MetadataFailure && tErr.kind == 'auth') throw const MetadataFailure('douban');
        throw tErr ?? const MetadataFailure('network');
      }
      final merged = mergeDoubanFirst(d, t, page);
      return doubanFailed || t == null
          ? MetadataPage(merged.items, page: merged.page, hasMore: merged.hasMore, partial: true)
          : merged;
    };

class MetadataFailure implements Exception {
  final String kind;
  const MetadataFailure(this.kind);
}
class SearchSuggestion {
  final String title;
  final ContentItem? item;
  const SearchSuggestion(this.title,{this.item});
  String get key=>item?.key??'query:${title.trim().toLowerCase()}';
}
abstract class SuggestionProvider {
  bool get unavailable;
  Future<List<String>> suggest(String query,MetadataCancellation cancellation);
  void dispose(){}
}
class IqiyiSuggestion implements SuggestionProvider {
  final HttpClient _client=HttpClient()..connectionTimeout=const Duration(seconds:2)..maxConnectionsPerHost=2;
  final Future<Map<String,dynamic>> Function(Uri,MetadataCancellation)? readOverride;
  DateTime? _cooldown;
  IqiyiSuggestion({this.readOverride});
  @override bool get unavailable=>_cooldown!=null&&DateTime.now().isBefore(_cooldown!);
  static List<String> parse(Map data){
    if(data['code']!='A00000')throw const MetadataFailure('suggestion');
    final seen=<String>{};
    return (data['data'] as List? ?? []).whereType<Map>().map((e)=>e['name']).whereType<String>()
      .map((e)=>e.trim()).where((e)=>e.isNotEmpty&&e.length<=80 &&
        !RegExp(r'免费全集|电影完整版|点击观看|免费观看|免费在线播放').hasMatch(e)&&seen.add(e.toLowerCase())).take(20).toList();
  }
  @override Future<List<String>> suggest(String query,MetadataCancellation cancellation) async {
    if(unavailable)throw const MetadataFailure('cooldown');
    final uri=Uri.https('suggest.video.iqiyi.com','/',{'if':'mobile','key':query});
    if(readOverride!=null)return parse(await readOverride!(uri,cancellation));
    cancellation.check();
    HttpClientRequest? request;
    final detach=cancellation.attach(()=>request?.abort(MetadataCancelled()));
    try {
      final data=await (() async {
        request=await _client.getUrl(uri);if(cancellation.cancelled){request!.abort(MetadataCancelled());}cancellation.check();
        request!.headers.set(HttpHeaders.acceptHeader,'application/json');
        final response=await request!.close();
        if([401,403,429].contains(response.statusCode)){
          final retry=int.tryParse(response.headers.value('retry-after')??'');
          final date=DateTime.tryParse(response.headers.value('retry-after')??'');
          DateTime? httpDate;try{httpDate=HttpDate.parse(response.headers.value('retry-after')??'');}catch(_){}
          final until=date??httpDate??DateTime.now().add(Duration(seconds:retry??600));
          _cooldown=until.isAfter(DateTime.now())?until:DateTime.now().add(const Duration(minutes:10));
          await response.drain<void>();throw const MetadataFailure('restricted');
        }
        if(response.statusCode!=200){await response.drain<void>();throw const MetadataFailure('suggestion');}
        final text=await utf8.decoder.bind(response).join();cancellation.check();
        if(text.length>300000)throw const MetadataFailure('suggestion');
        return Map<String,dynamic>.from(jsonDecode(text));
      })().timeout(const Duration(seconds:2),onTimeout:(){request?.abort();throw const MetadataFailure('timeout');});
      final names=parse(data);
      searchTrace('metadataSuggestion',{'provider':'iqiyi','query':query,'count':names.length,'titles':names,'state':'SUCCESS'});
      return names;
    } finally {detach();}
  }
  @override void dispose()=>_client.close(force:true);
}

enum MetadataSearchState { empty,searching,results,zeroResult,authRequired,doubanUnavailable,networkError,offlineCache }
typedef MetadataLookup=Future<MetadataPage> Function(String,String,int,MetadataCancellation);
class MetadataSearchController extends ChangeNotifier {
  final MetadataLookup lookup;
  final SuggestionProvider provider;
  final SharedPreferences preferences;
  final List<SearchSuggestion> Function(String,String) local;
  String query='',type;
  List<ContentItem> items=[];
  List<SearchSuggestion> suggestions=[];
  MetadataSearchState state=MetadataSearchState.empty;
  bool loadingMore=false,hasMore=false,suggestionUnavailable=false;
  int page=0,_revision=0;
  Timer? _searchTimer,_suggestTimer;
  MetadataCancellation? _searchCancel,_suggestCancel;
  bool _disposed=false;
  final _pending=<String,Future<MetadataPage>>{};
  MetadataSearchController({required this.lookup,required this.provider,required this.preferences,required this.local,this.type='movie'});
  bool get enabled=>preferences.getBool('metadata.suggestion.enabled')??true;
  void _notify(){if(!_disposed)notifyListeners();}
  String _key(String q,int p)=>'metadata.search.v3:${jsonEncode([type=='all'?'all+variety':type,q.toLowerCase(),p])}';
  bool current(int rev)=>!_disposed&&rev==_revision;
  void setQuery(String value,{bool immediate=false}) {
    value=value.trimLeft();if(value==query&&!immediate)return;
    if(value==query&&state==MetadataSearchState.searching)return;
    query=value;_revision++;_pending.clear();_searchTimer?.cancel();_suggestTimer?.cancel();_searchCancel?.cancel();_suggestCancel?.cancel();
    items=[];page=0;hasMore=false;loadingMore=false;suggestionUnavailable=false;
    suggestions=local(query,type).take(20).toList();
    if(query.trim().isEmpty){state=MetadataSearchState.empty;_notify();return;}
    state=MetadataSearchState.searching;_notify();final rev=_revision;
    final automatic=RegExp(r'[\u3400-\u9fff]').hasMatch(query)||query.trim().length>=2;
    if(automatic||immediate){
      if(immediate){unawaited(_search(rev,1));}else{_searchTimer=Timer(const Duration(milliseconds:300),()=>_search(rev,1));}
    }else{state=MetadataSearchState.empty;_notify();}
    if(automatic&&enabled&&provider.unavailable){suggestionUnavailable=true;_notify();}
    if(automatic&&enabled&&!provider.unavailable)_suggestTimer=Timer(const Duration(milliseconds:400),()=>_suggest(rev));
  }
  void setType(String value){if(type==value)return;type=value;state=MetadataSearchState.empty;setQuery(query,immediate:true);}
  void refreshLocal(){suggestions=local(query,type).take(20).toList();_notify();}
  Future<void> _suggest(int rev) async {
    final token=MetadataCancellation();_suggestCancel=token;final asked=query.trim();
    try{
      final names=await provider.suggest(asked,token).timeout(const Duration(seconds:3),onTimeout:(){token.cancel();throw const MetadataFailure('timeout');});
      if(!current(rev)||token.cancelled)return;
      final locals=local(asked,type);final seen=locals.map((e)=>e.title.toLowerCase()).toSet();
      suggestions=[...locals,...names.where((s)=>seen.add(s.toLowerCase())).map((s)=>SearchSuggestion(s))].take(20).toList();_notify();
    }catch(_){if(current(rev)){suggestionUnavailable=true;_notify();}}
  }
  Future<void> loadMore() async {if(hasMore&&!loadingMore)await _search(_revision,page+1);}
  Future<void> _search(int rev,int targetPage) async {
    final asked=query.trim(),key=_key(asked,targetPage),askedType=type;
    final token=MetadataCancellation();_searchCancel=token;
    Map? cached;
    try{cached=jsonDecode(preferences.getString(key)??'null') as Map?;}catch(_){}
    if(cached!=null){try{
      final saved=DateTime.parse(cached['saved']);final old=MetadataPage.fromJson(cached);
      if(current(rev)&&DateTime.now().difference(saved)<const Duration(days:7)){
        _apply(old,targetPage);state=MetadataSearchState.offlineCache;_notify();
        if(DateTime.now().difference(saved)<const Duration(hours:24)){state=items.isEmpty?MetadataSearchState.zeroResult:MetadataSearchState.results;_notify();return;}
      }
    }catch(_){}}
    if(targetPage>1){loadingMore=true;_notify();}
    try{
      final future=_pending.putIfAbsent(key,()=>lookup(asked,askedType,targetPage,token));
      final result=await future.timeout(const Duration(seconds:5),onTimeout:(){token.cancel();throw const MetadataFailure('timeout');});
      if(!current(rev)||token.cancelled)return;
      _apply(result,targetPage);state=items.isEmpty?MetadataSearchState.zeroResult:MetadataSearchState.results;
      // A failed preference write cannot turn a successful search into failure.
      if(!result.partial)try {
        await preferences.setString(key,jsonEncode({...result.toJson(),'saved':DateTime.now().toUtc().toIso8601String()}));
        final keys=preferences.getStringList('metadata.search.keys.v3')??[];keys.remove(key);keys.add(key);
        while(keys.length>100){await preferences.remove(keys.removeAt(0));}
        await preferences.setStringList('metadata.search.keys.v3',keys);
      }catch(_){}
      searchTrace('metadataSearch',{'query':asked,'type':askedType,'page':targetPage,'count':result.items.length,'state':'SUCCESS'});
    }catch(e){
      if(!current(rev))return;
      final kind=e is MetadataFailure?e.kind:'network';
      state=items.isNotEmpty?MetadataSearchState.offlineCache:kind=='auth'?MetadataSearchState.authRequired:kind=='douban'?MetadataSearchState.doubanUnavailable:MetadataSearchState.networkError;
      searchTrace('metadataSearch',{'query':asked,'type':askedType,'state':kind});
    }finally{_pending.remove(key);if(current(rev)){loadingMore=false;_notify();}}
  }
  void _apply(MetadataPage result,int targetPage){
    final seen=<String>{};items=[if(targetPage>1)...items,...result.items].where((i)=>seen.add(i.key)).toList();page=targetPage;hasMore=result.hasMore;
  }
  void pause(){_revision++;_pending.clear();if(state==MetadataSearchState.searching)state=items.isEmpty?MetadataSearchState.empty:MetadataSearchState.results;_searchTimer?.cancel();_suggestTimer?.cancel();_searchCancel?.cancel();_suggestCancel?.cancel();loadingMore=false;}
  @override void dispose(){_disposed=true;pause();provider.dispose();super.dispose();}
}
