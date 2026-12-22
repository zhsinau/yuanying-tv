import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/models/content_item.dart';
class TrailerService extends DiscoveryService {
  int calls = 0;
  @override bool get hasCredential => true;
  @override Future<ContentItem> enrich(ContentItem item) async {
    calls++;
    return ContentItem.fromJson({...item.toJson(), 'providerIds': {'tmdb':'123','youtubeTrailer':'abcdefghijk'}, 'overview':'Other synopsis','ratings':[{'provider':'TMDB','value':8.0}]});
  }
}
void main() {
 test('native detail trailer enrichment preserves identity synopsis and rating', () async {
   final service=TrailerService();
   const item=ContentItem(id:'douban:1',isTv:false,title:'忘却之岛',originalTitle:'Forgotten Island',overview:'Native synopsis',date:'2026-09-25',providerIds:{'douban':'1'},ratings:[ContentRating('Douban',7.6)]);
   final result=await service.trailerDetail(item);
   expect(result.providerIds['youtubeTrailer'],'abcdefghijk');
   expect(result.providerIds['tmdb'],isNull);
   expect(result.originProvider,'douban');
   expect(result.overview,item.overview);
   expect(result.nativeRating!.value,7.6);
   await service.trailerDetail(result);
   expect(service.calls,1);
   service.dispose();
 });
}
