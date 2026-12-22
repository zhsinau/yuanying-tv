import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/pooled_transport.dart';

void main(){
  test('fixed-length UTF8 is opt-in; ordinary JSON transport retains existing framing',()async{
    final server=await HttpServer.bind(InternetAddress.loopbackIPv4,0);
    final lengths=<int>[],bodies=<String>[];
    server.listen((r)async{lengths.add(r.contentLength);bodies.add(await utf8.decoder.bind(r).join());r.response.write('{"ok":true}');await r.response.close();});
    final ordinary=PooledJsonTransport(),fixed=PooledJsonTransport(fixedLengthJson:true);
    try{
      final uri=Uri.parse('http://127.0.0.1:${server.port}/fixture');
      await ordinary.request(uri,body:{'q':'太阳雨'});
      await fixed.request(uri,body:{'q':'太阳雨'});
      expect(lengths.first,-1);expect(lengths.last,utf8.encode(bodies.last).length);
      expect(jsonDecode(bodies.last),{'q':'太阳雨'});expect(bodies.first,bodies.last);
    }finally{ordinary.close();fixed.close();await server.close(force:true);}
  });
}
