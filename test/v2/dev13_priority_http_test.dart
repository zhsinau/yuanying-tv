import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/playback_priority.dart';
import 'package:flauncher/playback/pooled_transport.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';

void main(){
 test('real loopback HTTP admits essential requests, defers background without consuming transport timeout, and cancels a waiting request',()async{
  final server=await HttpServer.bind(InternetAddress.loopbackIPv4,0);
  final calls=<String>[];
  server.listen((r)async{calls.add(r.uri.path);r.response.write('{}');await r.response.close();});
  final transport=PooledJsonTransport(timeout:const Duration(milliseconds:150));
  final gate=PlaybackPriority.shared,release=PlaybackPriority.shared.begin();
  final token=Cancellation();
  final background=gate.inBackground(()=>transport.request(Uri.http('127.0.0.1:${server.port}','/background'),cancellation:token));
  final cancelled=Cancellation();
  final discarded=gate.inBackground(()=>transport.request(Uri.http('127.0.0.1:${server.port}','/cancelled'),cancellation:cancelled));
  final error=expectLater(discarded,throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','CANCELLED')));
  try{
   await gate.essential(()=>transport.request(Uri.http('127.0.0.1:${server.port}','/essential')));
   await Future<void>.delayed(const Duration(milliseconds:200));
   expect(calls,['/essential']);cancelled.cancel();await error;
   release();await background;expect(calls,['/essential','/background']);
   expect(gate.activeBackground,0);
  }finally{release();token.cancel();cancelled.cancel();transport.close();await server.close(force:true);}
 });
}
