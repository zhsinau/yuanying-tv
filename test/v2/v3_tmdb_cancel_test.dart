import 'dart:async';import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/providers/discovery_service.dart';import 'package:flauncher/providers/metadata_search.dart';import 'package:flauncher/playback/pooled_transport.dart';
void main(){
 test('actual TMDB adapter body cancellation preserves independent request and pool reuse',()async{
  final server=await HttpServer.bind(InternetAddress.loopbackIPv4,0),started=Completer<void>();
  server.listen((r)async{if(r.uri.queryParameters['query']=='blocked'){r.response.write('{"results":[');await r.response.flush();if(!started.isCompleted)started.complete();}else{r.response.write('{"results":[],"page":1,"total_pages":1}');await r.response.close();}});
  final api=TmdbApi(endpoint:Uri.parse('http://127.0.0.1:${server.port}'));final token=MetadataCancellation();
  try{final pending=api.searchMetadata('blocked','tv',1,'fixture',token),check=expectLater(pending,throwsA(isA<MetadataCancelled>()));await started.future;final healthy=api.searchMetadata('good','tv',1,'fixture',MetadataCancellation());token.cancel();await check.timeout(const Duration(seconds:1));expect((await healthy).items,isEmpty);expect((await api.searchMetadata('again','tv',1,'fixture',MetadataCancellation())).items,isEmpty);}finally{api.close();await server.close(force:true);}
 });
 test('connection factory still pending: cancel returns promptly, late connection cannot publish',()async{
  final server=await HttpServer.bind(InternetAddress.loopbackIPv4,0),factory=Completer<ConnectionTask<Socket>>();var arrived=0;server.listen((r){arrived++;r.response.close();});
  final transport=PooledJsonTransport(clientFactory:()=>HttpClient()..connectionFactory=((_,__,___)=>factory.future));
  final api=TmdbApi(endpoint:Uri.parse('http://127.0.0.1:${server.port}'),transport:transport),t=MetadataCancellation();
  try{final pending=api.searchMetadata('late','tv',1,'fixture',t);final check=expectLater(pending,throwsA(isA<MetadataCancelled>()));await Future<void>.delayed(const Duration(milliseconds:20));t.cancel();await check.timeout(const Duration(seconds:1));factory.complete(await Socket.startConnect(InternetAddress.loopbackIPv4,server.port));await Future<void>.delayed(const Duration(milliseconds:30));expect(arrived,0);}finally{api.close();await server.close(force:true);}
 });
 test('deadline aborts slow headers, and 401/403 stay authentication failures',()async{
  final server=await HttpServer.bind(InternetAddress.loopbackIPv4,0);server.listen((r){if(r.uri.queryParameters['query']=='auth'){r.response.statusCode=403;r.response.close();}});
  final transport=PooledJsonTransport(timeout:const Duration(milliseconds:50),authenticationStatuses:const{401,403}),api=TmdbApi(endpoint:Uri.parse('http://127.0.0.1:${server.port}'),transport:transport);
  try{await expectLater(api.searchMetadata('slow','tv',1,'fixture',MetadataCancellation()),throwsA(predicate((e)=>e is DiscoveryFailure && e.kind=='network')));await expectLater(api.searchMetadata('auth','tv',1,'fixture',MetadataCancellation()),throwsA(predicate((e)=>e is DiscoveryFailure && e.kind=='credentials')));}finally{api.close();await server.close(force:true);}
 });
}
