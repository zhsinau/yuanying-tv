import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
const movie=ContentItem(id:'movie:1',isTv:false,title:'fixture',overview:'',date:'2026',providerIds:{'tmdb':'1'});
void main(){
 test('trusted provider alias enrichment cannot resurrect a hidden movie',()async{
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),store=MovieWatchStateStore(prefs);
  const old=ContentItem(id:'douban:2',isTv:false,title:'fixture',overview:'',date:'2026',providerIds:{'douban':'2'});
  const enriched=ContentItem(id:'douban:2',isTv:false,title:'fixture',overview:'',date:'2026',providerIds:{'douban':'2','tmdb':'1'});
  await store.record(profileId:'dad',item:old,positionMs:399000,durationMs:1000000,resourceId:'A');
  final lease=await store.beginContinuePlayback('dad',old);await store.hideContinue('dad',old);
  await store.record(profileId:'dad',item:enriched,positionMs:400000,durationMs:1000000,resourceId:'A');
  await store.acceptContinuePlayback('dad',enriched,lease);
  expect(store.continuing('dad'),isEmpty);expect(MovieWatchStateStore(prefs).isContinueHidden('dad',enriched),true);
 });

 test('hide persists, preserves checkpoint, stale lease cannot restore; new actual play can',()async{
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance();final store=MovieWatchStateStore(prefs);
  await store.record(profileId:'dad',item:movie,positionMs:399000,durationMs:1000000,resourceId:'A');
  final old=await store.beginContinuePlayback('dad',movie);await store.hideContinue('dad',movie);
  expect(store.continuing('dad'),isEmpty);expect(store.getForMovie('dad',movie)!.positionMs,399000);
  await store.acceptContinuePlayback('dad',movie,old);expect(store.isContinueHidden('dad',movie),true);
  final restarted=MovieWatchStateStore(prefs);expect(restarted.isContinueHidden('dad',movie),true);
  final fresh=await restarted.beginContinuePlayback('dad',movie);expect(restarted.continuing('dad'),isEmpty);
  await restarted.acceptContinuePlayback('dad',movie,fresh);expect(restarted.continuing('dad').length,1);
  expect(restarted.isContinueHidden('mom',movie),false);
 });
 test('TV and variety use independent work and profile visibility without deleting progress',()async{
  SharedPreferences.setMockInitialValues({});final store=MovieWatchStateStore(await SharedPreferences.getInstance());
  const tv=ContentItem(id:'1',title:'TV',isTv:true,overview:'',date:'2026');
  const variety=ContentItem(id:'1',title:'variety',isTv:true,kind:'variety',overview:'',date:'2026');
  await store.hideContinue('dad',tv);expect(store.isContinueHidden('dad',variety),false);
  await store.hideContinue('dad',variety);expect(store.isContinueHidden('mom',variety),false);
 });

}
