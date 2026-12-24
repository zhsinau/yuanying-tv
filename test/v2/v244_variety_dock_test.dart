import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/app.dart';
import 'package:flauncher/providers/dock_service.dart';
import 'package:flauncher/providers/content_feed.dart';
import 'package:flauncher/providers/douban_feed.dart';
import 'package:flauncher/widgets/discovery_filters.dart';

class CaptureClient extends PublicJsonClient {
  Uri? last;
  @override Future<Map<String,dynamic>> get(Uri uri,{required String referer}) async {
    last=uri; return {'items':[{'id':'1','title':'综艺节目','year':'2026'}], 'total':1};
  }
}
void main(){
  test('Favorite apps have no fixed limit and keep their order',()async{
    SharedPreferences.setMockInitialValues({'minimal_home_dock_packages_v1':['app3','app1']});
    final prefs=await SharedPreferences.getInstance(), dock=DockService(prefs);
    final apps=List.generate(20,(i)=>App(packageName:'app$i',name:'App$i',version:'1',hidden:false));
    expect(dock.apps(apps).map((a)=>a.packageName),['app3','app1']);
    await dock.save(apps.reversed.map((a)=>a.packageName).toList());
    expect(DockService(prefs).apps(apps).map((a)=>a.packageName),apps.reversed.map((a)=>a.packageName));
  });
  test('Variety filters use TV recommendation tags with paging and variety identity',()async{
    final client=CaptureClient(),api=DoubanFeedApi(client:CaptureClient());
    final captured=DoubanFeedApi(client:client);
    final result=await captured.fetch(const FeedRequest('filters',{'type':'综艺','genre':'脱口秀','region':'中国大陆','era':'2020年代','score':'7','sort':'S'}),2);
    expect(client.last!.path,'/rexxar/api/v2/tv/recommend');
    expect(client.last!.queryParameters['tags'],'综艺,脱口秀,中国大陆,2020年代');
    expect(client.last!.queryParameters['start'],'20');
    expect(client.last!.queryParameters['score_range'],'7,10');
    expect(result.items.single.contentType,'variety');
    expect(api.provider,'douban');
  });
  testWidgets('Variety filter exposes relevant genres and applies selection', (tester)async{
    await tester.binding.setSurfaceSize(const Size(960,540));
    Map<String,String>? applied;
    await tester.pumpWidget(MaterialApp(home:Builder(builder:(context)=>Scaffold(body:TextButton(onPressed:()async{
      applied=await showDialog<Map<String,String>>(context:context,builder:(_)=>const DiscoveryFilters(provider:'douban',initial:{},column:'variety'));
    },child:const Text('打开'))))));
    await tester.tap(find.text('打开'));await tester.pumpAndSettle();
    expect(find.text('真人秀'),findsOneWidget);expect(find.text('脱口秀'),findsOneWidget);
    expect(find.text('科幻'),findsNothing);
    await tester.tap(find.text('脱口秀'));await tester.pump();
    await tester.tap(find.text('应用'));await tester.pumpAndSettle();
    expect(applied!['genre'],'脱口秀');
    await tester.binding.setSurfaceSize(null);
  });
}
