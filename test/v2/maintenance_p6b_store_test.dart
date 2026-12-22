import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/manual_resource_preference.dart';
import 'package:flauncher/playback/resource.dart';
import 'v244_episodic_test.dart' show file;
const movie=ContentItem(id:'movie:1',isTv:false,title:'fixture',overview:'',date:'2026',providerIds:{'tmdb':'1'});
void main(){
 test('manual stable resource is account/profile/work scoped; no URL; identity change rejected',()async{
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance(),store=ManualResourcePreference(prefs),a=file('01.mkv',id:'a');
  await store.save('account','dad','work',a);
  expect(store.read('account','dad','work')!.identity.id,a.identity.id);
  expect(store.read('other','dad','work'),isNull);expect(store.read('account','mom','work'),isNull);expect(store.read('account','dad','other'),isNull);
  expect(ManualResourcePreference.sameFile(a,file('01.mkv',id:'b')),false);
  expect(ManualResourcePreference.sameFile(a,file('01.mkv',id:'a',size:1)),false);
  expect(ManualResourcePreference.sameFile(a,a),true);
  await store.save('account','dad','work',file('audio.mp3'));expect(store.read('account','dad','work')!.id,'a');
  expect(prefs.getKeys().where((k)=>k.startsWith('manual-resource')).length,1);
 });
}
