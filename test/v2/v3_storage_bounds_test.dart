import 'dart:io';import 'dart:convert';
import 'package:crypto/crypto.dart';import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import '../support/wait.dart';
void main(){
 test('only explicit cache namespaces rebuildable; all UNKNOWN/delete/scope/plan logs protected',(){
  expect(ResourceDiscoveryStorage.rebuildable('search:source:keyword'),true);
  for(final key in ['serial-archive:v2:a:f','serial-video-save:v1:a:w:f','archive-rescue:active','scope:create','quark-workspace:v243:a','smart-prepare:v2:a:w','smart-watch:v1:a:w','delete:unknown','future-unknown-key'])expect(ResourceDiscoveryStorage.rebuildable(key),false);
 });
 test('real temporary files: journal survives cache writes, old formats still read, capacity observed',()async{
  final dir=await Directory.systemTemp.createTemp('ltv-v3-store-');final store=ResourceDiscoveryStorage(directory:()async=>dir);
  try{await store.write('serial-archive:v2:fixture',{'saveSubmitted':true,'saveTask':null});await store.write('search:fixture',{'items':[1,2]});expect((await store.readCritical('serial-archive:v2:fixture'))!['saveSubmitted'],true);
   final usage=await store.usage();expect(usage['files'],2);expect(usage['protectedWrites'],1);expect(usage['cacheWrites'],1);
   final name=base64Url.encode(utf8.encode('legacy-key')).replaceAll('=','');await File('${dir.path}/resource-discovery-v2/$name.json').writeAsString('{"legacy":true}');expect((await store.readCritical('legacy-key'))!['legacy'],true);
  }finally{await deleteWhenReleased(dir);}
 });
 test('oversized sparse cache skipped; oversized protected record fails closed without reading it',()async{
  final dir=await Directory.systemTemp.createTemp('ltv-v3-store-');final store=ResourceDiscoveryStorage(directory:()async=>dir);
  try{final folder=await Directory('${dir.path}/resource-discovery-v2').create();
   Future<void> sparse(String key,int length)async{final file=File('${folder.path}/${sha256.convert(utf8.encode(key))}.json');final h=await file.open(mode:FileMode.write);await h.truncate(length);await h.close();}
   await sparse('search:huge',ResourceDiscoveryStorage.cacheEntryLimit+1);expect(await store.read('search:huge'),isNull);
   await sparse('serial-archive:huge',ResourceDiscoveryStorage.protectedEntryLimit+1);await expectLater(store.readCritical('serial-archive:huge'),throwsA(isA<FileSystemException>()));await expectLater(store.read('serial-archive:huge'),throwsA(isA<FileSystemException>()));
  }finally{await deleteWhenReleased(dir);}
 });
}
